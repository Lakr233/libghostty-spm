//
//  UITerminalView+PublicInput.swift
//  libghostty-spm
//
//  Public wrappers around TerminalSurface input and navigation actions.
//

#if canImport(UIKit)
    import UIKit

    public extension UITerminalView {
        /// Make this view the first responder, reporting whether keyboard
        /// focus was actually acquired. Fails (returns false) while the view
        /// is not in a window; ``TerminalViewState/requestFocus()`` retries
        /// then on window attach.
        @discardableResult
        func acquireProgrammaticFocus() -> Bool {
            guard window != nil else { return false }
            if isFirstResponder {
                return true
            }
            return becomeFirstResponder()
        }

        /// Paste text into the terminal. This is the text path: a program
        /// that enabled bracketed paste receives it framed as a paste, so a
        /// `\r` in it is a pasted character, not Enter. Keystrokes go
        /// through ``sendKey(_:)``. False with no surface yet.
        @discardableResult
        func paste(text: String) -> Bool {
            dismissTouchSelection()
            return surface?.paste(text: text) ?? false
        }

        /// Paste text through paste protection — see
        /// ``TerminalSurface/pasteWithProtection(text:)``. False with no
        /// surface yet.
        @discardableResult
        func pasteWithProtection(text: String) -> Bool {
            dismissTouchSelection()
            return surface?.pasteWithProtection(text: text) ?? false
        }

        /// Presses and releases a key, as if typed on a hardware keyboard —
        /// see ``TerminalSurface/sendKey(_:)``. Armed sticky Ctrl/Alt/Cmd
        /// apply to the key and are spent by it, as on the bundled accessory
        /// bar. Cmd+C copies an inline selection; ordinary input clears it
        /// and commits any open IME composition. False with no surface yet.
        @discardableResult
        func sendKey(_ press: TerminalKeyPress) -> Bool {
            guard surface != nil else { return false }
            var press = press
            #if !targetEnvironment(macCatalyst)
                press.modifiers.formUnion(stickyModifiers.consumeForNextKey())
            #endif
            return sendInputKey(press)
        }
    }
#endif
