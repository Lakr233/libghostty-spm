//
//  AppTerminalView+PublicSelection.swift
//  libghostty-spm
//
//  Where the selection lies, for hosts that act on a press over it —
//  dragging the selected text out, as NSTextView does.
//

#if !canImport(UIKit) && canImport(AppKit)
    import AppKit

    public extension AppTerminalView {
        /// Where the selection lies on screen, nil when there is none or
        /// none of it is in view. See ``TerminalSurface/selectionRegion()``.
        var selectionRegion: TerminalSelectionRegion? {
            surface?.selectionRegion()
        }

        /// The viewport cell under `point`, in this view's coordinate
        /// system: `convert(event.locationInWindow, from: nil)`.
        func viewportCell(at point: NSPoint) -> TerminalViewportCell? {
            surface?.viewportCell(at: surfacePoint(point), scale: CGFloat(core.scaleFactor()))
        }

        /// Reads the link under a point in this view's coordinates. See
        /// ``TerminalSurface/readLink(at:)`` for the lookup and its limits.
        /// This shares ``viewportCell(at:)``'s coordinate mapping. When
        /// rendering between rows, exact hits require `.restsAnywhere`
        /// or waiting for scrolling to settle. From Ghostty's open URL,
        /// link hover, or mouse shape callbacks, schedule the read with
        /// `DispatchQueue.main.async`.
        func readLink(at point: NSPoint) -> TerminalLink? {
            guard bounds.contains(point) else { return nil }
            return surface?.readLink(at: surfacePoint(point))
        }

        /// Whether the cell under `point` (this view's coordinates) is
        /// selected. Ask it in `mouseDown` before calling `super`: true is
        /// a press on the selection, to hold for a drag; false, Ghostty's
        /// to start a new selection with.
        func selectionContains(_ point: NSPoint) -> Bool {
            surface?.selectionContains(surfacePoint(point), scale: CGFloat(core.scaleFactor())) ?? false
        }
    }

    extension AppTerminalView {
        /// The surface's top-left origin, as `mousePoint(from:)` sends it:
        /// with the part of a row a viewport resting between rows is drawn
        /// above the engine's rows (`pointerRowOffset`).
        func surfacePoint(_ point: NSPoint) -> CGPoint {
            CGPoint(x: point.x, y: bounds.height - point.y + pointerRowOffset)
        }
    }
#endif
