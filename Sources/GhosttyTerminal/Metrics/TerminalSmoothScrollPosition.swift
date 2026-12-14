//
//  TerminalSmoothScrollPosition.swift
//  libghostty-spm
//

/// Live pixel-level viewport position read from the engine under its renderer
/// lock (`ghostty_surface_smooth_scroll`), never a frame behind scrollbar reports.
struct TerminalSmoothScrollPosition: Equatable {
    /// True when precision scrolling moves the viewport by the pixel right now
    /// (opted in, has scrollback, and neither mouse reporting nor alternate scroll captures it).
    var isAvailable: Bool
    var row: Int
    var maxRow: Int
    /// Sub-row offset in `0 ..< cellHeight`.
    var fraction: Double
    var cellHeight: Int

    var pixels: Double { Double(row * cellHeight) + fraction }
    var maxPixels: Int { maxRow * cellHeight }
    var isAtBottom: Bool { row >= maxRow }

    /// Scroll delta (positive toward scrollback) to reach `target` pixels from top.
    ///
    /// Computed as `fraction + Double(row * cellHeight - target)` instead of
    /// `pixels - target`: the engine subtracts the scroll from its `Float` fraction
    /// and floors the remainder into rows, so low-bit loss from adding `fraction` to
    /// `row * cellHeight` would leave the engine just under a whole row and off by one.
    func pixels(to target: Int) -> Double {
        fraction + Double(row * cellHeight - target)
    }

    /// Scroll delta to the nearer whole row (half a row rounds back up).
    var pixelsToNearestRow: Double {
        fraction * 2 <= Double(cellHeight) ? fraction : fraction - Double(cellHeight)
    }

    /// Scroll delta to the next whole row in the direction of `travel` (positive
    /// toward scrollback), avoiding back-and-forth jumps on repeated flicks.
    func pixelsToRow(following travel: Double) -> Double {
        guard fraction != 0 else { return 0 }
        guard travel != 0 else { return pixelsToNearestRow }
        return travel > 0 ? fraction : fraction - Double(cellHeight)
    }
}
