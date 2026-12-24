//
//  UITerminalView+Interaction.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import CoreGraphics
    import Foundation
    import GhosttyKit
    import UIKit

    extension UITerminalView {
        static let tapCandidateSlop: CGFloat = 10
        static let tapCandidateMaxDuration: TimeInterval = 0.35

        var isMomentumScrolling: Bool {
            #if targetEnvironment(macCatalyst)
                momentumScroll.displayLink != nil
            #else
                momentumScroll.displayLink != nil || systemScrollInMotion
            #endif
        }

        override open func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            if handleIndirectPointerTouches(touches, phase: .began, event: event) { return }
            touchSelection.lastInputWasDirect = true
            if let overlay = touchSelection.overlay,
               touches.contains(where: { $0.view?.isDescendant(of: overlay) == true })
            {
                return
            }
            super.touchesBegan(touches, with: event)
            if usesInlineTextSelection { return }

            #if targetEnvironment(macCatalyst)
                stopMomentumScrolling()
                becomeFirstResponder()
            #else
                if isMomentumScrolling {
                    stopMomentumScrolling(settle: .later)
                    softwareKeyboard.tapCandidateArmed = false
                } else if let touch = touches.first,
                          (event?.touches(for: self)?.count ?? touches.count) == 1
                {
                    softwareKeyboard.tapCandidateArmed = true
                    softwareKeyboard.tapCandidateStart = touch.location(in: self)
                    softwareKeyboard.tapCandidateTimestamp = touch.timestamp
                } else {
                    softwareKeyboard.tapCandidateArmed = false
                }
            #endif
        }

        override open func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            if handleIndirectPointerTouches(touches, phase: .moved, event: event) { return }
            #if !targetEnvironment(macCatalyst)
                if softwareKeyboard.tapCandidateArmed, let touch = touches.first {
                    let point = touch.location(in: self)
                    let start = softwareKeyboard.tapCandidateStart
                    if hypot(point.x - start.x, point.y - start.y) > Self.tapCandidateSlop {
                        softwareKeyboard.tapCandidateArmed = false
                    }
                }
            #endif
            super.touchesMoved(touches, with: event)
        }

        override open func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            if handleIndirectPointerTouches(touches, phase: .ended, event: event) { return }
            #if !targetEnvironment(macCatalyst)
                if event?.touches(for: self)?.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) ?? true {
                    systemScrollTouchEnded()
                }
            #endif
            if usesInlineTextSelection {
                super.touchesEnded(touches, with: event)
                return
            }
            #if !targetEnvironment(macCatalyst)
                if softwareKeyboard.tapCandidateArmed, let touch = touches.first {
                    softwareKeyboard.tapCandidateArmed = false
                    let duration = touch.timestamp - softwareKeyboard.tapCandidateTimestamp
                    if duration <= Self.tapCandidateMaxDuration {
                        TerminalDebugLog.log(
                            .input,
                            "tap toggles keyboard visible=\(softwareKeyboard.isVisible) duration=\(String(format: "%.3f", duration))",
                        )
                        if !sendTapClick(at: touch.location(in: self)) {
                            toggleSoftwareKeyboard()
                        }
                    }
                }
            #endif
            super.touchesEnded(touches, with: event)
        }

        override open func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            if handleIndirectPointerTouches(touches, phase: .cancelled, event: event) { return }
            #if !targetEnvironment(macCatalyst)
                softwareKeyboard.tapCandidateArmed = false
            #endif
            super.touchesCancelled(touches, with: event)
        }

        func setupPlatformInput() {
            addInteraction(selectionContextMenuInteraction)
            setupDropInput()
            addGestureRecognizer(TerminalScrollWheelGestureRecognizer(
                target: self,
                action: #selector(handleScrollWheelGesture(_:)),
            ))
            let pointerInteraction = UIPointerInteraction(delegate: self)
            addInteraction(pointerInteraction)
            pointer.pointerInteraction = pointerInteraction
            let hover = UIHoverGestureRecognizer(target: self, action: #selector(handlePointerHover(_:)))
            hover.cancelsTouchesInView = false
            hover.delegate = self
            addGestureRecognizer(hover)
            pointer.hoverRecognizer = hover
            setupTouchScrollInput()
        }

        func setupTouchScrollInput() {
            let gesture = TerminalTouchPanGestureRecognizer(
                target: self,
                action: #selector(handleTouchScrollGesture(_:)),
            )
            gesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            gesture.maximumNumberOfTouches = 1
            gesture.delegate = self
            addGestureRecognizer(gesture)
            #if !targetEnvironment(macCatalyst)
                touchSelection.scrollGesture = gesture

                let longPress = UILongPressGestureRecognizer(
                    target: self,
                    action: #selector(handleLongPressForSelection(_:)),
                )
                longPress.minimumPressDuration = 0.7
                longPress.allowableMovement = 10
                longPress.numberOfTouchesRequired = 1
                longPress.numberOfTapsRequired = 0
                longPress.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
                longPress.cancelsTouchesInView = false
                longPress.delegate = self
                addGestureRecognizer(longPress)

                setupIndirectPointerSelectionGesture()
                setupTouchSelectionGestures()
            #endif
            setupPinchZoomGesture()
        }

        #if !targetEnvironment(macCatalyst)
            /// Sends a tap click; returns true when it opened a link or carried Cmd (leaving the keyboard alone).
            func sendTapClick(at point: CGPoint) -> Bool {
                guard let surface else { return false }
                var mods = TerminalInputModifiers(rawValue: pointerMods().rawValue)
                mods.formUnion(stickyModifiers.consumeForNextKey())
                pointer.lastSelectionRect = nil
                pointer.selectionStartPoint = nil
                if !surface.isMouseCaptured {
                    if mods.contains(.super_) {
                        sendCommandClick(at: point, mods: mods, on: surface)
                        return true
                    }
                    if mods.isDisjoint(with: [.shift, .ctrl, .alt]), openWebLink(at: point, on: surface) {
                        return true
                    }
                }
                sendPointerPosition(at: tapClickPoint(for: point, on: surface))
                surface.sendMouseButton(state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT, modifiers: mods)
                surface.sendMouseButton(state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT, modifiers: mods)
                return mods.contains(.super_)
            }

            /// When mouse is uncaptured, clamp taps below the cursor row onto the cursor cell
            /// so Ghostty does not pin blank rows below and scroll top lines off on keyboard resize.
            func tapClickPoint(for point: CGPoint, on surface: TerminalSurface) -> CGPoint {
                guard !surface.isMouseCaptured else { return point }
                let cursor = surface.imePoint()
                guard cursor.height > 0, point.y > cursor.y else { return point }
                return CGPoint(x: cursor.x, y: cursor.y - cursor.height / 2)
            }

            @objc func handleLongPressForSelection(_ gesture: UILongPressGestureRecognizer) {
                guard usesInlineTextSelection else { return }
                let point = gesture.location(in: self)
                switch gesture.state {
                case .began:
                    softwareKeyboard.tapCandidateArmed = false
                    beginTouchSelection(at: point, selectAll: false, fromLongPress: true)
                case .changed:
                    guard touchSelection.active?.drag != nil else { return }
                    stepTouchSelectionDrag(to: point, endpoint: .end, ended: false)
                case .ended, .cancelled, .failed:
                    guard touchSelection.active?.drag != nil else { return }
                    finishTouchSelectionDrag(at: point)
                default:
                    break
                }
            }
        #endif

        public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if let overlay = touchSelection.overlay, touch.view?.isDescendant(of: overlay) == true {
                return false
            }
            if usesInlineTextSelection, gestureRecognizer === touchSelection.tapRecognizers.first {
                touchSelection.tapBeganWithMenu = isTouchMenuVisible
                touchSelection.tapStopsMomentum = isMomentumScrolling
                if touchSelection.tapStopsMomentum {
                    stopMomentumScrolling(settle: .later)
                }
            }
            return true
        }

        override open func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer is UILongPressGestureRecognizer {
                return usesInlineTextSelection
            }
            #if !targetEnvironment(macCatalyst)
                if gestureRecognizer === touchSelection.scrollGesture,
                   gestureRecognizer.numberOfTouches == 1, systemPanWouldBegin
                {
                    return false
                }
            #endif
            return true
        }
    }
#endif
