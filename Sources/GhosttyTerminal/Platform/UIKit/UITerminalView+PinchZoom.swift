//
//  UITerminalView+PinchZoom.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import Foundation
    import UIKit

    #if targetEnvironment(macCatalyst)
        /// Direct-touch pinch only; ignores trackpad `.transform` pinch events on Catalyst.
        final class TerminalDirectTouchPinchGestureRecognizer: UIPinchGestureRecognizer {
            override init(target: Any?, action: Selector?) {
                super.init(target: target, action: action)
                allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            }

            override func shouldReceive(_ event: UIEvent) -> Bool {
                event.type == .touches
            }
        }
    #endif

    extension UITerminalView {
        func setupPinchZoomGesture() {
            #if targetEnvironment(macCatalyst)
                let pinch = TerminalDirectTouchPinchGestureRecognizer(
                    target: self,
                    action: #selector(handlePinchGesture(_:)),
                )
            #else
                let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinchGesture(_:)))
            #endif
            addGestureRecognizer(pinch)
        }

        @objc func handlePinchGesture(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                #if !targetEnvironment(macCatalyst)
                    softwareKeyboard.tapCandidateArmed = false
                #endif
                stopMomentumScrolling()
                dismissTouchSelection()
                pinchZoom.begin(scale: gesture.scale)
                TerminalDebugLog.log(
                    .actions,
                    "pinch began scale=\(String(format: "%.3f", gesture.scale)) fontSize=\(fontSize.map { "\($0)" } ?? "nil")",
                )

            case .changed:
                let steps = pinchZoom.takeSteps(at: gesture.scale)
                guard steps != 0 else { return }
                TerminalDebugLog.log(.actions, "pinch changed scale=\(String(format: "%.3f", gesture.scale)) steps=\(steps)")
                if core.applyPinchFontZoom(steps: steps) {
                    refreshTextInputGeometry(reason: "pinch-zoom")
                    TerminalDebugLog.log(.actions, "pinch applied fontSize=\(fontSize.map { "\($0)" } ?? "nil")")
                }

            case .ended, .cancelled, .failed:
                pinchZoom.end()
                TerminalDebugLog.log(
                    .actions,
                    "pinch ended state=\(gesture.state.rawValue) fontSize=\(fontSize.map { "\($0)" } ?? "nil")",
                )

            default:
                break
            }
        }
    }
#endif
