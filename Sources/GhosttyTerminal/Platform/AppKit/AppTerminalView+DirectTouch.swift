//
//  AppTerminalView+DirectTouch.swift
//  libghostty-spm
//

#if !canImport(UIKit) && canImport(AppKit)
    import AppKit
    import CoreGraphics
    import DisplayLink
    import Foundation
    import GhosttyKit
    import QuartzCore

    struct DirectTouchState {
        var bridge: TerminalDirectTouchBridge?
        var pinch = TerminalPinchFontZoom()
        var momentum: TerminalScrollMomentum?
        var momentumTimer: Timer?
        var momentumTimestamp: TimeInterval = 0
        var isPanning = false
        var panTranslation: CGPoint = .zero
        var lastPanReport: TimeInterval = 0
        var resampler = TerminalTouchResampler()
        var lastFrame: TimeInterval = 0
        var lastFrameStep: TimeInterval = 0
        var frameToken = 0
        var caughtGlide: TimeInterval?
        var idleFrames = 0
    }

    /// Separate delegate object so host `AppTerminalView` subclasses remain free to conform to `NSGestureRecognizerDelegate`.
    @MainActor
    final class TerminalDirectTouchBridge: NSObject, NSGestureRecognizerDelegate, DisplayLinkDelegate {
        weak var view: AppTerminalView?
        private var link: DisplayLink?

        init(view: AppTerminalView) {
            self.view = view
        }

        func setFramesRunning(_ running: Bool) {
            if running, link == nil, let view {
                let link = DisplayLink(
                    context: .view(view),
                    preferredFrameRateRange: DisplayLinkFrameRateRange(minimum: 60, maximum: 120, preferred: 120),
                )
                link.delegate = self
                self.link = link
            }
            link?.isPaused = !running
        }

        func displayLink(_: DisplayLink, didUpdate frame: DisplayLinkFrame) {
            view?.directTouchFrame(at: frame.timestamp)
        }

        /// Keep mouse/trackpad input on AppKit's responder path (including host `magnify(with:)`).
        func gestureRecognizer(_: NSGestureRecognizer, shouldAttemptToRecognizeWith _: NSEvent) -> Bool {
            false
        }

        /// Catch any active glide as soon as a finger touches down, matching iOS.
        func gestureRecognizer(_: NSGestureRecognizer, shouldReceive _: NSTouch) -> Bool {
            view?.directTouchDown()
            return true
        }
    }

    extension AppTerminalView {
        static let directTouchMomentumInterval: TimeInterval = 1.0 / 120.0
        static let directTouchCatchSettleDelay: TimeInterval = 0.12
        static let directTouchFrameTimeout: TimeInterval = 0.05
        static let directTouchIdleFrames = 30
        /// Post-refresh offset (3 ms) avoids racing the window server's presentation boundary.
        static let directTouchFrameOffset: TimeInterval = 0.003
        static let directTouchCatchTapWindow: TimeInterval = 0.5

        /// Adding direct-touch pan/pinch recognizers disables AppKit's mouse emulation
        /// on macOS 27+, so tap and hold recognizers are installed alongside them.
        func setupDirectTouchInput() {
            guard #available(macOS 27.0, *) else { return }
            let bridge = ensureDirectTouchBridge()
            func add<T: NSGestureRecognizer>(_ recognizer: T, configure: (T) -> Void = { _ in }) {
                recognizer.allowedTouchTypes = .direct
                recognizer.delegate = bridge
                configure(recognizer)
                addGestureRecognizer(recognizer)
            }

            add(NSPanGestureRecognizer(target: self, action: #selector(handleDirectTouchPanGesture(_:)))) {
                $0.buttonMask = 0
                // Single finger so two-finger pinch isn't hijacked; KVC keeps older SDKs building.
                $0.setValue(1, forKey: "maximumNumberOfTouches")
            }
            add(NSMagnificationGestureRecognizer(target: self, action: #selector(handleDirectTouchMagnificationGesture(_:)))) {
                // Don't delay trackpad pinches destined for a host's `magnify(with:)`.
                $0.delaysMagnificationEvents = false
            }
            add(NSClickGestureRecognizer(target: self, action: #selector(handleDirectTouchTapGesture(_:)))) {
                $0.buttonMask = 0
            }
            add(NSPressGestureRecognizer(target: self, action: #selector(handleDirectTouchHoldGesture(_:)))) {
                $0.buttonMask = 0
            }
        }

        private func ensureDirectTouchBridge() -> TerminalDirectTouchBridge {
            if let bridge = directTouch.bridge { return bridge }
            let bridge = TerminalDirectTouchBridge(view: self)
            directTouch.bridge = bridge
            return bridge
        }

        @objc func handleDirectTouchTapGesture(_ gesture: NSClickGestureRecognizer) {
            guard gesture.state == .ended else { return }
            handleDirectTouchTap(at: surfacePoint(gesture.location(in: self)))
        }

        func directTouchDown() {
            guard directTouch.momentum != nil else { return }
            directTouch.caughtGlide = CACurrentMediaTime()
            stopDirectTouchMomentum()
        }

        func handleDirectTouchTap(at point: CGPoint) {
            window?.makeFirstResponder(self)
            if let caught = directTouch.caughtGlide {
                directTouch.caughtGlide = nil
                if CACurrentMediaTime() - caught < Self.directTouchCatchTapWindow { return }
            }
            core.settleScrollForPointer()
            pointer.pendingSelectionMenuPoint = nil
            surface?.sendMousePos(x: point.x, y: point.y, mods: GHOSTTY_MODS_NONE)
            surface?.sendMouseButton(state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT, mods: GHOSTTY_MODS_NONE)
            surface?.sendMouseButton(state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT, mods: GHOSTTY_MODS_NONE)
        }

        @objc func handleDirectTouchHoldGesture(_ gesture: NSPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                handleDirectTouchHoldBegan(at: surfacePoint(gesture.location(in: self)))
            case .ended, .cancelled:
                if handleDirectTouchHoldEnded(at: surfacePoint(gesture.location(in: self))) {
                    selectionContextMenu().popUp(positioning: nil, at: gesture.location(in: self), in: self)
                }
            default:
                break
            }
        }

        func handleDirectTouchHoldBegan(at point: CGPoint) {
            directTouch.caughtGlide = nil
            stopDirectTouchMomentum()
            beginSecondaryPress(at: point, mods: GHOSTTY_MODS_NONE)
        }

        func handleDirectTouchHoldEnded(at point: CGPoint) -> Bool {
            endSecondaryPress(at: point, mods: GHOSTTY_MODS_NONE)
        }

        @objc func handleDirectTouchPanGesture(_ gesture: NSPanGestureRecognizer) {
            let translation = gesture.translation(in: self)
            let velocity = gesture.velocity(in: self)
            let location = gesture.location(in: self)
            gesture.setTranslation(.zero, in: self)
            TerminalDebugLog.log(
                .input,
                "direct touch pan state=\(gesture.state.rawValue) t=\(CACurrentMediaTime()) dy=\(-translation.y) vy=\(-velocity.y)",
            )
            // View is non-flipped; invert y for terminal coordinates (y down).
            handleDirectTouchPan(
                state: gesture.state,
                translation: CGPoint(x: translation.x, y: -translation.y),
                velocity: CGPoint(x: velocity.x, y: -velocity.y),
                location: CGPoint(x: location.x, y: bounds.height - location.y),
            )
        }

        func handleDirectTouchPan(
            state: NSGestureRecognizer.State,
            translation: CGPoint,
            velocity: CGPoint,
            location: CGPoint,
        ) {
            switch state {
            case .began:
                directTouch.caughtGlide = nil
                stopDirectTouchMomentum()
                core.scrollSettler.hold()
                if surface?.isMouseCaptured == true {
                    surface?.sendMousePos(x: location.x, y: location.y, mods: GHOSTTY_MODS_NONE)
                }
                directTouch.isPanning = true
                directTouch.panTranslation = .zero
                directTouch.lastFrameStep = 0
                directTouch.resampler.begin()
                trackDirectTouchPan(translation)
                startDirectTouchFrames()

            case .changed:
                core.scrollSettler.hold()
                trackDirectTouchPan(translation)

            case .ended:
                trackDirectTouchPan(translation)
                directTouch.isPanning = false
                let now = CACurrentMediaTime()
                let velocity = directTouchFramesAreTicking(at: now)
                    ? directTouch.resampler.velocity(at: now) ?? velocity
                    : velocity
                if surface?.isMouseCaptured != true {
                    startDirectTouchMomentum(velocity: velocity)
                }
                if directTouch.momentum == nil {
                    // Never step back behind an earlier prediction; a backward step flips settler direction.
                    let rest = directTouch.resampler.finish(followingDirection: true)
                    if rest != .zero {
                        scrollDirectTouch(by: rest, momentum: .none)
                    }
                    let moving = abs(velocity.y) >= CGFloat(Self.smoothScrollMovingSpeed)
                    core.scrollSettler.release(followingTravel: moving)
                }

            case .cancelled, .failed:
                cancelDirectTouchPan()
                stopDirectTouchMomentum()

            default:
                break
            }
        }

        func cancelDirectTouchPan() {
            guard directTouch.isPanning else { return }
            directTouch.isPanning = false
            core.scrollSettler.release(followingTravel: false)
        }

        private func trackDirectTouchPan(_ translation: CGPoint) {
            guard directTouch.isPanning else { return }
            let now = CACurrentMediaTime()
            directTouch.lastPanReport = now
            directTouch.panTranslation.x += translation.x
            directTouch.panTranslation.y += translation.y
            directTouch.resampler.add(directTouch.panTranslation, at: now)
            if !directTouchFramesAreTicking(at: now) {
                scrollDirectTouch(by: directTouch.resampler.finish(), momentum: .none)
            }
        }

        /// Suppresses redundant main-thread wakeup draws while panning/gliding; bounded by `heldIdleDelay`.
        var directTouchIsScrolling: Bool {
            if directTouch.momentum != nil { return true }
            guard directTouch.isPanning else { return false }
            return CACurrentMediaTime() - directTouch.lastPanReport < TerminalSmoothScrollSettler.heldIdleDelay
        }

        private func directTouchFramesAreTicking(at now: TimeInterval) -> Bool {
            now - directTouch.lastFrame < Self.directTouchFrameTimeout
        }

        private func startDirectTouchFrames() {
            guard window != nil else { return }
            directTouch.idleFrames = 0
            ensureDirectTouchBridge().setFramesRunning(true)
        }

        func stopDirectTouchFrames() {
            directTouch.frameToken &+= 1
            directTouch.bridge?.setFramesRunning(false)
            directTouch.lastFrame = 0
        }

        func directTouchFrame(at timestamp: TimeInterval) {
            let now = CACurrentMediaTime()
            let refresh = min(now, max(timestamp, now - Self.directTouchFrameTimeout))
            directTouch.lastFrame = now
            guard directTouch.isPanning || directTouch.momentum != nil else {
                directTouch.idleFrames += 1
                if directTouch.idleFrames >= Self.directTouchIdleFrames {
                    stopDirectTouchFrames()
                }
                return
            }
            directTouch.idleFrames = 0
            let delay = refresh + Self.directTouchFrameOffset - now
            guard delay > 0 else {
                directTouchFrameStep(at: refresh)
                return
            }
            let token = directTouch.frameToken
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.directTouch.frameToken == token else { return }
                    self.directTouchFrameStep(at: refresh)
                }
            }
        }

        func directTouchFrameStep(at refresh: TimeInterval) {
            let time = refresh + Self.directTouchFrameOffset
            if directTouch.isPanning {
                guard time > directTouch.lastFrameStep else { return }
                directTouch.lastFrameStep = time
                let step = directTouch.resampler.advance(to: time, grid: 1 / CGFloat(currentScaleFactor()))
                if step != .zero {
                    scrollDirectTouch(by: step, momentum: .none)
                }
            } else if directTouch.momentum != nil {
                guard time > directTouch.momentumTimestamp else { return }
                advanceDirectTouchMomentum(by: time - directTouch.momentumTimestamp)
                directTouch.momentumTimestamp = time
            }
        }

        @objc func handleDirectTouchMagnificationGesture(_ gesture: NSMagnificationGestureRecognizer) {
            handleDirectTouchPinch(state: gesture.state, scale: 1 + gesture.magnification)
        }

        func handleDirectTouchPinch(state: NSGestureRecognizer.State, scale: CGFloat) {
            switch state {
            case .began:
                directTouch.caughtGlide = nil
                stopDirectTouchMomentum()
                directTouch.pinch.begin(scale: scale)

            case .changed:
                let steps = directTouch.pinch.takeSteps(at: scale)
                guard steps != 0 else { return }
                if core.applyPinchFontZoom(steps: steps) {
                    inputContext?.invalidateCharacterCoordinates()
                }

            case .ended, .cancelled, .failed:
                directTouch.pinch.end()

            default:
                break
            }
        }

        func scrollDirectTouch(by delta: CGPoint, momentum: TerminalScrollModifiers.Momentum) {
            let pixels = TerminalScrollDistance.scrollPixels(
                for: delta,
                displayScale: CGFloat(currentScaleFactor()),
            )
            let mods = TerminalScrollModifiers(precision: true, momentum: momentum)
            surface?.sendMouseScroll(x: Double(pixels.x), y: Double(pixels.y), mods: mods.rawValue)
        }

        func startDirectTouchMomentum(velocity: CGPoint) {
            guard let momentum = TerminalScrollMomentum(velocity: velocity) else { return }
            directTouch.momentum = momentum
            let now = CACurrentMediaTime()
            let sinceStep = now - directTouch.lastFrameStep
            let continues = directTouchFramesAreTicking(at: now) && sinceStep >= 0 && sinceStep < Self.directTouchFrameTimeout
            directTouch.momentumTimestamp = continues ? directTouch.lastFrameStep : now
            scrollDirectTouch(by: .zero, momentum: .began)
            startDirectTouchFrames()

            let timer = Timer(
                timeInterval: Self.directTouchMomentumInterval,
                target: self,
                selector: #selector(directTouchMomentumTick(_:)),
                userInfo: nil,
                repeats: true,
            )
            RunLoop.main.add(timer, forMode: .common)
            directTouch.momentumTimer = timer
        }

        @objc func directTouchMomentumTick(_: Timer) {
            let now = CACurrentMediaTime()
            guard !directTouchFramesAreTicking(at: now) else { return }
            advanceDirectTouchMomentum(by: now - directTouch.momentumTimestamp)
            directTouch.momentumTimestamp = now
        }

        func advanceDirectTouchMomentum(by interval: TimeInterval) {
            guard surface != nil, let delta = directTouch.momentum?.advance(by: interval) else {
                stopDirectTouchMomentum()
                core.scrollSettler.release(followingTravel: true)
                return
            }
            scrollDirectTouch(by: delta, momentum: .changed)
        }

        func stopDirectTouchMomentum() {
            guard directTouch.momentum != nil else { return }
            scrollDirectTouch(by: .zero, momentum: .none)
            directTouch.momentumTimer?.invalidate()
            directTouch.momentumTimer = nil
            directTouch.momentum = nil
            core.scrollSettler.release(after: Self.directTouchCatchSettleDelay, followingTravel: true)
        }
    }
#endif
