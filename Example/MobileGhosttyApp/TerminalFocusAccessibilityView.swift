#if DEBUG
    import UIKit

    /// Whether the terminal takes keys right now, as the app sees it, for
    /// tests that type or tap after a launch, a return from the Home screen
    /// or another tap (`terminal.focus`).
    ///
    /// XCTest reports the app in the foreground before its scene is active,
    /// and keyboard focus while the keyboard is still on its way. Text typed
    /// in between is lost, and a tap there does not toggle the keyboard.
    final class TerminalFocusAccessibilityView: UIView {
        private enum Keyboard {
            case hidden, moving, shown
        }

        private weak var terminalView: UIView?
        private var keyboard = Keyboard.hidden
        /// Tells a scene that came back from one that has not left yet.
        private var activations = 0

        init(terminalView: UIView) {
            self.terminalView = terminalView
            super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityIdentifier = "terminal.focus"
            accessibilityLabel = "Terminal Focus"
            isUserInteractionEnabled = false
            alpha = 0.01
            for (name, selector) in [
                (UIScene.didActivateNotification, #selector(sceneDidActivate)),
                (UIResponder.keyboardWillShowNotification, #selector(keyboardWillMove)),
                (UIResponder.keyboardWillHideNotification, #selector(keyboardWillMove)),
                (UIResponder.keyboardDidShowNotification, #selector(keyboardDidMove)),
                (UIResponder.keyboardDidHideNotification, #selector(keyboardDidMove)),
            ] {
                NotificationCenter.default.addObserver(self, selector: selector, name: name, object: nil)
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var accessibilityValue: String? {
            get {
                let isActive = window?.windowScene?.activationState == .foregroundActive
                let isFocused = window?.isKeyWindow == true && terminalView?.isFirstResponder == true
                return """
                {"isActive":\(isActive),"isFocused":\(isFocused),\
                "keyboard":"\(keyboard)","activations":\(activations)}
                """
            }
            set {}
        }

        @objc private func sceneDidActivate(_ notification: Notification) {
            guard notification.object as? UIScene === window?.windowScene else { return }
            activations += 1
        }

        @objc private func keyboardWillMove() {
            keyboard = .moving
        }

        /// Shown while the terminal is the first responder and the frame is on
        /// screen, the terminal's own rule (`UITerminalView.keyboardDidHide`).
        /// The frame alone says nothing: a hide always ends with the accessory
        /// bar's 60 pt on screen, whether the bar stays or goes with the focus.
        @objc private func keyboardDidMove(_ notification: Notification) {
            guard terminalView?.isFirstResponder == true,
                  let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let screen = window?.windowScene?.screen.bounds
            else {
                keyboard = .hidden
                return
            }
            keyboard = frame.intersects(screen) ? .shown : .hidden
        }
    }
#endif
