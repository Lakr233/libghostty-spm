//
//  UITerminalView+UITextInput.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import CoreGraphics
    import Foundation
    import UIKit

    extension UITerminalView: UITextInput, UITextInputTraits {
        // MARK: - UITextInputTraits

        open var autocorrectionType: UITextAutocorrectionType {
            get { .no }
            set {}
        }

        open var autocapitalizationType: UITextAutocapitalizationType {
            get { .none }
            set {}
        }

        open var smartQuotesType: UITextSmartQuotesType {
            get { .no }
            set {}
        }

        open var smartDashesType: UITextSmartDashesType {
            get { .no }
            set {}
        }

        open var smartInsertDeleteType: UITextSmartInsertDeleteType {
            get { .no }
            set {}
        }

        open var spellCheckingType: UITextSpellCheckingType {
            get { .no }
            set {}
        }

        /// Off so inline predictions do not render as highlighted IME preedit while typing.
        @available(iOS 17.0, *)
        open var inlinePredictionType: UITextInlinePredictionType {
            get { .no }
            set {}
        }

        open var keyboardType: UIKeyboardType {
            get { .default }
            set {}
        }

        // MARK: - UIKeyInput

        open func insertText(_ text: String) {
            #if targetEnvironment(macCatalyst)
                // Catalyst may deliver typed keys without a press event; stop any held repeat.
                stopKeyRepeat()
            #else
                claimPendingInputMethodKeys()
            #endif
            let route = TerminalSoftwareKeyCommitRouter.route(
                text: text,
                hasMarkedText: inputHandler.hasMarkedText,
                hardwareKeyHandled: hardwareKeyboard.keyHandled,
            )

            if route == .suppressHardwareDuplicate {
                TerminalDebugLog.log(.input, "insertText suppressed text=\(TerminalDebugLog.describe(text))")
                hardwareKeyboard.keyHandled = false
                return
            }

            if route == .semanticEnter {
                _ = sendKey(.enter)
                return
            }

            commitTextInput(text)
        }

        open func deleteBackward() {
            #if targetEnvironment(macCatalyst)
                stopKeyRepeat()
            #else
                claimPendingInputMethodKeys()
            #endif
            if inputHandler.deleteBackwardInMarkedText() {
                TerminalDebugLog.log(.input, "deleteBackward handled by marked text")
                hardwareKeyboard.keyHandled = false
                return
            }

            guard !hardwareKeyboard.keyHandled else {
                TerminalDebugLog.log(.input, "deleteBackward suppressed")
                hardwareKeyboard.keyHandled = false
                return
            }

            _ = sendKey(.backspace)
        }

        // MARK: - UITextInput Marked Text

        open func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            #if !targetEnvironment(macCatalyst)
                claimPendingInputMethodKeys()
            #endif
            inputHandler.setMarkedText(markedText, selectedRange: selectedRange)
        }

        open func unmarkText() {
            #if !targetEnvironment(macCatalyst)
                claimPendingInputMethodKeys()
            #endif
            inputHandler.unmarkText()
        }

        open var markedTextRange: UITextRange? {
            inputHandler.markedTextRange()
        }

        open var markedTextStyle: [NSAttributedString.Key: Any]? {
            get { nil }
            set {}
        }

        // MARK: - UITextInput Selection

        open var selectedTextRange: UITextRange? {
            get { inputHandler.selectedTextRange() }
            set { inputHandler.setSelectedTextRange(newValue) }
        }

        // MARK: - UITextInput Positions

        open var beginningOfDocument: UITextPosition {
            TerminalTextPosition(0)
        }

        open var endOfDocument: UITextPosition {
            TerminalTextPosition(inputHandler.document.length)
        }

        open func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
            guard
                let from = fromPosition as? TerminalTextPosition,
                let to = toPosition as? TerminalTextPosition
            else { return nil }
            return TerminalTextRange(start: from, end: to)
        }

        open func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
            guard let pos = position as? TerminalTextPosition else { return nil }
            let newIndex = pos.index + offset
            guard newIndex >= 0, newIndex <= inputHandler.document.length else { return nil }
            return TerminalTextPosition(newIndex)
        }

        open func position(
            from position: UITextPosition,
            in _: UITextLayoutDirection,
            offset: Int,
        ) -> UITextPosition? {
            self.position(from: position, offset: offset)
        }

        open func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
            guard
                let lhs = position as? TerminalTextPosition,
                let rhs = other as? TerminalTextPosition
            else { return .orderedSame }
            if lhs.index < rhs.index { return .orderedAscending }
            if lhs.index > rhs.index { return .orderedDescending }
            return .orderedSame
        }

        open func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
            guard
                let from = from as? TerminalTextPosition,
                let to = toPosition as? TerminalTextPosition
            else { return 0 }
            return to.index - from.index
        }

        // MARK: - UITextInput Text

        open func text(in range: UITextRange) -> String? {
            guard let range = range as? TerminalTextRange else { return nil }
            return inputHandler.text(in: range)
        }

        open func replace(_: UITextRange, withText text: String) {
            #if !targetEnvironment(macCatalyst)
                claimPendingInputMethodKeys()
            #endif
            commitTextInput(text)
        }

        // MARK: - UITextInput Tokenizer

        open var tokenizer: any UITextInputTokenizer {
            UITextInputStringTokenizer(textInput: self)
        }

        open var textInputView: UIView {
            self
        }

        // MARK: - UITextInput Geometry

        open func firstRect(for range: UITextRange) -> CGRect {
            let baseRect = imeRect()
            if let range = range as? TerminalTextRange {
                return rect(for: range, in: baseRect, fallbackWidth: 2)
            }
            guard inputHandler.hasMarkedText, let range = markedTextRange as? TerminalTextRange else {
                return baseRect
            }
            return rect(for: range, in: baseRect, fallbackWidth: baseRect.width)
        }

        open func caretRect(for position: UITextPosition) -> CGRect {
            let baseRect = imeRect()
            let cellWidth = compositionCellWidth(in: baseRect)
            let x: CGFloat = if !inputHandler.hasMarkedText {
                baseRect.minX
            } else if let position = position as? TerminalTextPosition {
                baseRect.minX + CGFloat(inputHandler.document.markedOffset(of: position.index)) * cellWidth
            } else {
                baseRect.maxX
            }
            let rect = CGRect(x: x, y: baseRect.minY, width: cellWidth, height: baseRect.height)
            TerminalDebugLog.log(
                .ime,
                "caretRect marked=\(inputHandler.hasMarkedText) base=\(NSCoder.string(for: baseRect)) cellWidth=\(String(format: "%.2f", cellWidth)) rect=\(NSCoder.string(for: rect))",
            )
            return rect
        }

        open func selectionRects(for _: UITextRange) -> [UITextSelectionRect] {
            []
        }

        open func closestPosition(to point: CGPoint) -> UITextPosition? {
            TerminalTextPosition(textIndex(for: point))
        }

        open func closestPosition(to point: CGPoint, within _: UITextRange) -> UITextPosition? {
            closestPosition(to: point)
        }

        open func characterRange(at point: CGPoint) -> UITextRange? {
            TerminalTextRange(location: textIndex(for: point), length: 0)
        }

        open func position(
            within range: UITextRange,
            farthestIn direction: UITextLayoutDirection,
        ) -> UITextPosition? {
            switch direction {
            case .left, .up: range.start
            case .right, .down: range.end
            @unknown default: range.start
            }
        }

        open func characterRange(
            byExtending position: UITextPosition,
            in _: UITextLayoutDirection,
        ) -> UITextRange? {
            let documentLength = inputHandler.document.length
            guard documentLength > 0, let position = position as? TerminalTextPosition else {
                return TerminalTextRange(location: 0, length: 0)
            }
            let location = min(max(position.index, 0), documentLength - 1)
            return TerminalTextRange(location: location, length: 1)
        }

        open func baseWritingDirection(
            for _: UITextPosition,
            in _: UITextStorageDirection,
        ) -> NSWritingDirection {
            .leftToRight
        }

        open func setBaseWritingDirection(_: NSWritingDirection, for _: UITextRange) {}

        // MARK: - Helpers

        private func commitTextInput(_ text: String) {
            #if !targetEnvironment(macCatalyst)
                if !inputHandler.hasMarkedText, stickyModifiers.hasActiveModifiers {
                    _ = handleStickyTextInput(text)
                    return
                }
            #endif
            inputHandler.insertText(text)
        }

        /// Cursor cell row; Ghostty's IME point y is the cell's bottom edge.
        private func imeRect() -> CGRect {
            guard let surface else { return .zero }
            let point = surface.imePoint()
            return CGRect(x: point.x, y: point.y - point.height, width: point.width, height: point.height)
        }

        private func rect(
            for range: TerminalTextRange,
            in baseRect: CGRect,
            fallbackWidth: CGFloat,
        ) -> CGRect {
            let cellWidth = compositionCellWidth(in: baseRect)
            let markedRange = inputHandler.document.markedRange(
                of: NSRange(location: range.location, length: range.length),
            )
            let x = baseRect.minX + CGFloat(markedRange.location) * cellWidth
            let width = max(CGFloat(markedRange.length) * cellWidth, fallbackWidth)
            return CGRect(x: x, y: baseRect.minY, width: width, height: baseRect.height)
        }

        private func compositionCellWidth(in baseRect: CGRect) -> CGFloat {
            if baseRect.width > 0 { return max(baseRect.width, 2) }
            guard let size = surface?.size() else { return 2 }
            let scale = resolvedDisplayScale()
            guard scale > 0 else { return CGFloat(max(size.cellWidthPixels, 2)) }
            return max(CGFloat(size.cellWidthPixels) / scale, 2)
        }

        private func textIndex(for point: CGPoint) -> Int {
            let baseRect = imeRect()
            let document = inputHandler.document
            guard document.markedLength > 0 else { return document.position(ofMarkedOffset: 0) }

            let cellWidth = compositionCellWidth(in: baseRect)
            guard cellWidth > 0 else { return document.position(ofMarkedOffset: 0) }

            let rawIndex = Int(((point.x - baseRect.minX) / cellWidth).rounded(.down))
            let index = document.position(ofMarkedOffset: rawIndex)
            TerminalDebugLog.log(
                .ime,
                "textIndex point=\(NSCoder.string(for: point)) base=\(NSCoder.string(for: baseRect)) cellWidth=\(String(format: "%.2f", cellWidth)) index=\(index)",
            )
            return index
        }
    }
#endif
