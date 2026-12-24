//
//  UITerminalView+TouchSelection.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import CoreGraphics
    import Foundation
    import UIKit

    /// System text loupe over a dragged selection endpoint (iOS 17+, excluded on visionOS).
    @MainActor
    final class TerminalTouchSelectionLoupe {
        private var session: AnyObject?

        init(at point: CGPoint, from widget: UIView?, in view: UIView) {
            #if !os(visionOS)
                if #available(iOS 17.0, *) {
                    session = UITextLoupeSession.begin(at: point, fromSelectionWidgetView: widget, in: view)
                }
            #endif
        }

        func move(to point: CGPoint, caret: CGRect) {
            #if !os(visionOS)
                if #available(iOS 17.0, *), let session = session as? UITextLoupeSession {
                    session.move(to: point, withCaretRect: caret, trackingCaret: !caret.isNull)
                }
            #endif
        }

        func invalidate() {
            #if !os(visionOS)
                if #available(iOS 17.0, *) {
                    (session as? UITextLoupeSession)?.invalidate()
                }
            #endif
            session = nil
        }

        isolated deinit { invalidate() }
    }

    struct TouchSelectionState {
        struct DragState {
            var endpoint: TerminalTouchSelectionOverlay.Endpoint
            var origin: CGPoint?
            var point: CGPoint?
            var scrollTask: Task<Void, Never>?
            var loupe: TerminalTouchSelectionLoupe?
        }

        struct ActiveSelection {
            var range: ClosedRange<Int>
            var grid: TerminalSelectionGrid
            weak var surface: TerminalSurface?
            var text: String
            var pivot: ClosedRange<Int>?
            var selectsRows: Bool
            var overlay: TerminalTouchSelectionOverlay
            var lastValidation: TimeInterval = 0
            var rowTextCells: [Int: ClosedRange<Int>?] = [:]
            var panUsesSelection = false
            var drag: DragState?
        }

        #if targetEnvironment(macCatalyst)
            var enabled = false
        #else
            var enabled = true
        #endif
        var lastInputWasDirect = true
        var active: ActiveSelection?
        var menuPoint: CGPoint?
        var menuVisible = false
        var menuResponder: UIView?
        var tapRecognizers: [UITapGestureRecognizer] = []
        var tapBeganWithMenu = false
        var tapStopsMomentum = false
        var scrollGesture: TerminalTouchPanGestureRecognizer?
        var pendingAction: (() -> Void)?
        var loupeEnabled = true
        var viewportBeforeSelection: (offset: Int, atBottom: Bool)?
        var autoscrolledOffset: Int?

        var range: ClosedRange<Int>? { active?.range }
        var overlay: TerminalTouchSelectionOverlay? { active?.overlay }
    }

    extension UITerminalView {
        var touchViewportOffset: Int {
            Int(core.bridge.scrollbar?.offset ?? 0)
        }

        func touchSelectionGrid() -> TerminalSelectionGrid? {
            guard let surface, let metrics = surface.size(),
                  let first = surface.readCells(0 ... 0, columns: Int(metrics.columns), viewport: true)
            else { return nil }
            return TerminalSelectionGrid(
                metrics: metrics, scale: resolvedDisplayScale(),
                firstBaseline: first.firstBaseline, imeBottom: surface.imePoint().y,
            )
        }

        func beginTouchSelection(
            at point: CGPoint,
            selectAll: Bool,
            selectLine: Bool = false,
            fromLongPress: Bool = false,
        ) {
            guard usesInlineTextSelection, window != nil, let surface, let grid = touchSelectionGrid() else { return }
            stopMomentumScrolling(settle: .none)
            let point = settleScrollNow(keeping: point)
            let viewportOffset = surface.smoothScrollPosition().flatMap { $0.isAvailable ? $0.row : nil }
                ?? touchViewportOffset
            let cell = grid.cell(at: point, viewportOffset: viewportOffset)
            let total = max(grid.rows, Int(core.bridge.scrollbar?.total ?? UInt64(grid.rows)))
            let range: ClosedRange<Int>
            if selectAll {
                guard let last = surface.lastTextCell(rows: total, columns: grid.columns) else { return }
                range = 0 ... last
            } else if selectLine {
                let start = cell / grid.columns * grid.columns
                range = start ... (start + grid.columns - 1)
            } else {
                let word = surface.wordCells(at: cell, columns: grid.columns)
                if let text = surface.readCells(word, columns: grid.columns)?.text,
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    range = word
                } else if fromLongPress {
                    dismissTouchSelection(restoringViewport: false)
                    presentTouchMenu(at: point)
                    return
                } else {
                    let visibleRows = viewportOffset ..< min(total, viewportOffset + grid.rows)
                    guard let row = surface.nearestTextRow(
                        to: cell / grid.columns, in: visibleRows, columns: grid.columns,
                    ), let textCells = surface.textCells(inRow: row, columns: grid.columns) else { return }
                    range = textCells
                }
            }
            guard let text = surface.readCells(range, columns: grid.columns)?.text, !text.isEmpty else { return }
            let viewportBefore = touchSelection.autoscrolledOffset == nil
                ? currentTouchViewport(rows: grid.rows, offset: viewportOffset)
                : touchSelection.viewportBeforeSelection ?? currentTouchViewport(rows: grid.rows, offset: viewportOffset)
            let autoscrolled = touchSelection.autoscrolledOffset
            dismissTouchSelection(restoringViewport: false)
            touchSelection.viewportBeforeSelection = viewportBefore
            touchSelection.autoscrolledOffset = autoscrolled
            _ = surface.performBindingAction("clear_selection")

            let overlay = TerminalTouchSelectionOverlay(frame: bounds)
            overlay.onDrag = { [weak self] endpoint, gesture in self?.dragTouchSelection(endpoint, gesture: gesture) }
            touchSelection.menuPoint = point
            touchSelection.active = TouchSelectionState.ActiveSelection(
                range: range,
                grid: grid,
                surface: surface,
                text: text,
                pivot: fromLongPress ? range : surface.glyphCells(at: range.lowerBound, columns: grid.columns),
                selectsRows: selectLine,
                overlay: overlay,
                drag: fromLongPress ? .init(endpoint: .end) : nil,
            )
            addSubview(overlay)
            overlay.update(grid: grid, range: range, offset: viewportOffset, textCells: touchSelectionTextCells)
            if fromLongPress {
                beginTouchSelectionLoupe(at: point, from: nil)
            } else {
                presentTouchSelectionMenu(at: point)
            }
        }

        func dismissTouchSelection(restoringViewport: Bool = true) {
            let viewportBefore = touchSelection.viewportBeforeSelection
            let autoscrolled = touchSelection.autoscrolledOffset
            touchSelection.viewportBeforeSelection = nil
            touchSelection.autoscrolledOffset = nil
            if restoringViewport, let viewportBefore, let autoscrolled, autoscrolled == touchViewportOffset {
                restoreTouchViewport(viewportBefore)
            }
            guard touchSelection.active != nil || isTouchMenuVisible else { return }
            stopMomentumScrolling()
            if let active = touchSelection.active {
                active.drag?.loupe?.invalidate()
                active.drag?.scrollTask?.cancel()
                active.overlay.removeFromSuperview()
                touchSelection.active = nil
            }
            if touchSelection.enabled {
                dismissEditMenu()
            }
        }

        private func currentTouchViewport(rows: Int, offset: Int) -> (offset: Int, atBottom: Bool) {
            let total = Int(core.bridge.scrollbar?.total ?? UInt64(rows))
            return (offset, offset + rows >= total)
        }

        private func restoreTouchViewport(_ viewport: (offset: Int, atBottom: Bool)) {
            guard let surface else { return }
            if viewport.atBottom {
                _ = surface.performBindingAction("scroll_to_bottom")
            } else {
                _ = surface.scrollToRow(UInt(viewport.offset))
            }
            core.requestImmediateTick()
        }

        func refreshTouchSelection() {
            guard let active = touchSelection.active else { return }
            var grid = active.grid
            guard surface === active.surface, let metrics = surface?.size(),
                  Int(metrics.columns) == grid.columns,
                  CGFloat(metrics.cellWidthPixels) / resolvedDisplayScale() == grid.cellSize.width,
                  CGFloat(metrics.cellHeightPixels) / resolvedDisplayScale() == grid.cellSize.height
            else {
                dismissTouchSelection()
                return
            }
            if Int(metrics.rows) != grid.rows {
                guard let resized = touchSelectionGrid(),
                      surface?.readCells(active.range, columns: grid.columns)?.text == active.text
                else {
                    dismissTouchSelection()
                    return
                }
                grid = resized
                touchSelection.active?.grid = resized
            }
            let now = Date.timeIntervalSinceReferenceDate
            if now - active.lastValidation > 0.25, active.drag?.point == nil {
                touchSelection.active?.lastValidation = now
                touchSelection.active?.rowTextCells = [:]
                guard surface?.readCells(active.range, columns: grid.columns)?.text == active.text else {
                    dismissTouchSelection()
                    return
                }
            }
            active.overlay.frame = bounds
            active.overlay.update(
                grid: grid, range: active.range, offset: touchViewportOffset, textCells: touchSelectionTextCells,
            )
        }

        func touchSelectionTextCells(inRow row: Int) -> ClosedRange<Int>? {
            if let cached = touchSelection.active?.rowTextCells[row] { return cached }
            guard let grid = touchSelection.active?.grid else { return nil }
            let cells = surface?.textCells(inRow: row, columns: grid.columns)
            touchSelection.active?.rowTextCells[row] = .some(cells)
            return cells
        }

        func selectionStartColumn(_ selection: TerminalSurface.SelectionResult) -> Int {
            guard selection.topLeftX >= 0, let grid = touchSelectionGrid() else { return 0 }
            let column = ((CGFloat(selection.topLeftX) - grid.origin.x) / grid.cellSize.width).rounded()
            return min(grid.columns - 1, max(0, Int(column)))
        }

        func copyTouchSelection() -> Bool {
            guard let active = touchSelection.active,
                  let text = surface?.readCells(active.range, columns: active.grid.columns)?.text,
                  text == active.text, !text.isEmpty
            else { return false }
            let copied = TerminalCopyText.clean(text, startColumn: active.range.lowerBound % active.grid.columns)
            writeToPasteboard(copied)
            dismissTouchSelection()
            return true
        }

        // MARK: - Selection Drag & Autoscroll

        func dragTouchSelection(_ endpoint: TerminalTouchSelectionOverlay.Endpoint, gesture: UIPanGestureRecognizer) {
            guard let active = touchSelection.active else { return }
            switch gesture.state {
            case .began:
                dismissEditMenu()
                let cell = endpoint == .start ? active.range.lowerBound : active.range.upperBound
                let fixed = endpoint == .start ? active.range.upperBound : active.range.lowerBound
                touchSelection.active?.pivot = surface?.glyphCells(at: fixed, columns: active.grid.columns)
                let rect = active.grid.rect(for: cell, viewportOffset: touchViewportOffset)
                touchSelection.active?.drag = .init(endpoint: endpoint, origin: CGPoint(x: rect.midX, y: rect.midY))
                beginTouchSelectionLoupe(at: gesture.location(in: self), from: gesture.view)
                #if !targetEnvironment(macCatalyst)
                    softwareKeyboard.tapCandidateArmed = false
                #endif
            case .changed, .ended:
                guard let origin = touchSelection.active?.drag?.origin else { return }
                let delta = gesture.translation(in: self)
                let point = CGPoint(x: origin.x + delta.x, y: origin.y + delta.y)
                stepTouchSelectionDrag(to: point, endpoint: endpoint, ended: gesture.state == .ended)
            case .cancelled, .failed:
                finishTouchSelectionDrag(at: gesture.location(in: self))
            default:
                break
            }
        }

        func stepTouchSelectionDrag(
            to point: CGPoint,
            endpoint: TerminalTouchSelectionOverlay.Endpoint,
            ended: Bool,
        ) {
            touchSelection.active?.drag?.point = point
            extendTouchSelection(to: point, endpoint: endpoint)
            if ended {
                finishTouchSelectionDrag(at: point)
            } else {
                moveTouchSelectionLoupe(to: point)
                startTouchSelectionScrolling()
            }
        }

        func extendTouchSelection(to point: CGPoint, endpoint: TerminalTouchSelectionOverlay.Endpoint) {
            guard let surface, let active = touchSelection.active else { return }
            let grid = active.grid
            let cell = grid.cell(at: point, viewportOffset: touchViewportOffset)
            let glyph = surface.glyphCells(at: cell, columns: grid.columns)
            let fixed = active.pivot
                ?? (endpoint == .start ? active.range.upperBound ... active.range.upperBound : active.range.lowerBound ... active.range.lowerBound)
            var updated = min(glyph.lowerBound, fixed.lowerBound) ... max(glyph.upperBound, fixed.upperBound)
            if active.selectsRows {
                let firstCell = updated.lowerBound / grid.columns * grid.columns
                let lastCell = updated.upperBound / grid.columns * grid.columns + grid.columns - 1
                updated = firstCell ... lastCell
            }
            guard updated != active.range,
                  let text = surface.readCells(updated, columns: grid.columns)?.text
            else { return }
            touchSelection.active?.range = updated
            touchSelection.active?.text = text
            active.overlay.update(
                grid: grid, range: updated, offset: touchViewportOffset, textCells: touchSelectionTextCells,
            )
        }

        func startTouchSelectionScrolling() {
            guard touchSelection.active?.drag?.scrollTask == nil else { return }
            touchSelection.active?.drag?.scrollTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: 80_000_000)
                    } catch {
                        return
                    }
                    guard let self, let active = touchSelection.active,
                          let drag = active.drag, let point = drag.point,
                          let bar = core.bridge.scrollbar
                    else { return }
                    let grid = active.grid
                    let top = grid.origin.y + grid.cellSize.height
                    let bottom = grid.origin.y + CGFloat(grid.rows - 1) * grid.cellSize.height
                    let direction = point.y < top ? -1 : (point.y > bottom ? 1 : 0)
                    let row = min(max(0, Int(bar.total) - grid.rows), max(0, touchViewportOffset + direction))
                    if direction != 0, row != touchViewportOffset {
                        _ = surface?.scrollToRow(UInt(row))
                        touchSelection.autoscrolledOffset = row
                        core.requestImmediateTick()
                    }
                    extendTouchSelection(to: point, endpoint: drag.endpoint)
                    moveTouchSelectionLoupe(to: point)
                }
            }
        }

        func finishTouchSelectionDrag(at point: CGPoint) {
            touchSelection.active?.drag?.loupe?.invalidate()
            touchSelection.active?.drag?.scrollTask?.cancel()
            touchSelection.active?.drag = nil
            presentTouchSelectionMenu(at: point)
        }

        // MARK: - Loupe

        func beginTouchSelectionLoupe(at point: CGPoint, from widget: UIView?) {
            endTouchSelectionLoupe()
            guard usesTouchSelectionLoupe, window != nil else { return }
            touchSelection.active?.drag?.loupe = TerminalTouchSelectionLoupe(at: point, from: widget, in: self)
            moveTouchSelectionLoupe(to: point)
        }

        func moveTouchSelectionLoupe(to point: CGPoint) {
            guard let active = touchSelection.active, let loupe = active.drag?.loupe else { return }
            let range = active.range
            let grid = active.grid
            let movesStart = range.lowerBound < (active.pivot?.lowerBound ?? range.lowerBound)
            let cell = movesStart ? range.lowerBound : range.upperBound
            let row = cell / grid.columns - touchViewportOffset
            var caret = CGRect.null
            if row >= 0, row < grid.rows {
                let rect = grid.rect(for: cell, viewportOffset: touchViewportOffset)
                caret = touchSelectionLoupeCaretRect(forEndpointCell: rect, isStart: movesStart)
            }
            loupe.move(to: point, caret: caret)
        }

        func endTouchSelectionLoupe() {
            touchSelection.active?.drag?.loupe?.invalidate()
            touchSelection.active?.drag?.loupe = nil
        }
    }
#endif
