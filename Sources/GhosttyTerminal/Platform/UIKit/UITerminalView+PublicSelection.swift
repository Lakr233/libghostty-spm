//
//  UITerminalView+PublicSelection.swift
//  libghostty-spm
//
//  Where Ghostty's own selection lies — the pointer selection on Mac
//  Catalyst and iPad. The inline touch selection is a separate overlay
//  (`TouchSelectionState`) and is not reported here.
//

#if canImport(UIKit)
    import UIKit

    public extension UITerminalView {
        /// Where the selection lies on screen, nil when there is none or
        /// none of it is in view. See ``TerminalSurface/selectionRegion()``.
        var selectionRegion: TerminalSelectionRegion? {
            surface?.selectionRegion()
        }

        /// The viewport cell under `point`, in this view's coordinates.
        func viewportCell(at point: CGPoint) -> TerminalViewportCell? {
            surface?.viewportCell(at: surfacePoint(point), scale: resolvedDisplayScale())
        }

        /// Reads the link under a point in this view's coordinates. See
        /// ``TerminalSurface/readLink(at:)`` for the lookup and its limits.
        /// This shares ``viewportCell(at:)``'s coordinate mapping. When
        /// rendering between rows, exact hits require `.restsAnywhere`
        /// or waiting for scrolling to settle. From Ghostty's open URL,
        /// link hover, or mouse shape callbacks, schedule the read with
        /// `DispatchQueue.main.async`.
        func readLink(at point: CGPoint) -> TerminalLink? {
            guard bounds.contains(point) else { return nil }
            return surface?.readLink(at: surfacePoint(point))
        }

        /// Whether the cell under `point` (this view's coordinates) is
        /// selected.
        func selectionContains(_ point: CGPoint) -> Bool {
            surface?.selectionContains(surfacePoint(point), scale: resolvedDisplayScale()) ?? false
        }
    }

    extension UITerminalView {
        /// `point` as `sendPointerPosition` sends it: with the part of a
        /// row a viewport resting between rows is drawn above the engine's
        /// rows (`pointerRowOffset`).
        func surfacePoint(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x, y: point.y + pointerRowOffset)
        }
    }
#endif
