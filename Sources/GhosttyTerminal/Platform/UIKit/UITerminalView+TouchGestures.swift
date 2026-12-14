//
//  UITerminalView+TouchGestures.swift
//  libghostty-spm
//

#if canImport(UIKit)
    #if !targetEnvironment(macCatalyst)
        import CoreGraphics
        import Foundation
        import UIKit

        extension UITerminalView {
            func setupTouchSelectionGestures() {
                for count in 1 ... 3 {
                    let tap = UITapGestureRecognizer(target: self, action: #selector(handleSelectionTap(_:)))
                    tap.numberOfTapsRequired = count
                    tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
                    tap.delegate = self
                    addGestureRecognizer(tap)
                    touchSelection.tapRecognizers.append(tap)
                }
                touchSelection.tapRecognizers[0].require(toFail: touchSelection.tapRecognizers[1])
                touchSelection.tapRecognizers[1].require(toFail: touchSelection.tapRecognizers[2])
                updateTouchSelectionGestures()
            }

            func updateTouchSelectionGestures() {
                for tap in touchSelection.tapRecognizers {
                    tap.isEnabled = usesInlineTextSelection
                }
                touchSelection.scrollGesture?.maximumNumberOfTouches = usesInlineTextSelection ? 2 : 1
            }

            @objc func handleSelectionTap(_ gesture: UITapGestureRecognizer) {
                guard usesInlineTextSelection, gesture.state == .ended, surface != nil else { return }
                var point = gesture.location(in: self)
                if touchSelection.tapStopsMomentum {
                    stopMomentumScrolling(settle: .later)
                } else {
                    stopMomentumScrolling(settle: .none)
                    point = settleScrollNow(keeping: point)
                }
                defer {
                    touchSelection.tapBeganWithMenu = false
                    touchSelection.tapStopsMomentum = false
                }
                guard !touchSelection.tapStopsMomentum else { return }
                switch gesture.numberOfTapsRequired {
                case 3:
                    beginTouchSelection(at: point, selectAll: false, selectLine: true)
                case 2:
                    beginTouchSelection(at: point, selectAll: false)
                default:
                    if touchSelection.active != nil {
                        dismissTouchSelection()
                    } else if touchSelection.tapBeganWithMenu || isTouchMenuVisible {
                        dismissEditMenu()
                    } else if !sendTapClick(at: point) {
                        toggleSoftwareKeyboard()
                    }
                }
            }

            func handleTouchSelectionPan(_ gesture: UIPanGestureRecognizer) {
                guard let active = touchSelection.active else { return }
                let point = gesture.location(in: self)
                switch gesture.state {
                case .began:
                    stopMomentumScrolling()
                    dismissEditMenu()
                    let grid = active.grid
                    let range = active.range
                    let cell = grid.cell(at: point, viewportOffset: touchViewportOffset)
                    func near(_ endpoint: Int) -> Bool {
                        abs(cell % grid.columns - endpoint % grid.columns) < 3
                            && abs(cell / grid.columns - endpoint / grid.columns) < 2
                    }
                    let fixed: Int = if near(range.lowerBound) {
                        range.upperBound
                    } else if near(range.upperBound) {
                        range.lowerBound
                    } else {
                        active.pivot?.lowerBound ?? range.lowerBound
                    }
                    touchSelection.active?.pivot = surface?.glyphCells(at: fixed, columns: grid.columns)
                    touchSelection.active?.drag = .init(endpoint: .end)
                    beginTouchSelectionLoupe(at: point, from: nil)
                case .changed, .ended:
                    stepTouchSelectionDrag(to: point, endpoint: .end, ended: gesture.state == .ended)
                case .cancelled, .failed:
                    dismissTouchSelection()
                default:
                    break
                }
            }
        }
    #endif
#endif
