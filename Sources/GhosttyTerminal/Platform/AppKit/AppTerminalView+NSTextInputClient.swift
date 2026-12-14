//
//  AppTerminalView+NSTextInputClient.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/17.
//

#if !canImport(UIKit) && canImport(AppKit)
    import AppKit
    import Foundation
    import GhosttyKit

    extension AppTerminalView: @preconcurrency NSTextInputClient {
        open func insertText(_ string: Any, replacementRange _: NSRange) {
            guard NSApp.currentEvent != nil, let text = plainString(from: string) else { return }
            unmarkText()
            if accumulatedTexts != nil {
                accumulatedTexts?.append(text)
            } else {
                surface?.paste(text: text)
            }
        }

        open func setMarkedText(
            _ string: Any,
            selectedRange: NSRange,
            replacementRange _: NSRange,
        ) {
            guard let text = plainString(from: string) else { return }
            markedTextState.setMarkedText(text, selectedRange: selectedRange)
            if accumulatedTexts == nil {
                syncPreedit()
            }
        }

        open func unmarkText() {
            guard markedTextState.hasMarkedText else { return }
            markedTextState.clear()
            syncPreedit()
        }

        open func selectedRange() -> NSRange {
            markedTextState.currentSelectedRange
        }

        open func markedRange() -> NSRange {
            markedTextState.markedRange
        }

        open func hasMarkedText() -> Bool {
            markedTextState.hasMarkedText
        }

        open func attributedSubstring(
            forProposedRange range: NSRange,
            actualRange: NSRangePointer?,
        ) -> NSAttributedString? {
            guard markedTextState.hasMarkedText else { return nil }
            let length = markedTextState.documentLength
            let location = min(max(range.location, 0), length)
            let end = min(max(range.location + range.length, location), length)
            let clampedRange = NSRange(location: location, length: end - location)
            actualRange?.pointee = clampedRange
            return markedTextState.text(in: clampedRange).map { NSAttributedString(string: $0) }
        }

        open func validAttributesForMarkedText() -> [NSAttributedString.Key] {
            []
        }

        open func firstRect(
            forCharacterRange _: NSRange,
            actualRange _: NSRangePointer?,
        ) -> NSRect {
            guard let surface else { return .zero }

            // Ghostty's IME point y is already the cell's bottom edge.
            let point = surface.imePoint()
            let viewRect = NSRect(
                x: point.x,
                y: bounds.height - point.y,
                width: point.width,
                height: point.height,
            )

            guard let window else { return viewRect }
            return window.convertToScreen(convert(viewRect, to: nil))
        }

        open func characterIndex(for _: NSPoint) -> Int {
            NSNotFound
        }
    }

    extension AppTerminalView {
        private func plainString(from string: Any) -> String? {
            (string as? NSAttributedString)?.string ?? (string as? String)
        }

        func startCollectingText() {
            accumulatedTexts = []
        }

        func finishCollectingText() -> [String]? {
            defer { accumulatedTexts = nil }
            guard let texts = accumulatedTexts, !texts.isEmpty else { return nil }
            return texts
        }

        /// Commits an open composition on the key path; keycode 0xFFFF resolves
        /// to `.unidentified` so Ghostty encodes from the text alone.
        func commitMarkedText() {
            guard let text = markedTextState.text else { return }
            markedTextState.clear()
            syncPreedit()

            var event = ghostty_input_key_s()
            event.action = GHOSTTY_ACTION_PRESS
            event.keycode = 0xFFFF
            event.unshifted_codepoint = text.unicodeScalars.first.map(\.value) ?? 0
            text.withCString { ptr in
                event.text = ptr
                surface?.sendKeyEvent(event)
            }
        }

        func syncPreedit(clearIfNeeded: Bool = true) {
            guard let text = markedTextState.text else {
                if clearIfNeeded { surface?.preedit("") }
                return
            }
            surface?.preedit(text)
        }
    }
#endif
