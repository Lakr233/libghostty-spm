//
//  UITerminalView+Scroll.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import CoreGraphics
    import Foundation
    import GhosttyKit
    import QuartzCore
    import UIKit
    import UIKit.UIGestureRecognizerSubclass

    /// Pan recognizer accepting only wheel and trackpad scroll events.
    final class TerminalScrollWheelGestureRecognizer: UIPanGestureRecognizer {
        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            allowedScrollTypesMask = [.continuous, .discrete]
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        override func shouldReceive(_ event: UIEvent) -> Bool {
            event.type == .scroll
        }
    }

    /// The touch pan, which also knows what its finger did before it began.
    final class TerminalTouchPanGestureRecognizer: UIPanGestureRecognizer {
        private var landedTouches = 0
        private var landingInWindow: CGPoint = .zero
        /// When the finger had gone far enough for a pan, by the touch's own time.
        private var recognizableAt: TimeInterval?

        /// How long ago the finger had gone far enough for a pan, this one or another on the same touches.
        var recognitionDelay: TimeInterval {
            recognizableAt.map { ProcessInfo.processInfo.systemUptime - $0 } ?? 0
        }

        /// The finger's way since it landed, up to `point`; nil when more than one landed.
        func fingerTravel(to point: CGPoint, in view: UIView) -> CGPoint? {
            guard landedTouches == 1 else { return nil }
            let landing = view.convert(landingInWindow, from: nil)
            return CGPoint(x: point.x - landing.x, y: point.y - landing.y)
        }

        /// What the translation leaves out if the pan, which begins now, is late; zero when more than one finger landed.
        func untoldTravel(in view: UIView) -> CGPoint {
            fingerTravel(to: location(in: view), in: view).map {
                TerminalTouchPanTravel.untold(by: translation(in: view), of: $0, delay: recognitionDelay)
            } ?? .zero
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesBegan(touches, with: event)
            landedTouches += touches.count
            landingInWindow = touches.first?.location(in: nil) ?? .zero
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesMoved(touches, with: event)
            guard recognizableAt == nil, landedTouches == 1, let touch = touches.first else { return }
            // A busy main thread gets the finger's moves merged into one or two; what was merged still has its times.
            recognizableAt = (event.coalescedTouches(for: touch) ?? [touch]).first {
                let point = $0.location(in: nil)
                return hypot(point.x - landingInWindow.x, point.y - landingInWindow.y)
                    >= TerminalTouchPanTravel.recognitionDistance
            }?.timestamp
        }

        override func reset() {
            super.reset()
            landedTouches = 0
            recognizableAt = nil
        }
    }

    struct MomentumScrollState {
        var displayLink: CADisplayLink?
        var velocity: CGPoint = .zero
        var scrollsLocally = false
        var localRow: CGFloat = 0
        var panIsActive = false
        var settleToken = 0
    }

    extension UITerminalView {
        static let scrollMovingDelta: Double = 3
        static let scrollFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)

        @objc func handleScrollWheelGesture(_ gesture: UIPanGestureRecognizer) {
            guard pointer.session.reported == nil else { return }
            switch gesture.state {
            case .began:
                dismissTouchSelection(restoringViewport: false)
                stopMomentumScrolling(settle: .none)
                core.scrollSettler.hold()
            case .changed:
                core.scrollSettler.hold()
            case .ended:
                break
            case .cancelled, .failed:
                core.scrollSettler.release(followingTravel: false)
                return
            default:
                return
            }
            defer {
                if gesture.state == .ended {
                    let settler = core.scrollSettler
                    settler.release(
                        after: TerminalSmoothScrollSettler.idleDelay,
                        followingTravel: abs(settler.lastTravel) >= Self.scrollMovingDelta,
                    )
                }
            }

            let translation = gesture.translation(in: self)
            gesture.setTranslation(.zero, in: self)
            TerminalDebugLog.log(
                .input,
                "scroll wheel translation=\(String(format: "%.2f", translation.x))x\(String(format: "%.2f", translation.y))",
            )

            // Update mouse_pos first so Ghostty attaches modifiers and targets the cell under the pointer.
            let point = pointer.lastLocation ?? gesture.location(in: self)
            sendPointerPosition(at: point, remember: pointer.lastLocation == nil)

            // Always precision: UIKit delivers even discrete notches as point translations, not line counts.
            let scrollMods = TerminalScrollModifiers(precision: true)
            let pixels = TerminalScrollDistance.scrollPixels(for: translation, displayScale: resolvedDisplayScale())
            if pixels.x == 0, pixels.y == 0 { return }
            surface?.sendMouseScroll(x: Double(pixels.x), y: Double(pixels.y), mods: scrollMods.rawValue)
        }

        @objc func handleTouchScrollGesture(_ gesture: TerminalTouchPanGestureRecognizer) {
            #if !targetEnvironment(macCatalyst)
                if usesInlineTextSelection {
                    if gesture.state == .began {
                        touchSelection.active?.panUsesSelection = gesture.numberOfTouches == 1
                        momentumScroll.scrollsLocally = gesture.numberOfTouches == 2
                        momentumScroll.localRow = CGFloat(touchViewportOffset)
                    }
                    if touchSelection.active?.panUsesSelection == true {
                        handleTouchSelectionPan(gesture)
                        return
                    }
                }
            #endif
            switch gesture.state {
            case .began:
                guard pointer.session.reported == nil else { return }
                #if targetEnvironment(macCatalyst)
                    if surface?.isMouseCaptured == true {
                        sendPointerPosition(at: gesture.location(in: self), remember: false)
                    }
                #else
                    softwareKeyboard.tapCandidateArmed = false
                #endif
                if !usesInlineTextSelection {
                    dismissTouchSelection(restoringViewport: false)
                }
                TerminalDebugLog.log(.input, "touch scroll began")
                stopMomentumScrolling(settle: momentumScroll.scrollsLocally ? .now : .none)
                momentumScroll.panIsActive = true
                momentumScroll.settleToken += 1
                core.scrollSettler.hold()
                scrollTouchTravel(of: gesture, at: .began)

            case .changed:
                guard pointer.session.reported == nil else { return }
                scrollTouchTravel(of: gesture, at: .changed)

            case .ended:
                momentumScroll.panIsActive = false
                guard pointer.session.reported == nil else { return }
                // Read first: setting the translation is documented to reset it.
                let velocity = gesture.velocity(in: self)
                scrollTouchTravel(of: gesture, at: .ended)
                TerminalDebugLog.log(
                    .input,
                    "touch scroll ended velocity=\(String(format: "%.2f", velocity.x))x\(String(format: "%.2f", velocity.y))",
                )
                #if targetEnvironment(macCatalyst)
                    let glides = surface?.isMouseCaptured != true
                #else
                    let glides = !usesInlineTextSelection || momentumScroll.scrollsLocally
                        || surface?.isMouseCaptured != true
                #endif
                if glides {
                    startMomentumScrolling(velocity: velocity)
                }
                if momentumScroll.displayLink == nil {
                    core.scrollSettler.release(followingTravel: false)
                }

            case .cancelled, .failed:
                TerminalDebugLog.log(.input, "touch scroll cancelled")
                momentumScroll.panIsActive = false
                stopMomentumScrolling(settle: .none)
                core.scrollSettler.release(followingTravel: false)

            default:
                break
            }
        }

        private func scrollTouchTravel(
            of gesture: TerminalTouchPanGestureRecognizer,
            at report: TerminalTouchPanTravel.Report,
        ) {
            var translation = gesture.translation(in: self)
            if report == .began, surface?.isMouseCaptured != true {
                let untold = gesture.untoldTravel(in: self)
                translation.x += untold.x
                translation.y += untold.y
            }
            guard let travel = TerminalTouchPanTravel.taken(translation, at: report) else { return }
            gesture.setTranslation(.zero, in: self)
            TerminalDebugLog.log(
                .input,
                "touch scroll \(report) translation=\(String(format: "%.2f", travel.x))x\(String(format: "%.2f", travel.y))",
            )
            if usesInlineTextSelection, !momentumScroll.scrollsLocally {
                sendPointerPosition(at: gesture.location(in: self))
            }
            core.scrollSettler.hold()
            scrollTouchContent(by: travel, momentum: .none)
        }

        func scrollTouchContent(by delta: CGPoint, momentum: TerminalScrollModifiers.Momentum) {
            if usesInlineTextSelection, momentumScroll.scrollsLocally {
                guard let metrics = surface?.size(), let bar = core.bridge.scrollbar else { return }
                let cellHeight = CGFloat(metrics.cellHeightPixels) / resolvedDisplayScale()
                guard cellHeight > 0 else { return }
                momentumScroll.localRow = min(
                    max(0, CGFloat(bar.total) - CGFloat(bar.len)),
                    max(0, momentumScroll.localRow - delta.y / cellHeight),
                )
                _ = surface?.scrollToRow(UInt(momentumScroll.localRow.rounded()))
                core.requestImmediateTick()
                return
            }
            let pixels = TerminalScrollDistance.scrollPixels(for: delta, displayScale: resolvedDisplayScale())
            let mods = TerminalScrollModifiers(precision: true, momentum: momentum)
            surface?.sendMouseScroll(x: Double(pixels.x), y: Double(pixels.y), mods: mods.rawValue)
        }

        func startMomentumScrolling(velocity: CGPoint) {
            guard abs(velocity.x) > 50 || abs(velocity.y) > 50 else { return }
            momentumScroll.velocity = velocity
            TerminalDebugLog.log(
                .input,
                "momentum start velocity=\(String(format: "%.2f", velocity.x))x\(String(format: "%.2f", velocity.y))",
            )
            scrollTouchContent(by: .zero, momentum: .began)

            let link = CADisplayLink(target: self, selector: #selector(momentumScrollFrame(_:)))
            link.preferredFrameRateRange = Self.scrollFrameRateRange
            link.add(to: .main, forMode: .common)
            momentumScroll.displayLink = link
        }

        @objc func momentumScrollFrame(_ link: CADisplayLink) {
            let dt = link.targetTimestamp - link.timestamp
            let decay = CGFloat(pow(0.92, dt * 60))
            momentumScroll.velocity.x *= decay
            momentumScroll.velocity.y *= decay

            let deltaX = momentumScroll.velocity.x * dt
            let deltaY = momentumScroll.velocity.y * dt

            if abs(momentumScroll.velocity.x) < 50, abs(momentumScroll.velocity.y) < 50 {
                stopMomentumScrolling(settle: .none)
                core.scrollSettler.release(followingTravel: true)
                return
            }

            TerminalDebugLog.log(
                .input,
                "momentum frame velocity=\(String(format: "%.2f", momentumScroll.velocity.x))x\(String(format: "%.2f", momentumScroll.velocity.y)) delta=\(String(format: "%.2f", deltaX))x\(String(format: "%.2f", deltaY))",
            )
            scrollTouchContent(by: CGPoint(x: deltaX, y: deltaY), momentum: .changed)
        }

        func stopMomentumScrolling(sendTerminalEndEvent: Bool = true, settle: ScrollSettle = .now) {
            #if !targetEnvironment(macCatalyst)
                if settle != ScrollSettle.none {
                    systemScrollStop()
                }
            #endif
            if momentumScroll.displayLink != nil {
                TerminalDebugLog.log(.input, "momentum stop")
                if sendTerminalEndEvent {
                    scrollTouchContent(by: .zero, momentum: .none)
                }
                momentumScroll.displayLink?.invalidate()
                momentumScroll.displayLink = nil
                momentumScroll.velocity = .zero
            }
            switch settle {
            case .none: break
            case .later: settleScrollSoon()
            case .now: settleScrollNow()
            case .pointer: settleScrollForPointer()
            }
        }
    }
#endif
