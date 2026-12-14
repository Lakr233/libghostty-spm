//
//  TerminalViewState+Delegate.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import Foundation

/// State changes waiting for the main queue's next turn, bounded to the newest
/// value per property while preserving first-arrival order across keys.
struct TerminalPendingPublishes {
    enum Key: Hashable {
        case colorScheme, title, surfaceSize, focus, bell, desktopNotification
        case workingDirectory, scrollbar, background, config, commandFinished, fontSize
    }

    typealias Apply = @MainActor (TerminalViewState) -> Void

    private var order: [Key] = []
    private var changes: [Key: Apply] = [:]
    var bellRings = 0
    var isFlushScheduled = false

    mutating func set(_ key: Key, _ apply: @escaping Apply) {
        if changes.updateValue(apply, forKey: key) == nil {
            order.append(key)
        }
    }

    mutating func take() -> [Apply] {
        let taken = order.compactMap { changes[$0] }
        order.removeAll(keepingCapacity: true)
        changes.removeAll(keepingCapacity: true)
        return taken
    }

    mutating func takeBellRings() -> Int {
        defer { bellRings = 0 }
        return bellRings
    }
}

extension TerminalViewState:
    TerminalSurfaceTitleDelegate,
    TerminalSurfaceGridResizeDelegate,
    TerminalSurfaceFocusDelegate,
    TerminalSurfaceCloseDelegate,
    TerminalSurfaceBellDelegate,
    TerminalSurfaceDesktopNotificationDelegate,
    TerminalSurfacePwdDelegate,
    TerminalSurfaceScrollbarDelegate,
    TerminalSurfaceCommandFinishedDelegate,
    TerminalSurfaceLifecycleDelegate,
    TerminalSurfaceClipboardConfirmationDelegate,
    TerminalSurfaceOpenURLHandlingDelegate,
    TerminalSurfaceColorChangeDelegate,
    TerminalSurfaceFontSizeDelegate,
    TerminalSurfaceHoverLinkDelegate,
    TerminalSurfaceSearchDelegate
{
    /// Coalesces `@Published` state updates onto the main queue's next turn.
    ///
    /// Layout, appearance, and rebuild callbacks can fire inside SwiftUI's update
    /// pass, where publishing synchronously is disallowed. Keyed slots keep work
    /// bounded under high-rate bursts (e.g., rapid OSC title changes), and equality
    /// checks run at apply time so `X -> Y -> X` does not get stuck at `Y`.
    /// Synchronous host requests and ordered event callbacks (`onClose`,
    /// `onClipboardConfirmationRequest`, `onHoverLink`, `onOpenURL`, `onSearch`)
    /// intentionally bypass this queue.
    func publishSoon(
        _ key: TerminalPendingPublishes.Key,
        _ apply: @escaping TerminalPendingPublishes.Apply,
    ) {
        pendingPublishes.set(key, apply)
        guard !pendingPublishes.isFlushScheduled else { return }
        pendingPublishes.isFlushScheduled = true
        terminalRunOnMainNextTurn { [weak self] in
            self?.flushPendingPublishes()
        }
    }

    private func publishSoon<Value: Equatable & Sendable>(
        _ key: TerminalPendingPublishes.Key,
        _ keyPath: ReferenceWritableKeyPath<TerminalViewState, Value>,
        to value: Value,
    ) {
        nonisolated(unsafe) let keyPath = keyPath
        publishSoon(key) {
            guard $0[keyPath: keyPath] != value else { return }
            $0[keyPath: keyPath] = value
        }
    }

    private func flushPendingPublishes() {
        pendingPublishes.isFlushScheduled = false
        for apply in pendingPublishes.take() {
            apply(self)
        }
    }

    func adoptSoon(terminalColorScheme colorScheme: TerminalColorScheme) {
        publishSoon(.colorScheme) { $0.adopt(terminalColorScheme: colorScheme) }
    }

    public func terminalDidChangeTitle(_ title: String) {
        publishSoon(.title, \.title, to: title)
    }

    public func terminalDidResize(_ size: TerminalGridMetrics) {
        publishSoon(.surfaceSize, \.surfaceSize, to: size)
    }

    public func terminalDidChangeFocus(_ focused: Bool) {
        publishSoon(.focus, \.isFocused, to: focused)
    }

    public func terminalDidClose(processAlive: Bool) {
        onClose?(processAlive)
    }

    public func terminalDidRingBell() {
        let at = Date()
        pendingPublishes.bellRings += 1
        publishSoon(.bell) {
            $0.bellCount += $0.pendingPublishes.takeBellRings()
            $0.lastBellAt = at
        }
    }

    public func terminalDidRequestDesktopNotification(title: String, body: String) {
        let at = Date()
        publishSoon(.desktopNotification) {
            $0.lastDesktopNotificationTitle = title
            $0.lastDesktopNotificationBody = body
            $0.lastDesktopNotificationAt = at
        }
    }

    public func terminalDidChangeWorkingDirectory(_ path: String) {
        publishSoon(.workingDirectory, \.workingDirectory, to: path)
    }

    public func terminalDidUpdateScrollbar(_ scrollbar: TerminalScrollbar) {
        publishSoon(.scrollbar, \.scrollbar, to: scrollbar)
    }

    public func terminalDidChangeColor(_ change: TerminalColorChange) {
        guard change.kind == .background else { return }
        publishSoon(.background) {
            // A reset (OSC 111) reports the config color with no marker of its own.
            $0.programBackgroundColor = change.color == $0.controller.backgroundColor ? nil : change.color
            $0.publishBackgroundColor()
        }
    }

    public func terminalDidChangeFontSize(_ fontSize: Float) {
        publishSoon(.fontSize, \.fontSize, to: fontSize)
    }

    public func terminalDidFinishCommand(exitCode: Int?, durationNanos: UInt64) {
        publishSoon(.commandFinished) {
            $0.lastCommandExitCode = exitCode
            $0.lastCommandDurationNanos = durationNanos
        }
    }

    public func terminalDidRequestClipboardConfirmation(_ request: TerminalClipboardConfirmationRequest) {
        guard let onClipboardConfirmationRequest else {
            // No host UI: allow user-initiated pastes, deny program reads/writes.
            request.respond(allow: request.kind == .paste)
            return
        }
        onClipboardConfirmationRequest(request)
    }

    public func terminalDidUpdateHoverLink(_ url: String?) {
        onHoverLink?(url)
    }

    public func terminalShouldHandleOpenURL(_ url: String, kind: TerminalOpenURLKind) -> Bool {
        onOpenURL?(url, kind) ?? false
    }

    public func terminalDidStartSearch(needle: String?) {
        onSearch?(.started(needle: needle))
    }

    public func terminalDidEndSearch() {
        onSearch?(.ended)
    }

    public func terminalDidUpdateSearchTotal(_ total: Int?) {
        onSearch?(.total(total))
    }

    public func terminalDidUpdateSearchSelected(_ selected: Int?) {
        onSearch?(.selected(selected))
    }

    public func terminalDidAttachSurface(_ surface: TerminalSurface) {
        self.surface = surface
    }

    public func terminalDidDetachSurface() {
        // Outgoing view teardown must not clear a replacement surface attached by an incoming view.
        guard surface?.rawValue == nil else { return }
        surface = nil
        publishSoon(.background) {
            $0.programBackgroundColor = nil
            $0.publishBackgroundColor()
        }
    }
}
