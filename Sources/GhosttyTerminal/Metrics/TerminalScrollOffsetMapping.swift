//
//  TerminalScrollOffsetMapping.swift
//  libghostty-spm
//

import CoreGraphics

/// Maps a UIKit scroll view's content offset onto the engine's viewport position
/// (both in pixels from the top of scrollback). While output grows scrollback
/// under an active drag or bounce, `viewMax` stays fixed to avoid fighting UIKit
/// tracking and `shift` tracks how far ahead the engine's bottom moved.
struct TerminalScrollOffsetMapping: Equatable {
    let scale: CGFloat
    let cellHeight: Int
    let engineMax: Int
    let viewMax: CGFloat
    let shift: Int

    /// Rubber-band overscroll outside `0 ... viewMax` (positive past top, negative past bottom).
    func overscroll(offsetPixels: CGFloat) -> CGFloat {
        if offsetPixels < 0 { return -offsetPixels }
        if offsetPixels > viewMax { return viewMax - offsetPixels }
        return 0
    }

    /// Half-pixel slack because UIKit rounds offsets to point fractions, not whole pixels.
    func isAtBottom(offsetPixels: CGFloat) -> Bool {
        offsetPixels >= viewMax - 0.5
    }

    func enginePixels(offsetPixels: CGFloat) -> Int {
        if isAtBottom(offsetPixels: offsetPixels) { return engineMax }
        let inView = min(max(0, offsetPixels), viewMax)
        return min(max(0, Int(inView.rounded()) + shift), engineMax)
    }

    func nearestRow(enginePixels position: Int) -> Int {
        let row = Int((Double(position) / Double(cellHeight)).rounded())
        return min(engineMax, row * cellHeight)
    }

    func offsetPixels(enginePixels position: Int) -> CGFloat {
        min(max(0, CGFloat(position - shift)), viewMax)
    }

    /// Aligns UIKit's proposed fling landing offset (in points) to a whole row
    /// without rounding behind `current`, which would yank the glide backward.
    func landingOffset(proposed points: CGFloat, current: CGFloat) -> CGFloat {
        let cell = CGFloat(cellHeight)
        let engine = clampedEngine(points)
        let from = clampedEngine(current)
        var aligned = (engine / cell).rounded() * cell
        // Half-pixel slack so a UIKit-rounded offset already on a row stays on it.
        if engine > from {
            aligned = max(aligned, ((from - 0.5) / cell).rounded(.up) * cell)
        } else if engine < from {
            aligned = min(aligned, ((from + 0.5) / cell).rounded(.down) * cell)
        }
        aligned = min(max(0, aligned), CGFloat(engineMax))
        return min(max(0, aligned - CGFloat(shift)), viewMax) / scale
    }

    /// Whole row to settle on: the first row in the direction of `travel`
    /// (positive toward bottom), or the nearest row when stationary.
    func restingRow(enginePixels position: Double, travel: Double) -> Int {
        let cell = Double(cellHeight)
        let row: Double
        if travel > 0 {
            row = ((position - 0.5) / cell).rounded(.up)
        } else if travel < 0 {
            row = ((position + 0.5) / cell).rounded(.down)
        } else {
            return nearestRow(enginePixels: Int(position.rounded()))
        }
        return min(engineMax, max(0, Int(row) * cellHeight))
    }

    private func clampedEngine(_ points: CGFloat) -> CGFloat {
        min(max(0, points * scale + CGFloat(shift)), CGFloat(engineMax))
    }

    /// True when out of range by more than UIKit's rounding unit (bounce active).
    static func isOutOfRange(offset: CGFloat, maxOffset: CGFloat, unit: CGFloat) -> Bool {
        offset < -unit || offset > maxOffset + unit
    }

    /// Where a finger that went `travel` points down takes a scroll view resting at `offset`, short of the rubber band.
    static func offset(dragging offset: CGFloat, by travel: CGFloat, maxOffset: CGFloat) -> CGFloat {
        min(max(0, offset - travel), maxOffset)
    }

    /// True when UIKit rounds `target` onto `current` (writing it triggers no `scrollViewDidScroll`).
    static func rounds(_ target: CGFloat, onto current: CGFloat, unit: CGFloat) -> Bool {
        abs((target / unit).rounded() * unit - current) < unit / 2
    }
}
