//
//  InMemoryTerminalSession.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import Foundation
import GhosttyKit

public struct InMemoryTerminalViewport: Sendable, Equatable {
    public var columns: UInt16
    public var rows: UInt16
    public var widthPixels: UInt32
    public var heightPixels: UInt32
    public var cellWidthPixels: UInt32
    public var cellHeightPixels: UInt32

    public init(
        columns: UInt16,
        rows: UInt16,
        widthPixels: UInt32 = 0,
        heightPixels: UInt32 = 0,
        cellWidthPixels: UInt32 = 0,
        cellHeightPixels: UInt32 = 0,
    ) {
        self.columns = columns
        self.rows = rows
        self.widthPixels = widthPixels
        self.heightPixels = heightPixels
        self.cellWidthPixels = cellWidthPixels
        self.cellHeightPixels = cellHeightPixels
    }
}

public enum TerminalSessionBackend: Sendable {
    case exec
    case inMemory(InMemoryTerminalSession)

    func isEquivalent(to other: TerminalSessionBackend) -> Bool {
        switch (self, other) {
        case (.exec, .exec):
            true
        case let (.inMemory(lhs), .inMemory(rhs)):
            lhs === rhs
        default:
            false
        }
    }
}

typealias InMemoryTerminalSurfaceAccess = InMemoryTerminalSession

public final class InMemoryTerminalSession: @unchecked Sendable {
    typealias Write = @Sendable (ghostty_surface_t, Data) -> Void
    typealias ProcessExit = @Sendable (ghostty_surface_t, UInt32, UInt64) -> Void
    typealias Tick = @Sendable (ghostty_surface_t) -> Void

    private struct BacklogObserver {
        let highWater: Int
        let lowWater: Int
        let handler: @Sendable (Bool) -> Void
    }

    private static let slowSurfaceWriteThreshold: TimeInterval = 0.5
    // Detached write cap (1 MiB); up to 2x held before trimming so floods trim amortised O(1).
    private static let pendingWriteByteLimit = 1 << 20
    // Parsing fills Ghostty's 64-slot app mailbox; main-thread waiters poll and tick between slices.
    private static let mainThreadPollInterval: TimeInterval = 0.01
    // Yield between batches so `waitForPendingOutput` barriers aren't starved by a live flood.
    private static let drainBatchLimit = 64

    private let resizeLock = NSLock()
    private var lastResize: InMemoryTerminalViewport?
    private let writeHandler: @Sendable (Data) -> Void
    private let resizeHandler: @Sendable (InMemoryTerminalViewport) -> Void

    private let condition = NSCondition()
    private let outputQueue = DispatchQueue(
        label: "com.lakr233.libghostty-spm.in-memory-output",
        qos: .userInitiated,
    )
    private let surfaceWrite: Write
    private let surfaceReplay: Write
    private let processExit: ProcessExit
    private let tick: Tick

    private var surface: ghostty_surface_t?
    private var activeOperations = 0
    private var operations = InMemoryTerminalPendingOperations()
    private var pendingTrimOwed = false
    private var isDrainScheduled = false
    private var backlogObserver: BacklogObserver?
    private var isBacklogged = false

    /// Skip resize dispatches when only pixel metrics changed and the grid did not.
    /// Off by default so hosts reading pixel dimensions still see sub-cell updates.
    public let suppressesPixelOnlyResizes: Bool

    public convenience init(
        write: @escaping @Sendable (Data) -> Void,
        resize: @escaping @Sendable (InMemoryTerminalViewport) -> Void,
        suppressesPixelOnlyResizes: Bool = false,
    ) {
        self.init(
            write: write,
            resize: resize,
            suppressesPixelOnlyResizes: suppressesPixelOnlyResizes,
            surfaceWrite: Self.writeToSurface,
            surfaceReplay: Self.replayToSurface,
            processExit: { ghostty_surface_process_exit($0, $1, $2) },
            tick: { ghostty_app_tick(ghostty_surface_app($0)) },
        )
    }

    /// Test seam injecting surface C calls; replays default to `surfaceWrite` and tick to a no-op.
    init(
        write: @escaping @Sendable (Data) -> Void,
        resize: @escaping @Sendable (InMemoryTerminalViewport) -> Void,
        suppressesPixelOnlyResizes: Bool = false,
        surfaceWrite: @escaping Write,
        surfaceReplay: Write? = nil,
        processExit: @escaping ProcessExit = { ghostty_surface_process_exit($0, $1, $2) },
        tick: @escaping Tick = { _ in },
    ) {
        writeHandler = write
        resizeHandler = resize
        self.suppressesPixelOnlyResizes = suppressesPixelOnlyResizes
        self.surfaceWrite = surfaceWrite
        self.surfaceReplay = surfaceReplay ?? surfaceWrite
        self.processExit = processExit
        self.tick = tick
    }

    // MARK: - Surface Lifecycle

    func setSurface(_ surface: ghostty_surface_t?) {
        withLockNotifyingBacklog {
            let previous = self.surface
            self.surface = nil
            waitForActiveOperations(ticking: previous)
            self.surface = surface
            if surface != nil {
                if pendingTrimOwed {
                    pendingTrimOwed = false
                    operations.trimWrites(toLimit: Self.pendingWriteByteLimit)
                }
                scheduleDrain()
            }
        }
        TerminalDebugLog.log(.lifecycle, "in-memory session surface=\(surface == nil ? "nil" : "set")")
    }

    func clearSurface(ifMatches expectedSurface: ghostty_surface_t?) {
        condition.lock()
        guard surface == expectedSurface else {
            let hasCurrent = surface != nil
            condition.unlock()
            TerminalDebugLog.log(
                .lifecycle,
                "in-memory session clear skipped expected=\(expectedSurface == nil ? "nil" : "set") current=\(hasCurrent ? "set" : "nil")",
            )
            return
        }
        surface = nil
        waitForActiveOperations(ticking: expectedSurface)
        condition.unlock()
        TerminalDebugLog.log(.lifecycle, "in-memory session surface=nil matched")
    }

    var currentSurface: ghostty_surface_t? {
        condition.withLock { surface }
    }

    // MARK: - Viewport Read

    /// Returns the active viewport as `\n`-joined rows, or `nil` if no surface is attached.
    /// Reads one exact row at a time so soft-wrapped lines stay aligned with viewport row indices.
    public func readViewportText() -> String? {
        withCurrentSurface { surface -> String? in
            let size = ghostty_surface_size(surface)
            guard size.columns > 0 else { return "" }
            var lines: [String] = []
            lines.reserveCapacity(Int(size.rows))
            for row in 0 ..< UInt32(size.rows) {
                let selection = ghostty_selection_s(
                    top_left: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT, x: 0, y: row),
                    bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_EXACT, x: UInt32(size.columns) - 1, y: row),
                    rectangle: false,
                )
                var out = ghostty_text_s()
                guard ghostty_surface_read_text(surface, selection, &out) else {
                    return nil
                }
                defer { ghostty_surface_free_text(surface, &out) }
                guard let textPtr = out.text, out.text_len > 0 else {
                    lines.append("")
                    continue
                }
                let raw = UnsafeRawBufferPointer(start: textPtr, count: Int(out.text_len))
                lines.append(String(decoding: raw, as: UTF8.self))
            }
            return lines.joined(separator: "\n")
        } ?? nil
    }

    func updateViewport(_ size: TerminalGridMetrics) {
        TerminalDebugLog.log(.metrics, "in-memory viewport update \(size.debugSummary)")
        dispatchResize(InMemoryTerminalViewport(
            columns: size.columns,
            rows: size.rows,
            widthPixels: size.widthPixels,
            heightPixels: size.heightPixels,
            cellWidthPixels: size.cellWidthPixels,
            cellHeightPixels: size.cellHeightPixels,
        ))
    }

    // MARK: - Receiving Data

    /// Enqueue live host output for in-order parsing on the session's serial queue.
    /// Output arriving while detached is buffered (oldest dropped past 1 MiB) and flushed on attach.
    public func receive(_ data: Data) {
        withLockNotifyingBacklog {
            if surface == nil {
                operations.appendCoalescing(data)
                if operations.writeByteCount > Self.pendingWriteByteLimit {
                    pendingTrimOwed = true
                    if operations.writeByteCount > 2 * Self.pendingWriteByteLimit {
                        operations.trimWrites(toLimit: Self.pendingWriteByteLimit)
                    }
                }
            } else {
                operations.append(.write(data))
                scheduleDrain()
            }
        }
        TerminalDebugLog.log(.output, "terminal <- host \(TerminalDebugLog.describe(data))")
    }

    /// Enqueue reconstructed history in order with live output, suppressing terminal query replies.
    /// Sent as one write (`ghostty_surface_write_buffer_replay`) and exempt from the 1 MiB detached cap.
    public func receiveReplay(_ data: Data) {
        guard !data.isEmpty else { return }
        withLockNotifyingBacklog {
            operations.append(.replay(data))
            if surface != nil {
                scheduleDrain()
            }
        }
        TerminalDebugLog.log(.output, "terminal <- host replay bytes=\(data.count)")
    }

    /// Drops queued live and replayed bytes not yet started by the parser and returns how many.
    /// In-flight writes finish and queued process exits stay ordered.
    @discardableResult
    public func discardPendingOutput() -> Int {
        let dropped = withLockNotifyingBacklog {
            let count = operations.removeAllOutput()
            pendingTrimOwed = false
            return count
        }
        TerminalDebugLog.log(.output, "pending output discarded bytes=\(dropped)")
        return dropped
    }

    /// Bytes passed to ``receive(_:)`` or ``receiveReplay(_:)`` not yet handed to a surface.
    public var pendingOutputByteCount: Int {
        condition.withLock { operations.writeByteCount + operations.replayByteCount }
    }

    /// Invokes `handler(true)` at `highWater` and `handler(false)` at `lowWater` or below.
    /// Runs outside the session lock on the thread crossing the threshold; `nil` clears it.
    public func setOutputBacklogHandler(
        highWater: Int,
        lowWater: Int,
        _ handler: (@Sendable (_ isBacklogged: Bool) -> Void)?,
    ) {
        precondition(lowWater < highWater, "lowWater must be below highWater")
        let observer = handler.map { BacklogObserver(highWater: highWater, lowWater: lowWater, handler: $0) }
        withLockNotifyingBacklog {
            backlogObserver = observer
            isBacklogged = false
        }
    }

    /// Feed a UTF-8 string into the terminal from the host backend.
    public func receive(_ string: String) {
        guard let data = string.data(using: .utf8) else { return }
        receive(data)
    }

    /// Inject input bytes directly into the host-side consumer, bypassing key translation.
    public func sendInput(_ data: Data) {
        TerminalDebugLog.log(.input, "host <- direct input \(TerminalDebugLog.describe(data))")
        writeHandler(data)
    }

    // MARK: - Process Exit

    /// Enqueue a host-managed process exit after all previously received data.
    public func finish(exitCode: UInt32, runtimeMilliseconds: UInt64) {
        condition.withLock {
            operations.append(.processExit(exitCode: exitCode, runtimeMilliseconds: runtimeMilliseconds))
            if surface != nil {
                scheduleDrain()
            }
        }
        TerminalDebugLog.log(.lifecycle, "process exit exitCode=\(exitCode) runtimeMs=\(runtimeMilliseconds)")
    }

    // MARK: - C Callbacks

    static let receiveBufferCallback: ghostty_surface_receive_buffer_cb = { userdata, ptr, len in
        guard let userdata else { return }
        let session = Unmanaged<InMemoryTerminalSession>.fromOpaque(userdata).takeUnretainedValue()
        let data = Data(bytes: ptr, count: len)
        TerminalDebugLog.log(.input, "host <- terminal \(TerminalDebugLog.describe(data))")
        session.writeHandler(data)
    }

    static let receiveResizeCallback: ghostty_surface_receive_resize_cb = { userdata, cols, rows, widthPx, heightPx in
        guard let userdata else { return }
        let session = Unmanaged<InMemoryTerminalSession>.fromOpaque(userdata).takeUnretainedValue()
        TerminalDebugLog.log(.metrics, "receive resize cols=\(cols) rows=\(rows) pixels=\(widthPx)x\(heightPx)")
        session.dispatchResize(InMemoryTerminalViewport(
            columns: cols,
            rows: rows,
            widthPixels: widthPx,
            heightPixels: heightPx,
        ))
    }

    private func dispatchResize(_ resize: InMemoryTerminalViewport) {
        let (merged, shouldDispatch, logLabel): (InMemoryTerminalViewport, Bool, String) = resizeLock.withLock {
            let merged = mergedResize(resize)
            guard merged != lastResize else {
                return (merged, false, "unchanged")
            }
            let gridChanged = lastResize.map {
                $0.columns != merged.columns || $0.rows != merged.rows
            } ?? true
            lastResize = merged
            if suppressesPixelOnlyResizes, !gridChanged {
                return (merged, false, "sub-cell skipped")
            }
            return (merged, true, "dispatched")
        }

        TerminalDebugLog.log(
            .metrics,
            "resize \(logLabel) cols=\(merged.columns) rows=\(merged.rows) pixels=\(merged.widthPixels)x\(merged.heightPixels) cell=\(merged.cellWidthPixels)x\(merged.cellHeightPixels)",
        )
        guard shouldDispatch else { return }
        resizeHandler(merged)
    }

    private func mergedResize(_ resize: InMemoryTerminalViewport) -> InMemoryTerminalViewport {
        guard let lastResize else { return resize }
        return InMemoryTerminalViewport(
            columns: resize.columns,
            rows: resize.rows,
            widthPixels: resize.widthPixels == 0 ? lastResize.widthPixels : resize.widthPixels,
            heightPixels: resize.heightPixels == 0 ? lastResize.heightPixels : resize.heightPixels,
            cellWidthPixels: resize.cellWidthPixels == 0 ? lastResize.cellWidthPixels : resize.cellWidthPixels,
            cellHeightPixels: resize.cellHeightPixels == 0 ? lastResize.cellHeightPixels : resize.cellHeightPixels,
        )
    }

    /// Blocks until every previously enqueued write has been parsed, ticking on the main thread
    /// to avoid mailbox deadlock. Returns `false` if detached output is still waiting for a surface.
    @discardableResult
    public func waitForPendingOutput() -> Bool {
        let target = condition.withLock { operations.appendedSequence }
        while true {
            waitForOutputQueueBarrier()
            let (attached, done, empty) = condition.withLock {
                (surface != nil, operations.retiredSequence >= target, operations.isEmpty)
            }
            if !attached { return empty }
            if done { return true }
        }
    }

    // MARK: - Output Queue & Surface Synchronization

    private func withLockNotifyingBacklog<T>(_ body: () -> T) -> T {
        condition.lock()
        let result = body()
        let backlogChange = takeBacklogChange()
        condition.unlock()
        backlogChange?()
        return result
    }

    private func withCurrentSurface<Result>(_ operation: (ghostty_surface_t) -> Result) -> Result? {
        let activeSurface: ghostty_surface_t? = condition.withLock {
            guard let surface else { return nil }
            activeOperations += 1
            return surface
        }
        guard let activeSurface else { return nil }
        defer { finishOperation() }
        return operation(activeSurface)
    }

    private func waitForOutputQueueBarrier() {
        if Thread.isMainThread {
            let drained = DispatchSemaphore(value: 0)
            outputQueue.async { drained.signal() }
            while drained.wait(timeout: .now() + Self.mainThreadPollInterval) == .timedOut {
                tickCurrentSurface()
            }
        } else {
            outputQueue.sync {}
        }
    }

    // Ticks outside the lock without bumping activeOperations: a close callback may re-enter `clearSurface`.
    private func tickCurrentSurface() {
        if let current = condition.withLock({ surface }) {
            tick(current)
        }
    }

    // Called with `condition` held.
    private func scheduleDrain() {
        guard !isDrainScheduled else { return }
        isDrainScheduled = true
        outputQueue.async { [self] in drain() }
    }

    private func drain() {
        for _ in 0 ..< Self.drainBatchLimit {
            guard drainOne() else { return }
        }
        condition.withLock {
            isDrainScheduled = false
            if surface != nil, !operations.isEmpty {
                scheduleDrain()
            }
        }
    }

    private func drainOne() -> Bool {
        let next: (ghostty_surface_t, InMemoryTerminalPendingOperations.Operation)? = condition.withLock {
            guard let surface, let operation = operations.popFirst() else {
                isDrainScheduled = false
                return nil
            }
            activeOperations += 1
            return (surface, operation)
        }
        guard let (surface, operation) = next else { return false }

        defer { finishOperation() }
        switch operation {
        case let .write(data):
            surfaceWrite(surface, data)
        case let .replay(data):
            surfaceReplay(surface, data)
        case let .processExit(exitCode, runtimeMilliseconds):
            processExit(surface, exitCode, runtimeMilliseconds)
        }
        return true
    }

    // Called with `condition` held; caller invokes the returned closure after unlocking.
    private func takeBacklogChange() -> (() -> Void)? {
        guard let backlogObserver else { return nil }
        let bytes = operations.writeByteCount + operations.replayByteCount
        let backlogged = isBacklogged ? bytes > backlogObserver.lowWater : bytes >= backlogObserver.highWater
        guard backlogged != isBacklogged else { return nil }
        isBacklogged = backlogged
        let handler = backlogObserver.handler
        return { handler(backlogged) }
    }

    private func finishOperation() {
        withLockNotifyingBacklog {
            activeOperations -= 1
            if activeOperations == 0 {
                condition.broadcast()
            }
        }
    }

    // Called with `condition` held. `previous` stays alive until in-flight C calls finish.
    private func waitForActiveOperations(ticking previous: ghostty_surface_t?) {
        while activeOperations > 0 {
            guard Thread.isMainThread, let previous else {
                condition.wait()
                continue
            }
            _ = condition.wait(until: Date(timeIntervalSinceNow: Self.mainThreadPollInterval))
            guard activeOperations > 0 else { return }
            condition.unlock()
            tick(previous)
            condition.lock()
        }
    }

    private static func writeToSurface(_ surface: ghostty_surface_t, _ data: Data) {
        let start = ProcessInfo.processInfo.systemUptime
        defer {
            let duration = ProcessInfo.processInfo.systemUptime - start
            if duration >= slowSurfaceWriteThreshold {
                TerminalDebugLog.log(
                    .output,
                    "surface write slow bytes=\(data.count) duration=\(String(format: "%.3f", duration))s",
                )
            }
        }
        data.withUnsafeBytes { buffer in
            guard let ptr = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            ghostty_surface_write_buffer(surface, ptr, UInt(buffer.count))
        }
    }

    private static func replayToSurface(_ surface: ghostty_surface_t, _ data: Data) {
        data.withUnsafeBytes { buffer in
            guard let ptr = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            ghostty_surface_write_buffer_replay(surface, ptr, UInt(buffer.count))
        }
    }
}
