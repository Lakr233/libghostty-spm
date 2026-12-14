//
//  TerminalTextInputHandler@UIKit.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import Foundation
    import GhosttyKit
    import UIKit

    final class TerminalTextPosition: UITextPosition {
        let index: Int

        init(_ index: Int) {
            self.index = index
            super.init()
        }
    }

    final class TerminalTextRange: UITextRange {
        private let startPosition: TerminalTextPosition
        private let endPosition: TerminalTextPosition

        override var start: UITextPosition { startPosition }
        override var end: UITextPosition { endPosition }
        override var isEmpty: Bool { startPosition.index >= endPosition.index }
        var location: Int { startPosition.index }
        var length: Int { endPosition.index - startPosition.index }

        init(start: TerminalTextPosition, end: TerminalTextPosition) {
            startPosition = start
            endPosition = end
            super.init()
        }

        convenience init(location: Int, length: Int) {
            self.init(
                start: TerminalTextPosition(location),
                end: TerminalTextPosition(location + length),
            )
        }
    }

    @MainActor
    final class TerminalTextInputHandler {
        private weak var view: UITerminalView?
        private var markedTextState = TerminalMarkedTextState()

        var hasMarkedText: Bool { markedTextState.hasMarkedText }

        // On iOS, a 1-position empty anchor before the composition keeps the caret off
        // `beginningOfDocument` so UIKit does not stop a held software-keyboard Delete.
        #if targetEnvironment(macCatalyst)
            private static let documentAnchorLength = 0
        #else
            private static let documentAnchorLength = 1
        #endif

        var document: TerminalInputDocument {
            TerminalInputDocument(
                anchorLength: Self.documentAnchorLength,
                markedLength: markedTextState.documentLength,
            )
        }

        init(view: UITerminalView) {
            self.view = view
        }

        // MARK: - Text Input

        func insertText(_ text: String) {
            guard view != nil else { return }
            TerminalDebugLog.log(
                .input,
                "insertText text=\(TerminalDebugLog.describe(text)) marked=\(hasMarkedText)",
            )
            performTextEdit(notifySelection: shouldNotifySelectionChange) { view in
                markedTextState.clear()
                view.surface?.preedit("")
                sendTypedText(text, to: view)
            }
        }

        /// Send typed text via `ghostty_surface_key` (not `ghostty_surface_text`, which
        /// frames input as bracketed paste under mode 2004). Multi-line strings still paste.
        private func sendTypedText(_ text: String, to view: UITerminalView) {
            guard !text.isEmpty else { return }
            guard !text.contains(where: \.isNewline) else {
                TerminalDebugLog.log(.input, "typed text has newlines, sending as paste bytes=\(text.utf8.count)")
                view.paste(text: text)
                return
            }

            var event = ghostty_input_key_s()
            event.action = GHOSTTY_ACTION_PRESS
            event.mods = ghostty_input_mods_e(rawValue: 0)
            event.consumed_mods = ghostty_input_mods_e(rawValue: 0)
            event.keycode = 0xFFFF
            event.composing = false
            event.unshifted_codepoint = text.unicodeScalars.first.map(\.value) ?? 0

            text.withCString { ptr in
                event.text = ptr
                view.sendInputKeyEvent(event)
            }
        }

        func setMarkedText(_ text: String?, selectedRange: NSRange) {
            guard let view else { return }
            TerminalDebugLog.log(
                .ime,
                "setMarkedText text=\(TerminalDebugLog.describe(text)) selected=\(TerminalDebugLog.describe(selectedRange))",
            )

            #if !targetEnvironment(macCatalyst)
                if let text, !text.isEmpty, view.stickyModifiers.hasActiveModifiers {
                    performTextEdit(notifySelection: shouldNotifySelectionChange) { view in
                        markedTextState.clear()
                        view.surface?.preedit("")
                        _ = view.handleStickyMarkedText(text)
                    }
                    return
                }
            #endif

            view.dismissTouchSelection()
            performTextEdit(notifySelection: true) { view in
                markedTextState.setMarkedText(text, selectedRange: selectedRange)
                view.surface?.preedit(markedTextState.text ?? "")
            }
        }

        func unmarkText() {
            guard view != nil else { return }
            let committedText = markedTextState.text
            TerminalDebugLog.log(.ime, "unmarkText committed=\(TerminalDebugLog.describe(committedText))")
            performTextEdit(notifySelection: shouldNotifySelectionChange) { view in
                markedTextState.clear()
                view.surface?.preedit("")
                if let committedText, !committedText.isEmpty {
                    sendTypedText(committedText, to: view)
                }
            }
        }

        func markedTextRange() -> TerminalTextRange? {
            guard markedTextState.hasMarkedText else { return nil }
            return TerminalTextRange(
                location: document.position(ofMarkedOffset: markedTextState.markedRange.location),
                length: markedTextState.markedRange.length,
            )
        }

        func selectedTextRange() -> TerminalTextRange {
            TerminalTextRange(
                location: document.position(ofMarkedOffset: markedTextState.selectedRange.location),
                length: markedTextState.selectedRange.length,
            )
        }

        func setSelectedTextRange(_ range: UITextRange?) {
            let clampedRange = if let range = range as? TerminalTextRange {
                document.markedRange(of: NSRange(location: range.location, length: range.length))
            } else {
                NSRange(location: 0, length: 0)
            }
            guard markedTextState.selectedRange != clampedRange else { return }
            TerminalDebugLog.log(.ime, "setSelectedTextRange range=\(TerminalDebugLog.describe(clampedRange))")
            if let view { view.inputDelegate?.selectionWillChange(view) }
            markedTextState.setMarkedText(markedTextState.text, selectedRange: clampedRange)
            if let view { view.inputDelegate?.selectionDidChange(view) }
        }

        func text(in range: TerminalTextRange) -> String? {
            let document = document
            guard range.location >= 0, range.length >= 0, range.location + range.length <= document.length else {
                return nil
            }
            let markedRange = document.markedRange(of: NSRange(location: range.location, length: range.length))
            return markedTextState.text(in: markedRange)
        }

        func deleteBackwardInMarkedText() -> Bool {
            guard view != nil, markedTextState.hasMarkedText else { return false }
            TerminalDebugLog.log(
                .ime,
                "deleteBackwardInMarkedText selected=\(TerminalDebugLog.describe(markedTextState.selectedRange))",
            )
            performTextEdit(notifySelection: shouldNotifySelectionChange) { view in
                _ = markedTextState.deleteBackward()
                view.surface?.preedit(markedTextState.text ?? "")
            }
            return true
        }

        func notifyGeometryDidChange(reason: String) {
            guard let view else { return }
            TerminalDebugLog.log(
                .ime,
                "notifyGeometryDidChange reason=\(reason) selected=\(TerminalDebugLog.describe(markedTextState.selectedRange)) documentLength=\(markedTextState.documentLength) marked=\(hasMarkedText)",
            )
            view.inputDelegate?.selectionWillChange(view)
            view.inputDelegate?.selectionDidChange(view)
            if view.isFirstResponder {
                view.reloadInputViews()
            }
        }

        private var shouldNotifySelectionChange: Bool {
            hasMarkedText
                || markedTextState.selectedRange.location != 0
                || markedTextState.selectedRange.length != 0
        }

        private func performTextEdit(
            notifySelection: Bool,
            _ body: (UITerminalView) -> Void,
        ) {
            guard let view else { return }
            view.inputDelegate?.textWillChange(view)
            if notifySelection { view.inputDelegate?.selectionWillChange(view) }
            body(view)
            view.refreshInputAccessoryContent()
            if notifySelection { view.inputDelegate?.selectionDidChange(view) }
            view.inputDelegate?.textDidChange(view)
        }
    }
#endif
