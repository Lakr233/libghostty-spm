//
//  TerminalSurface+TouchSelection.swift
//  libghostty-spm
//

import CoreGraphics
import Foundation
import GhosttyKit

/// Text and viewport geometry read from a range of cells (`ghostty_surface_read_text`).
public struct TerminalCellText: Equatable, Sendable {
    /// Text in the range. Soft-wrapped rows join without a separator; hard breaks become `"\n"`.
    public let text: String
    /// Left edge and text baseline of the first visible cell in view points (padding included),
    /// or `(-1, -1)` when no part of the range is in view.
    public let firstBaseline: CGPoint
    /// `offset_start` of `ghostty_text_s`: linear viewport cell index of the first visible cell (0 when off-screen).
    public let offsetStart: Int
    /// `offset_len` of `ghostty_text_s`: offset of the last visible cell minus ``offsetStart``.
    public let offsetLength: Int
}

extension TerminalCellText {
    var topLeftX: Double { Double(firstBaseline.x) }
    var word: String { text }
    var pointX: Double { Double(firstBaseline.x) }
    var pointY: Double { Double(firstBaseline.y) }
}

public extension TerminalSurface {
    /// Reads an inclusive cell range (`row * columns + column`) without altering selection or mouse state.
    /// With `viewport`, rows count from the top of the visible screen; otherwise from the top of scrollback.
    /// Returns nil for negative ranges, non-positive `columns`, rejected reads, or a freed surface.
    func readCells(_ range: ClosedRange<Int>, columns: Int, viewport: Bool = false) -> TerminalCellText? {
        guard columns > 0, range.lowerBound >= 0, range.upperBound / columns <= Int(UInt32.max) else { return nil }
        let tag = viewport ? GHOSTTY_POINT_VIEWPORT : GHOSTTY_POINT_SCREEN
        func point(_ cell: Int) -> ghostty_point_s {
            ghostty_point_s(tag: tag, coord: GHOSTTY_POINT_COORD_EXACT, x: UInt32(cell % columns), y: UInt32(cell / columns))
        }
        let selection = ghostty_selection_s(top_left: point(range.lowerBound), bottom_right: point(range.upperBound), rectangle: false)
        return readGhosttyText { ghostty_surface_read_text($0, selection, $1) }
    }
}

extension TerminalSurface {
    /// Expands either half of a wide glyph; comparing the combined read distinguishes a spacer from an adjacent identical glyph.
    func glyphCells(at cell: Int, columns: Int) -> ClosedRange<Int> {
        let text = readCells(cell ... cell, columns: columns)?.text ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return cell ... cell }
        if cell % columns > 0,
           readCells((cell - 1) ... (cell - 1), columns: columns)?.text == text,
           readCells((cell - 1) ... cell, columns: columns)?.text == text
        {
            return (cell - 1) ... cell
        }
        if cell % columns < columns - 1,
           readCells((cell + 1) ... (cell + 1), columns: columns)?.text == text,
           readCells(cell ... (cell + 1), columns: columns)?.text == text
        {
            return cell ... (cell + 1)
        }
        return cell ... cell
    }

    func lastTextCell(rows: Int, columns: Int) -> Int? {
        guard rows > 0, columns > 0 else { return nil }
        for row in (0 ..< rows).reversed() {
            let start = row * columns, end = start + columns - 1
            guard hasNonWhitespaceText(start ... end, columns: columns) else { continue }
            return lastMatch(in: start, through: end) { hasNonWhitespaceText($0 ... end, columns: columns) }
        }
        return nil
    }

    /// Occupied text in one physical row, excluding surrounding whitespace.
    func textCells(inRow row: Int, columns: Int) -> ClosedRange<Int>? {
        guard row >= 0, columns > 0 else { return nil }
        let start = row * columns, end = start + columns - 1
        guard hasNonWhitespaceText(start ... end, columns: columns) else { return nil }
        let first = firstMatch(in: start, through: end) { hasNonWhitespaceText(start ... $0, columns: columns) }
        let last = lastMatch(in: first, through: end) { hasNonWhitespaceText($0 ... end, columns: columns) }
        return first ... last
    }

    /// Finds visible text nearest `row`, preferring the row above on a tie.
    func nearestTextRow(to row: Int, in rows: Range<Int>, columns: Int) -> Int? {
        guard columns > 0, rows.contains(row) else { return nil }
        func rowHasText(_ r: Int) -> Bool {
            hasNonWhitespaceText((r * columns) ... (r * columns + columns - 1), columns: columns)
        }
        for distance in 0 ..< rows.count {
            let above = row - distance
            if above >= rows.lowerBound, rowHasText(above) { return above }
            let below = row + distance
            if distance > 0, below < rows.upperBound, rowHasText(below) { return below }
        }
        return nil
    }

    func wordCells(at cell: Int, columns: Int) -> ClosedRange<Int> {
        let range = glyphCells(at: cell, columns: columns)
        func isWord(_ r: ClosedRange<Int>) -> Bool {
            guard let text = readCells(r, columns: columns)?.text, !text.isEmpty else { return false }
            return !text.contains { $0.isWhitespace || "\"'`|()[]{}<>".contains($0) }
        }
        guard isWord(range) else { return range }
        // Checking the single endpoint cell also detects whitespace trimmed from a range read.
        let rowStart = cell / columns * columns
        let first = firstMatch(in: rowStart, through: range.lowerBound) {
            isWord($0 ... range.upperBound) && isWord($0 ... $0)
        }
        let last = lastMatch(in: range.upperBound, through: rowStart + columns - 1) {
            isWord(range.lowerBound ... $0) && isWord($0 ... $0)
        }
        return first ... last
    }

    private func hasNonWhitespaceText(_ range: ClosedRange<Int>, columns: Int) -> Bool {
        guard let text = readCells(range, columns: columns)?.text else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func firstMatch(in lower: Int, through upper: Int, where predicate: (Int) -> Bool) -> Int {
        var lo = lower, hi = upper
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if predicate(mid) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    private func lastMatch(in lower: Int, through upper: Int, where predicate: (Int) -> Bool) -> Int {
        var lo = lower, hi = upper
        while lo < hi {
            let mid = lo + (hi - lo + 1) / 2
            if predicate(mid) { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}
