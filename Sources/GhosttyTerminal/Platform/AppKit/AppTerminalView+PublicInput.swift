//
//  AppTerminalView+PublicInput.swift
//  libghostty-spm
//
//  Public wrappers around `TerminalSurface` write paths so hosts can
//  inject bytes into the pty without reaching for internal API.
//

#if !canImport(UIKit) && canImport(AppKit)
    import AppKit

    public extension AppTerminalView {
        /// Make this view the window's first responder, reporting whether
        /// keyboard focus was actually acquired. Fails (returns false) while
        /// the view is not in a window; ``TerminalViewState/requestFocus()``
        /// retries then on window attach.
        @discardableResult
        func acquireProgrammaticFocus() -> Bool {
            guard let window else { return false }
            if window.firstResponder === self {
                return true
            }
            return window.makeFirstResponder(self)
        }

        /// Paste text into the terminal. This is the text path: a program
        /// that enabled bracketed paste receives it framed as a paste, so
        /// escape sequences and a `\r` in it are pasted characters, not
        /// keys. Keystrokes — Shift+Tab, Enter, Ctrl+C — go through
        /// ``sendKey(_:)``. False when the surface has not been created yet.
        @discardableResult
        func paste(text: String) -> Bool {
            surface?.paste(text: text) ?? false
        }

        /// Paste text through paste protection — see
        /// ``TerminalSurface/pasteWithProtection(text:)``. False when the
        /// surface has not been created yet.
        @discardableResult
        func pasteWithProtection(text: String) -> Bool {
            surface?.pasteWithProtection(text: text) ?? false
        }

        /// Presses and releases a key, as if typed on a hardware keyboard —
        /// see ``TerminalSurface/sendKey(_:)``. An open IME composition is
        /// committed first, as it would be ahead of a hardware key. False
        /// with no surface yet.
        @discardableResult
        func sendKey(_ press: TerminalKeyPress) -> Bool {
            guard let surface else { return false }
            if hasMarkedText() {
                commitMarkedText()
                // The input method keeps its own copy of the composition and
                // would re-mark it on the next keystroke.
                inputContext?.discardMarkedText()
            }
            return surface.sendKey(press)
        }
    }
#endif
