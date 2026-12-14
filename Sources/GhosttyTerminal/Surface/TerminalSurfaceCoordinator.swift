//
//  TerminalSurfaceCoordinator.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import DisplayLink
import Foundation
import GhosttyKit

/// Shared terminal surface lifecycle, metrics sync, font-size tracking, and display-link rendering
/// owned by both UIKit and AppKit platform views.
@MainActor
final class TerminalSurfaceCoordinator {
    weak var delegate: (any TerminalSurfaceViewDelegate)? {
        didSet { bridge.delegate = delegate }
    }

    var controller: TerminalController? {
        didSet {
            guard controller !== oldValue else { return }
            rebuildIfReady(removingBridgeFrom: oldValue)
        }
    }

    var configuration: TerminalSurfaceOptions = .init() {
        didSet {
            if configuration.scrollBehavior != oldValue.scrollBehavior {
                applyScrollBehavior()
            }
            guard !configuration.isEquivalent(to: oldValue) else { return }
            rebuildIfReady()
        }
    }

    var surface: TerminalSurface?
    // Tracks the session bound to the live surface; `configuration` already holds the new backend during rebuild.
    private var surfaceSession: InMemoryTerminalSession?
    let bridge = TerminalCallbackBridge()
    lazy var scrollSettler = TerminalSmoothScrollSettler { [weak self] in self?.surface }

    // MARK: - Platform Hooks

    var isAttached: () -> Bool = { false }
    var displayLinkContext: DisplayLinkContext = .main {
        didSet { displayLink?.context = displayLinkContext }
    }

    var scaleFactor: () -> Double = { 2.0 }
    var viewSize: () -> (width: Double, height: Double) = { (0, 0) }
    var platformSetup: ((inout ghostty_surface_config_s) -> Void)?
    var onMetricsUpdate: (() -> Void)?
    var onCellSizeDidChange: (() -> Void)?
    var onMouseShape: ((ghostty_action_mouse_shape_e) -> Void)?
    /// Called after each render tick so platform views can correct transient IOSurfaceLayer scale/frame drift.
    var onPostRender: (() -> Void)?

    private var lastMetrics: TerminalViewportMetrics?
    /// Tracked live font size (Ghostty has no getter); nil while no surface exists so every build notifies its starting size.
    var fontSize: TerminalFontSize?
    /// Last view size (points) sent to the surface; lags live bounds during resize throttling so sublayers don't stretch stale pixels.
    private(set) var syncedViewSize: (width: Double, height: Double)?
    private(set) var syncedScale: Double?

    private var isDisplayVisible = true
    /// Last visibility declared by SwiftUI (`TerminalViewState.isSurfaceVisible`) so updates don't overwrite imperative toggles.
    var hostDeclaredDisplayVisible: Bool?
    private var isWindowVisible = true
    private var isApplicationActive = true
    private var pendingImmediateTick = true
    /// True when the host requested a main-thread draw (metrics, visibility, focus, first frame) that cannot be skipped.
    private var pendingDraw = true

    /// When true, engine-wakeup ticks still tick the app but skip main-thread `refresh()`/`draw()` to avoid competing with UIKit scroll rendering; deferred work runs in `owesWakeupFrame`.
    var wakeupSkipsDraw: () -> Bool = { false }
    private var owesWakeupFrame = false

    // Paces renders to vsync (60–120 Hz) and pauses after idle frames; kept alive once created because a view-bound link adds a hidden subview.
    private var displayLink: DisplayLink?
    private var idleFrameCount = 0
    private static let displayLinkFrameRateRange = DisplayLinkFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    private static let idleFramesBeforeRelease = 30

    private static let resizeThrottleOverride: TimeInterval? = {
        guard let raw = ProcessInfo.processInfo.environment["GHOSTTY_SURFACE_RESIZE_THROTTLE_MS"],
              let ms = Double(raw), ms >= 0
        else { return nil }
        return ms / 1000
    }()

    /// Live override set by platform views without triggering a surface rebuild; nil falls back to `configuration.resizeThrottleMilliseconds`.
    var resizeThrottleInterval: TimeInterval?

    private var effectiveResizeThrottle: TimeInterval {
        if let override = Self.resizeThrottleOverride { return override }
        if let interval = resizeThrottleInterval { return interval }
        return max(0, configuration.resizeThrottleMilliseconds) / 1000
    }

    private var resizeThrottleArmed = false
    private var resizeThrottleTrailing = false
    private var resizeThrottleGeneration = 0
    private var pendingRebuild = false

    init() {
        bridge.onCellSizeChange = { [weak self] width, height in
            self?.handleCellSizeChange(width: width, height: height)
        }
        bridge.onRenderRequest = { [weak self] in
            self?.requestImmediateTick()
        }
        bridge.onMouseShape = { [weak self] shape in
            self?.onMouseShape?(shape)
        }
        bridge.onConfigChange = { [weak self] in
            self?.reloadFontSizeConfiguration()
        }
    }

    func requestImmediateTick() {
        pendingDraw = true
        requestWakeupTick()
    }

    func requestWakeupTick() {
        pendingImmediateTick = true
        ensureDisplayLink()
    }

    /// Keeps the display link running at 120 Hz during UIKit scroll deceleration so frame pacing stays uniform.
    func holdDisplayLinkForScroll() {
        ensureDisplayLink()
    }

    func stopDisplayLink() {
        guard let displayLink, !displayLink.isPaused else { return }
        displayLink.isPaused = true
        idleFrameCount = 0
        TerminalDebugLog.log(.lifecycle, "display link released")
    }

    // MARK: - Surface Lifecycle

    func rebuildIfReady(removingBridgeFrom previousController: TerminalController? = nil) {
        // Keep the live surface across a temporary zero size (e.g. hidden pane) and defer the rebuild until a usable size returns.
        if surface != nil, previousController == nil, !hasValidViewSize {
            pendingRebuild = true
            let size = viewSize()
            TerminalDebugLog.log(.lifecycle, "surface kept: view size temporarily invalid \(String(format: "%.2f", size.width))x\(String(format: "%.2f", size.height))")
            return
        }
        pendingRebuild = false

        tearDownSurface(removingBridgeFrom: previousController ?? controller)
        guard let controller else {
            TerminalDebugLog.log(.lifecycle, "surface rebuild skipped: missing controller")
            return
        }
        guard isAttached() else {
            TerminalDebugLog.log(.lifecycle, "surface rebuild skipped: view detached")
            return
        }
        guard hasValidViewSize else {
            let size = viewSize()
            TerminalDebugLog.log(.lifecycle, "surface rebuild skipped: invalid view size=\(String(format: "%.2f", size.width))x\(String(format: "%.2f", size.height))")
            return
        }

        let scale = scaleFactor()
        TerminalDebugLog.log(.lifecycle, "surface rebuild scale=\(String(format: "%.2f", scale)) \(configuration.debugSummary)")
        let rawSurface = controller.createSurface(
            bridge: bridge,
            configuration: configuration,
            platformSetup: { [self] config in
                platformSetup?(&config)
                config.scale_factor = scale
            },
        )
        guard let rawSurface else {
            TerminalDebugLog.log(.lifecycle, "surface rebuild failed")
            return
        }

        bridge.rawSurface = rawSurface
        let newSurface = TerminalSurface(rawSurface)
        surface = newSurface
        surfaceSession = configuration.inMemorySession
        newSurface.setOcclusion(effectiveSurfaceVisible)
        // Keep draining app wakeups while merely occluded so the mailbox never fills and blocks the IO thread; visibility gates rendering only.
        controller.addWakeupObserver(
            ObjectIdentifier(self),
            shouldProcess: { [weak self] in
                guard let self else { return false }
                return isApplicationActive && isAttached()
            },
            onWakeup: { [weak self] in
                self?.requestWakeupTick()
            },
        )
        TerminalDebugLog.log(.lifecycle, "surface rebuild succeeded")
        startFontSizeTracking(on: newSurface, controller: controller)
        applyScrollBehavior()
        newSurface.onPrecisionScroll = { [weak self] y in
            self?.scrollSettler.didScroll(up: y)
        }
        (delegate as? any TerminalSurfaceLifecycleDelegate)?.terminalDidAttachSurface(newSurface)
        synchronizeMetrics()
        requestImmediateTick()
    }

    // MARK: - Scroll Behavior

    private func applyScrollBehavior() {
        let behavior = configuration.scrollBehavior
        surface?.setSmoothScrolling(behavior != .rowAtATime)
        scrollSettler.settlesAutomatically = behavior == .settlesOnRow
        if behavior == .settlesOnRow, !scrollSettler.isHeld {
            scrollSettler.release(followingTravel: false)
        }
    }

    var pointerRowOffsetPixels: Double {
        guard configuration.scrollBehavior == .restsAnywhere,
              let position = surface?.smoothScrollPosition(), position.isAvailable else { return 0 }
        return position.fraction
    }

    func settleScrollForPointer() {
        guard configuration.scrollBehavior != .restsAnywhere else { return }
        scrollSettler.settleNow()
    }

    // MARK: - Metrics

    func synchronizeMetrics() {
        if pendingRebuild, hasValidViewSize {
            pendingRebuild = false
            rebuildIfReady()
            return
        }
        guard effectiveResizeThrottle > 0 else {
            performMetricsSync()
            return
        }
        // Scale changes bypass the throttle so frames don't render at the old scale.
        if resizeThrottleArmed, scaleFactor() != syncedScale {
            performMetricsSync()
            return
        }
        guard !resizeThrottleArmed else {
            resizeThrottleTrailing = true
            return
        }
        // Arm only after a size actually reached the surface (ignores creation-time callbacks while surface is nil).
        guard performMetricsSync() else { return }
        armResizeThrottle()
    }

    private func armResizeThrottle() {
        resizeThrottleArmed = true
        let generation = resizeThrottleGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + effectiveResizeThrottle) { [weak self] in
            guard let self, generation == resizeThrottleGeneration else { return }
            resizeThrottleArmed = false
            guard resizeThrottleTrailing else { return }
            resizeThrottleTrailing = false
            guard performMetricsSync() else { return }
            armResizeThrottle()
        }
    }

    @discardableResult
    private func performMetricsSync() -> Bool {
        guard let surface else {
            TerminalDebugLog.log(.metrics, "synchronizeMetrics skipped: missing surface")
            return false
        }
        let scale = scaleFactor()
        let size = viewSize()
        guard size.width > 0, size.height > 0 else {
            TerminalDebugLog.log(.metrics, "synchronizeMetrics skipped: invalid view size=\(String(format: "%.2f", size.width))x\(String(format: "%.2f", size.height))")
            return false
        }
        let pixelWidth = UInt32((size.width * scale).rounded(.down))
        let pixelHeight = UInt32((size.height * scale).rounded(.down))
        guard pixelWidth > 0, pixelHeight > 0 else {
            TerminalDebugLog.log(.metrics, "synchronizeMetrics skipped: invalid pixel size=\(pixelWidth)x\(pixelHeight)")
            return false
        }

        TerminalDebugLog.log(.metrics, "sync view=\(String(format: "%.2f", size.width))x\(String(format: "%.2f", size.height)) scale=\(String(format: "%.2f", scale)) pixels=\(pixelWidth)x\(pixelHeight)")
        surface.setContentScale(x: scale, y: scale)
        surface.setSize(width: pixelWidth, height: pixelHeight)
        syncedViewSize = size
        syncedScale = scale

        guard let surfaceSize = surface.size(), surfaceSize.columns > 0, surfaceSize.rows > 0 else {
            TerminalDebugLog.log(.metrics, "sync missing grid metrics after resize")
            onMetricsUpdate?()
            return true
        }
        let metrics = TerminalViewportMetrics(surfaceSize: surfaceSize, scale: scale)
        guard metrics != lastMetrics else {
            TerminalDebugLog.log(.metrics, "sync unchanged \(metrics.debugSummary)")
            onMetricsUpdate?()
            return true
        }

        lastMetrics = metrics
        TerminalDebugLog.log(.metrics, "sync updated \(metrics.debugSummary)")
        // PTY resize is dispatched solely by the IO thread's `receiveResizeCallback` (in phase with terminal reflow), never here.
        if let delegate = delegate as? any TerminalSurfaceGridResizeDelegate {
            delegate.terminalDidResize(surfaceSize)
        } else if let delegate = delegate as? any TerminalSurfaceResizeDelegate {
            delegate.terminalDidResize(columns: Int(surfaceSize.columns), rows: Int(surfaceSize.rows))
        }
        onMetricsUpdate?()
        return true
    }

    func fitToSize() {
        if surface == nil { rebuildIfReady() } else { synchronizeMetrics() }
        if surface != nil { requestImmediateTick() }
    }

    // MARK: - Visibility

    private func applyVisibilityChange() {
        surface?.setOcclusion(effectiveSurfaceVisible)
        if canRenderFrame { requestImmediateTick() } else { stopDisplayLink() }
    }

    func setDisplayVisible(_ visible: Bool) {
        guard isDisplayVisible != visible else {
            surface?.setOcclusion(effectiveSurfaceVisible)
            return
        }
        isDisplayVisible = visible
        applyVisibilityChange()
    }

    func setWindowVisible(_ visible: Bool) {
        guard isWindowVisible != visible else { return }
        isWindowVisible = visible
        applyVisibilityChange()
    }

    func setApplicationActive(_ active: Bool) {
        let changed = isApplicationActive != active
        isApplicationActive = active
        // Always re-stamp occlusion: a surface built between syncs may still hold its birth occlusion.
        surface?.setOcclusion(effectiveSurfaceVisible)
        if active {
            if changed { synchronizeMetrics() }
            renderImmediately()
        } else {
            stopDisplayLink()
        }
    }

    // MARK: - Frame Rendering

    func tick() {
        guard canRenderFrame else {
            stopDisplayLink()
            return
        }
        if !pendingImmediateTick, owesWakeupFrame, !wakeupSkipsDraw() {
            pendingImmediateTick = true
        }
        guard pendingImmediateTick else {
            idleFrameCount += 1
            if idleFrameCount >= Self.idleFramesBeforeRelease {
                stopDisplayLink()
            }
            return
        }
        idleFrameCount = 0
        pendingImmediateTick = false
        TerminalDebugLog.log(.render, "tick")
        controller?.tick()
        if tickDraws {
            pendingDraw = false
            owesWakeupFrame = false
            surface?.refresh()
            surface?.draw()
        } else {
            owesWakeupFrame = true
        }
        onPostRender?()
    }

    private var tickDraws: Bool { pendingDraw || !wakeupSkipsDraw() }

    // MARK: - Focus & Font Size

    func setFocus(_ focused: Bool) {
        requestImmediateTick()
        TerminalDebugLog.log(.lifecycle, "focus=\(focused)")
        surface?.setFocus(focused)
        (delegate as? any TerminalSurfaceFocusDelegate)?.terminalDidChangeFocus(focused)
    }

    func startFontSizeTracking(on surface: TerminalSurface, controller: TerminalController) {
        surface.onFontSizeAction = { [weak self] action in
            self?.applyFontSizeAction(action)
        }
        updateFontSize(TerminalFontSize(configured: controller.configuredFontSize, option: configuration.fontSize))
    }

    func applyFontSizeAction(_ action: TerminalFontSizeAction) {
        guard var next = fontSize else { return }
        next.apply(action)
        TerminalDebugLog.log(.actions, "font size action=\(action) points=\(next.points)")
        updateFontSize(next)
    }

    func reloadFontSizeConfiguration() {
        guard var next = fontSize, let controller else { return }
        next.reloadConfiguration(configured: controller.configuredFontSize)
        updateFontSize(next)
    }

    private func updateFontSize(_ next: TerminalFontSize) {
        let previous = fontSize?.points
        fontSize = next
        guard next.points != previous else { return }
        (delegate as? any TerminalSurfaceFontSizeDelegate)?.terminalDidChangeFontSize(next.points)
    }

    @discardableResult
    func applyPinchFontZoom(steps: Int) -> Bool {
        var changed = false
        for _ in 0 ..< abs(steps) {
            guard let size = fontSize?.points,
                  let action = TerminalPinchFontZoom.bindingAction(growing: steps > 0, from: size),
                  surface?.performBindingAction(action) == true
            else { break }
            changed = true
        }
        if changed { synchronizeMetrics() }
        return changed
    }

    #if DEBUG
        var testHooks_pendingRebuild: Bool { get { pendingRebuild } set { pendingRebuild = newValue } }
        var testHooks_throttleArmed: Bool { resizeThrottleArmed }
        var testHooks_throttleTrailing: Bool { resizeThrottleTrailing }
        var testHooks_throttleGeneration: Int { resizeThrottleGeneration }
        var testHooks_isWindowVisible: Bool { isWindowVisible }
        var testHooks_canRenderFrame: Bool { canRenderFrame }
        var testHooks_tickDraws: Bool { tickDraws }
        var testHooks_owesWakeupFrame: Bool { owesWakeupFrame }
        var testHooks_displayLinkIsRunning: Bool { displayLink.map { !$0.isPaused } ?? false }
    #endif

    // MARK: - Cleanup

    func freeSurface() {
        TerminalDebugLog.log(.lifecycle, "free surface")
        tearDownSurface(removingBridgeFrom: controller)
    }

    deinit {
        // Nonisolated deinit assumes main-actor isolation so teardown runs synchronously with exclusive access.
        MainActor.assumeIsolated {
            tearDownSurface(removingBridgeFrom: controller)
        }
    }

    private func tearDownSurface(removingBridgeFrom controller: TerminalController?) {
        TerminalDebugLog.log(.lifecycle, "tear down surface")
        stopDisplayLink()
        // Extend session lifetime past `surface.free()`: the IO thread holds unretained userdata until joined.
        let session = surfaceSession
        defer { withExtendedLifetime(session) {} }
        session?.clearSurface(ifMatches: surface?.rawValue)
        surfaceSession = nil
        controller?.removeWakeupObserver(ObjectIdentifier(self))
        // Deny pending clipboard confirmations before clearing rawSurface so waiting programs don't hang.
        bridge.denyAllPendingClipboardRequests()
        bridge.rawSurface = nil
        bridge.scrollbar = nil
        let hadSurface = surface != nil
        scrollSettler.cancel()
        surface?.setFocus(false)
        surface?.free()
        surface = nil
        fontSize = nil
        lastMetrics = nil
        syncedViewSize = nil
        syncedScale = nil
        resizeThrottleGeneration &+= 1
        resizeThrottleArmed = false
        resizeThrottleTrailing = false
        pendingImmediateTick = true
        pendingDraw = true
        controller?.remove(bridge)
        if hadSurface {
            // Drain queued IO-thread messages while the freed address is unallocated so they don't hit a reused surface.
            controller?.tick()
            (delegate as? any TerminalSurfaceLifecycleDelegate)?.terminalDidDetachSurface()
        }
    }

    private func handleCellSizeChange(width: UInt32, height: UInt32) {
        TerminalDebugLog.log(.metrics, "cell size changed width=\(width) height=\(height)")
        synchronizeMetrics()
        requestImmediateTick()
        onCellSizeDidChange?()
    }

    private func ensureDisplayLink() {
        guard canRenderFrame else {
            stopDisplayLink()
            return
        }
        idleFrameCount = 0
        if let displayLink {
            guard displayLink.isPaused else { return }
            displayLink.isPaused = false
        } else {
            let link = DisplayLink(context: displayLinkContext, preferredFrameRateRange: Self.displayLinkFrameRateRange)
            link.delegate = self
            displayLink = link
        }
        TerminalDebugLog.log(.lifecycle, "display link acquired")
    }

    private var effectiveSurfaceVisible: Bool { isDisplayVisible && isWindowVisible && isApplicationActive }
    private var canRenderFrame: Bool { effectiveSurfaceVisible && isAttached() }
    private var hasValidViewSize: Bool { let size = viewSize(); return size.width > 0 && size.height > 0 }

    private func renderImmediately() {
        guard canRenderFrame else {
            stopDisplayLink()
            return
        }
        pendingImmediateTick = true
        pendingDraw = true
        tick()
        ensureDisplayLink()
    }
}

extension TerminalSurfaceCoordinator: DisplayLinkDelegate {
    func displayLink(_: DisplayLink, didUpdate _: DisplayLinkFrame) {
        tick()
    }
}
