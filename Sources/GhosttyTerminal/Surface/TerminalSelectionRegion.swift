//
//  TerminalSelectionRegion.swift
//  libghostty-spm
//

import CoreGraphics
import GhosttyKit

/// A cell of the visible grid (column 0 is leftmost, row 0 is the top visible row).
public struct TerminalViewportCell: Hashable, Sendable {
    public var column: Int
    public var row: Int

    public init(column: Int, row: Int) {
        self.column = column
        self.row = row
    }
}

/// Viewport bounds of Ghostty's active selection in the terminal's own `columns` x `rows` grid.
/// Corners scrolled out of view are clipped to the top or bottom viewport row.
public struct TerminalSelectionRegion: Hashable, Sendable {
    public let topLeft: TerminalViewportCell
    public let bottomRight: TerminalViewportCell
    public let columns: Int
    public let rows: Int
    /// Block selection (Option-drag on macOS) where every row spans the same columns.
    public let isRectangle: Bool
    /// Selection continues above the viewport.
    public let isClippedAtTop: Bool
    /// Selection continues below the viewport.
    public let isClippedAtBottom: Bool

    public init(
        topLeft: TerminalViewportCell,
        bottomRight: TerminalViewportCell,
        columns: Int,
        rows: Int,
        isRectangle: Bool,
        isClippedAtTop: Bool = false,
        isClippedAtBottom: Bool = false,
    ) {
        self.topLeft = topLeft
        self.bottomRight = bottomRight
        self.columns = columns
        self.rows = rows
        self.isRectangle = isRectangle
        self.isClippedAtTop = isClippedAtTop
        self.isClippedAtBottom = isClippedAtBottom
    }

    init(_ raw: ghostty_selection_viewport_s) {
        self.init(
            topLeft: TerminalViewportCell(column: Int(raw.top_left_x), row: Int(raw.top_left_y)),
            bottomRight: TerminalViewportCell(column: Int(raw.bottom_right_x), row: Int(raw.bottom_right_y)),
            columns: Int(raw.columns),
            rows: Int(raw.rows),
            isRectangle: raw.rectangle,
            isClippedAtTop: raw.top_left_clipped,
            isClippedAtBottom: raw.bottom_right_clipped,
        )
    }

    /// Whether Ghostty counts `cell` as selected (matches `Selection.contains`).
    public func contains(_ cell: TerminalViewportCell) -> Bool {
        guard cell.row >= topLeft.row, cell.row <= bottomRight.row else { return false }
        if isRectangle || topLeft.row == bottomRight.row {
            return cell.column >= topLeft.column && cell.column <= bottomRight.column
        }
        if cell.row == topLeft.row { return cell.column >= topLeft.column }
        if cell.row == bottomRight.row { return cell.column <= bottomRight.column }
        return true
    }
}

public extension TerminalSurface {
    /// Active selection bounds in the visible grid, or nil when absent or off-screen (Patches/ghostty/0020).
    func selectionRegion() -> TerminalSelectionRegion? {
        guard let surface = rawValue else { return nil }
        var out = ghostty_selection_viewport_s()
        guard ghostty_surface_selection_viewport(surface, &out) else { return nil }
        let region = TerminalSelectionRegion(out)
        TerminalDebugLog.log(.input, "surface selectionRegion \(region.topLeft.column),\(region.topLeft.row)…\(region.bottomRight.column),\(region.bottomRight.row) grid=\(region.columns)x\(region.rows) rectangle=\(region.isRectangle) clipped=\(region.isClippedAtTop)/\(region.isClippedAtBottom)")
        return region
    }

    /// Viewport cell under `point` (view points from top-left) at backing `scale`, clamping padding to edge cells.
    func viewportCell(at point: CGPoint, scale: CGFloat) -> TerminalViewportCell? {
        guard let metrics = size(),
              let first = readCells(0 ... 0, columns: Int(metrics.columns), viewport: true),
              let grid = TerminalSelectionGrid(
                  metrics: metrics, scale: scale,
                  firstBaseline: first.firstBaseline, imeBottom: imePoint().y,
              )
        else { return nil }
        let cell = grid.cell(at: point, viewportOffset: 0)
        return TerminalViewportCell(column: cell % grid.columns, row: cell / grid.columns)
    }

    /// Whether the cell under `point` is currently selected.
    func selectionContains(_ point: CGPoint, scale: CGFloat) -> Bool {
        guard let region = selectionRegion(), let cell = viewportCell(at: point, scale: scale) else { return false }
        return region.contains(cell)
    }
}
