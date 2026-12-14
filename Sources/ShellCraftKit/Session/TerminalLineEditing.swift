import Foundation

// MARK: - Escape Editing Actions

enum TerminalMetaEditingAction: Equatable {
    case moveBackwardWord
    case moveForwardWord
    case deleteBackwardWord
    case deleteForwardWord
}

enum TerminalCSIEditingAction: Equatable {
    case historyUp
    case historyDown
    case moveCursorLeft
    case moveCursorRight
    case moveCursorBackwardWord
    case moveCursorForwardWord
    case moveCursorToStart
    case moveCursorToEnd
    case deleteForward
    case deleteForwardWord
}

func terminalMetaEditingAction(for byte: UInt8) -> TerminalMetaEditingAction? {
    switch byte {
    case 0x08, 0x7F: .deleteBackwardWord
    case 0x62: .moveBackwardWord
    case 0x64: .deleteForwardWord
    case 0x66: .moveForwardWord
    default: nil
    }
}

func terminalCSIEditingAction(params: Data, finalByte: UInt8) -> TerminalCSIEditingAction? {
    switch finalByte {
    case 0x41: .historyUp
    case 0x42: .historyDown
    case 0x43: terminalCSIHasAltModifier(params) ? .moveCursorForwardWord : .moveCursorRight
    case 0x44: terminalCSIHasAltModifier(params) ? .moveCursorBackwardWord : .moveCursorLeft
    case 0x46: .moveCursorToEnd
    case 0x48: .moveCursorToStart
    case 0x7E:
        terminalCSIParameters(params).flatMap { values in
            values.first == 3 ? (csiHasAltModifier(values) ? .deleteForwardWord : .deleteForward) : nil
        }
    default: nil
    }
}

func terminalCSIHasAltModifier(_ params: Data) -> Bool {
    terminalCSIParameters(params).map(csiHasAltModifier) ?? false
}

/// Decodes xterm CSI modifier suffixes (`1;<mod><final>`, `3;<mod>~`), where
/// the trailing parameter stores `1 + bitmask` (Alt is bit 2).
private func csiHasAltModifier(_ values: [Int]) -> Bool {
    guard values.count > 1, let last = values.last else { return false }
    return max(last - 1, 0) & 0x2 != 0
}

private func terminalCSIParameters(_ params: Data) -> [Int]? {
    guard !params.isEmpty else { return [] }
    guard let ascii = String(data: params, encoding: .ascii) else { return nil }
    let components = ascii.split(separator: ";")
    let values = components.compactMap { Int($0) }
    return values.count == components.count ? values : nil
}

// MARK: - Rendered Input Layout

struct TerminalRenderedInputState: Equatable {
    let totalLineCount: Int
    let cursorLineOffset: Int
    let cursorColumn: Int
}

func terminalRenderedInputState(
    promptDisplayWidth: Int,
    input: String,
    cursorPosition: Int,
    terminalColumns: Int,
) -> TerminalRenderedInputState {
    let columns = max(terminalColumns, 1)
    let clamped = min(max(cursorPosition, 0), input.count)
    let cursorIndex = input.index(input.startIndex, offsetBy: clamped)
    let cursorWidth = input[..<cursorIndex].terminalWrappedDisplayWidth(after: promptDisplayWidth, terminalColumns: columns)
    let totalWidth = input[cursorIndex...].terminalWrappedDisplayWidth(after: cursorWidth, terminalColumns: columns)

    let (cursorLineOffset, cursorColumn): (Int, Int) = if cursorWidth <= 0 {
        (0, 1)
    } else if cursorWidth % columns == 0, cursorWidth >= totalWidth {
        (max((cursorWidth / columns) - 1, 0), columns)
    } else {
        (cursorWidth / columns, (cursorWidth % columns) + 1)
    }

    return TerminalRenderedInputState(
        totalLineCount: wrappedTerminalLineCount(displayWidth: totalWidth, terminalColumns: columns),
        cursorLineOffset: cursorLineOffset,
        cursorColumn: cursorColumn,
    )
}

func wrappedTerminalLineCount(displayWidth: Int, terminalColumns: Int) -> Int {
    let columns = max(terminalColumns, 1)
    return max(1, (max(displayWidth, 1) - 1) / columns + 1)
}

func terminalExpandedTabText(
    promptDisplayWidth: Int,
    input: String,
    cursorPosition: Int,
    terminalColumns: Int,
    tabWidth: Int = 8,
) -> String {
    let cursorColumn = terminalRenderedInputState(
        promptDisplayWidth: promptDisplayWidth,
        input: input,
        cursorPosition: cursorPosition,
        terminalColumns: terminalColumns,
    ).cursorColumn
    let spaces = max(1, tabWidth - (max(cursorColumn - 1, 0) % tabWidth))
    return String(repeating: " ", count: spaces)
}

func canIncrementallyAppendInput(
    previousInput: String,
    previousCursorPosition: Int,
    insertedText: String,
) -> Bool {
    !insertedText.isEmpty &&
        previousCursorPosition == previousInput.count &&
        insertedText.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
}

// MARK: - Incremental UTF-8 Decoding

/// Decodes complete UTF-8 characters, returning any trailing incomplete (but
/// potentially valid) sequence as leftover and skipping invalid bytes immediately.
func decodeUTF8Incrementally(_ data: Data) -> (String, Data) {
    var decoded = ""
    var i = data.startIndex

    while i < data.endIndex {
        let sequenceLength: Int
        switch data[i] {
        case 0x00 ... 0x7F: sequenceLength = 1
        case 0xC2 ... 0xDF: sequenceLength = 2
        case 0xE0 ... 0xEF: sequenceLength = 3
        case 0xF0 ... 0xF4: sequenceLength = 4
        default:
            i += 1
            continue
        }

        if data.endIndex - i < sequenceLength {
            // Retain trailing bytes only if all remaining bytes are valid continuations.
            if data[(i + 1)...].allSatisfy({ $0 & 0xC0 == 0x80 }) { break }
            i += 1
            continue
        }

        if let char = String(bytes: data[i ..< i + sequenceLength], encoding: .utf8) {
            decoded += char
            i += sequenceLength
        } else {
            i += 1
        }
    }

    return (decoded, i < data.endIndex ? Data(data[i...]) : Data())
}

// MARK: - Word Boundaries & Deletion

func terminalPreviousWordBoundary(in input: String, from cursorPosition: Int) -> Int {
    terminalPreviousBoundary(in: input, from: cursorPosition, isWord: \.isTerminalWordCharacter)
}

func terminalNextWordBoundary(in input: String, from cursorPosition: Int) -> Int {
    terminalNextBoundary(in: input, from: cursorPosition, isWord: \.isTerminalWordCharacter)
}

func terminalPreviousShellWordBoundary(in input: String, from cursorPosition: Int) -> Int {
    terminalPreviousBoundary(in: input, from: cursorPosition) { !$0.isTerminalWordWhitespace }
}

func terminalDeleteBackwardWord(input: String, cursorPosition: Int) -> (input: String, cursorPosition: Int) {
    terminalDeleteRange(input: input, cursorPosition: cursorPosition, boundary: terminalPreviousWordBoundary)
}

func terminalDeleteForwardWord(input: String, cursorPosition: Int) -> (input: String, cursorPosition: Int) {
    terminalDeleteRange(input: input, cursorPosition: cursorPosition, boundary: terminalNextWordBoundary)
}

func terminalDeleteBackwardShellWord(input: String, cursorPosition: Int) -> (input: String, cursorPosition: Int) {
    terminalDeleteRange(input: input, cursorPosition: cursorPosition, boundary: terminalPreviousShellWordBoundary)
}

private func terminalDeleteRange(
    input: String,
    cursorPosition: Int,
    boundary resolveBoundary: (String, Int) -> Int,
) -> (input: String, cursorPosition: Int) {
    let clamped = min(max(cursorPosition, 0), input.count)
    let boundary = resolveBoundary(input, clamped)
    let (lower, upper) = (min(clamped, boundary), max(clamped, boundary))
    guard lower < upper else { return (input, clamped) }

    var updated = input
    let start = updated.index(updated.startIndex, offsetBy: lower)
    let end = updated.index(updated.startIndex, offsetBy: upper)
    updated.removeSubrange(start ..< end)
    return (updated, lower)
}

private extension Character {
    var isTerminalWordWhitespace: Bool {
        unicodeScalars.allSatisfy(\.properties.isWhitespace)
    }

    var isTerminalWordCharacter: Bool {
        unicodeScalars.allSatisfy { $0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == "_" }
    }
}

private func terminalPreviousBoundary(in input: String, from cursorPosition: Int, isWord: (Character) -> Bool) -> Int {
    var index = input.index(input.startIndex, offsetBy: min(max(cursorPosition, 0), input.count))
    while index > input.startIndex, !isWord(input[input.index(before: index)]) {
        index = input.index(before: index)
    }
    while index > input.startIndex, isWord(input[input.index(before: index)]) {
        index = input.index(before: index)
    }
    return input.distance(from: input.startIndex, to: index)
}

private func terminalNextBoundary(in input: String, from cursorPosition: Int, isWord: (Character) -> Bool) -> Int {
    var index = input.index(input.startIndex, offsetBy: min(max(cursorPosition, 0), input.count))
    while index < input.endIndex, !isWord(input[index]) {
        index = input.index(after: index)
    }
    while index < input.endIndex, isWord(input[index]) {
        index = input.index(after: index)
    }
    return input.distance(from: input.startIndex, to: index)
}
