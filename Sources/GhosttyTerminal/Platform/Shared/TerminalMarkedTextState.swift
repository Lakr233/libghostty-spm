import Foundation

/// Platform-agnostic IME marked-text editing state shared by AppKit and UIKit.
struct TerminalMarkedTextState {
    private(set) var text: String?
    private(set) var selectedRange = NSRange(location: 0, length: 0)

    var hasMarkedText: Bool { text?.isEmpty == false }
    var documentLength: Int { text?.utf16.count ?? 0 }

    var markedRange: NSRange {
        hasMarkedText ? NSRange(location: 0, length: documentLength) : NSRange(location: NSNotFound, length: 0)
    }

    var currentSelectedRange: NSRange {
        hasMarkedText ? selectedRange : NSRange(location: NSNotFound, length: 0)
    }

    mutating func setMarkedText(_ text: String?, selectedRange: NSRange) {
        let normalizedText = text.flatMap { $0.isEmpty ? nil : $0 }
        self.text = normalizedText
        self.selectedRange = clampedRange(selectedRange, in: normalizedText)
    }

    mutating func clear() {
        text = nil
        selectedRange = NSRange(location: 0, length: 0)
    }

    mutating func deleteBackward() -> Bool {
        guard let text, !text.isEmpty else { return false }

        let mutableText = NSMutableString(string: text)
        let deletionRange: NSRange
        if selectedRange.length > 0 {
            deletionRange = selectedRange
        } else if selectedRange.location > 0 {
            // Delete a full scalar so an astral character never splits into a lone surrogate.
            var start = selectedRange.location - 1
            if start > 0,
               UTF16.isTrailSurrogate(mutableText.character(at: start)),
               UTF16.isLeadSurrogate(mutableText.character(at: start - 1))
            {
                start -= 1
            }
            deletionRange = NSRange(location: start, length: selectedRange.location - start)
        } else {
            return true
        }

        mutableText.deleteCharacters(in: deletionRange)
        let updatedText = mutableText as String
        self.text = updatedText.isEmpty ? nil : updatedText
        selectedRange = NSRange(location: self.text == nil ? 0 : deletionRange.location, length: 0)
        return true
    }

    func text(in range: NSRange) -> String? {
        guard let text else { return range.length == 0 ? "" : nil }
        let nsText = text as NSString
        guard range.location >= 0, range.length >= 0,
              range.location + range.length <= nsText.length else { return nil }
        return nsText.substring(with: range)
    }

    func clampedRange(_ range: NSRange) -> NSRange {
        clampedRange(range, in: text)
    }

    private func clampedRange(_ range: NSRange, in text: String?) -> NSRange {
        let length = text?.utf16.count ?? 0
        let location = min(max(range.location, 0), length)
        let end = min(max(range.location + range.length, location), length)
        return NSRange(location: location, length: end - location)
    }
}

/// Translates between system document positions (leading empty anchor + marked text)
/// and marked-text offsets.
struct TerminalInputDocument {
    let anchorLength: Int
    let markedLength: Int

    var length: Int { anchorLength + markedLength }

    func position(ofMarkedOffset offset: Int) -> Int {
        anchorLength + min(max(offset, 0), markedLength)
    }

    func markedOffset(of position: Int) -> Int {
        min(max(position - anchorLength, 0), markedLength)
    }

    func markedRange(of range: NSRange) -> NSRange {
        let start = markedOffset(of: range.location)
        let end = max(markedOffset(of: range.location + range.length), start)
        return NSRange(location: start, length: end - start)
    }
}
