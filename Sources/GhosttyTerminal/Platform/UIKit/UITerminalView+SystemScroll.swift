//
//  UITerminalView+SystemScroll.swift
//  libghostty-spm
//

#if canImport(UIKit)
    #if !targetEnvironment(macCatalyst)
        import CoreGraphics
        import Foundation
        import GhosttyKit
        import QuartzCore
        import UIKit

        /// Invisible UIScrollView lending its pan physics and rubber band to the terminal view.
        final class TerminalScrollDriverView: UIScrollView {
            var shouldBeginPan: (() -> Bool)?

            override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
                if gestureRecognizer === panGestureRecognizer, let shouldBeginPan, !shouldBeginPan() {
                    return false
                }
                return super.gestureRecognizerShouldBegin(gestureRecognizer)
            }

            override func hitTest(_: CGPoint, with _: UIEvent?) -> UIView? {
                nil
            }
        }

        struct SystemScrollState {
            var driver: TerminalScrollDriverView?
            /// Separate delegate object so `UITerminalView` exposes no `UIScrollViewDelegate` methods to host subclasses.
            var delegate: TerminalScrollDriverDelegate?
            var overscrollFill: CALayer?
            var isSyncing = false
            var isUIKitMoving = false
            /// Whether the drag under way has moved the scroll view yet.
            var dragHasScrolled = false
            var lastDidScroll: CFTimeInterval = 0
            /// Display-link row alignment; `UIScrollView.setContentOffset(_:animated:)` cannot be cancelled mid-flight.
            var alignLink: CADisplayLink?
            var alignFrom: CGFloat = 0
            var alignTo: CGFloat = 0
            var alignStart: CFTimeInterval = 0
            var alignCurve = TerminalScrollAlignmentCurve(distance: 0, velocity: 0, longest: 0)
            var releaseVelocity: CGFloat = 0
            var motionDirection: CGFloat = 0
            var lastOffset: CGFloat = 0
            var caughtDirection: CGFloat = 0
            var frameWaitSuspendedUntil: CFTimeInterval = 0
            var frameWaitMisses = 0
            /// Pixels the engine moved ahead of the scroll view during active scrolling (flushed at rest).
            var shiftPixels = 0
            var resyncToken = 0
        }

        extension UITerminalView {
            static let systemScrollAlignDuration: TimeInterval = 0.25
            static let systemScrollAlignMinimumVelocity: CGFloat = 20

            var systemScrollIsActive: Bool {
                systemScroll.driver != nil && surface?.smoothScrollPosition()?.isAvailable == true
            }

            var systemPanWouldBegin: Bool {
                systemScrollIsActive && touchSelection.range == nil
            }

            var systemScrollInMotion: Bool {
                guard let driver = systemScroll.driver else { return false }
                return driver.isDecelerating || systemScroll.isUIKitMoving || systemScroll.alignLink != nil
            }

            var systemScrollIsBusy: Bool {
                systemScrollBusy(countingRecentScroll: true)
            }

            var systemScrollMovedRecently: Bool {
                systemScroll.driver != nil && CACurrentMediaTime() - systemScroll.lastDidScroll < 0.1
            }

            var systemScrollIsOutOfRange: Bool {
                guard let driver = systemScroll.driver else { return false }
                return TerminalScrollOffsetMapping.isOutOfRange(
                    offset: driver.contentOffset.y,
                    maxOffset: max(0, driver.contentSize.height - driver.bounds.height),
                    unit: contentOffsetUnit,
                )
            }

            func systemScrollBusy(countingRecentScroll: Bool, countingOutOfRange: Bool = true) -> Bool {
                guard let driver = systemScroll.driver else { return false }
                if driver.isTracking || driver.isDragging || systemScrollInMotion || momentumScroll.panIsActive {
                    return true
                }
                if countingRecentScroll, CACurrentMediaTime() - systemScroll.lastDidScroll < 0.05 {
                    return true
                }
                return countingOutOfRange && systemScrollIsOutOfRange
            }

            var contentOffsetUnit: CGFloat {
                #if !os(visionOS)
                    if let screen = window?.screen { return 1 / screen.scale }
                #endif
                let scale = traitCollection.displayScale
                return scale > 0 ? 1 / scale : 0.5
            }

            func installSystemScrollDriver() {
                guard systemScroll.driver == nil else { return }
                TerminalMainTurnClock.install()
                let driver = TerminalScrollDriverView(frame: bounds)
                driver.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                driver.backgroundColor = .clear
                driver.showsVerticalScrollIndicator = false
                driver.showsHorizontalScrollIndicator = false
                driver.contentInsetAdjustmentBehavior = .never
                driver.alwaysBounceVertical = false
                driver.alwaysBounceHorizontal = false
                driver.decelerationRate = .normal
                driver.scrollsToTop = false
                let delegate = TerminalScrollDriverDelegate(view: self)
                driver.delegate = delegate
                driver.isAccessibilityElement = false
                driver.accessibilityElementsHidden = true
                driver.panGestureRecognizer.maximumNumberOfTouches = 1
                driver.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
                driver.shouldBeginPan = { [weak self] in self?.systemPanWouldBegin ?? false }
                insertSubview(driver, at: 0)
                addGestureRecognizer(driver.panGestureRecognizer)
                systemScroll.driver = driver
                systemScroll.delegate = delegate

                let fill = CALayer()
                fill.isHidden = true
                fill.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
                layer.insertSublayer(fill, at: 0)
                systemScroll.overscrollFill = fill
            }

            func systemScrollMapping() -> (TerminalScrollOffsetMapping, TerminalSmoothScrollPosition)? {
                guard let driver = systemScroll.driver, let position = surface?.smoothScrollPosition() else {
                    return nil
                }
                let scale = resolvedDisplayScale()
                let mapping = TerminalScrollOffsetMapping(
                    scale: scale,
                    cellHeight: position.cellHeight,
                    engineMax: position.maxPixels,
                    viewMax: max(0, driver.contentSize.height - driver.bounds.height) * scale,
                    shift: systemScroll.shiftPixels,
                )
                return (mapping, position)
            }

            // MARK: - Alignment

            @discardableResult
            func systemScrollStop() -> Bool {
                guard let driver = systemScroll.driver, systemScrollInMotion else { return false }
                systemScroll.caughtDirection = systemScroll.motionDirection
                systemScrollCancelAlign()
                if driver.isDecelerating || systemScroll.isUIKitMoving {
                    driver.setContentOffset(driver.contentOffset, animated: false)
                }
                systemScroll.isUIKitMoving = false
                return true
            }

            func systemScrollCancelAlign() {
                systemScroll.alignLink?.invalidate()
                systemScroll.alignLink = nil
            }

            func systemScrollAlign(animated: Bool, velocity: CGFloat = 0, lifted: Bool = false) {
                guard let driver = systemScroll.driver, let (mapping, position) = systemScrollMapping(),
                      position.isAvailable else { return }
                guard lifted || (!driver.isTracking && !driver.isDragging), !momentumScroll.panIsActive else { return }
                let travel = abs(velocity) < Self.systemScrollAlignMinimumVelocity ? 0 : velocity
                let caught = systemScroll.caughtDirection
                systemScroll.caughtDirection = 0
                let direction = travel != 0 ? travel : (animated ? caught : 0)
                let aligned = mapping.restingRow(enginePixels: position.pixels, travel: Double(direction))
                let targetPixels = mapping.offsetPixels(enginePixels: aligned)
                let offsetPixels = driver.contentOffset.y * mapping.scale
                guard Double(aligned) != position.pixels || abs(offsetPixels - targetPixels) > 0.5 else { return }

                let targetPoints = targetPixels / mapping.scale
                if TerminalScrollOffsetMapping.rounds(targetPoints, onto: driver.contentOffset.y, unit: contentOffsetUnit) {
                    surface?.smoothScroll(byPixels: position.pixels(to: aligned))
                    return
                }
                systemScrollCancelAlign()
                guard animated else {
                    driver.contentOffset = CGPoint(x: 0, y: targetPoints)
                    return
                }
                systemScroll.alignFrom = driver.contentOffset.y
                systemScroll.alignTo = targetPoints
                systemScroll.alignStart = 0
                systemScroll.alignCurve = TerminalScrollAlignmentCurve(
                    distance: targetPoints - driver.contentOffset.y,
                    velocity: travel,
                    longest: Self.systemScrollAlignDuration,
                )
                let link = CADisplayLink(target: self, selector: #selector(systemScrollAlignFrame(_:)))
                link.preferredFrameRateRange = Self.scrollFrameRateRange
                link.add(to: .main, forMode: .common)
                systemScroll.alignLink = link
            }

            @objc func systemScrollAlignFrame(_ link: CADisplayLink) {
                guard let driver = systemScroll.driver, systemScroll.alignLink === link else {
                    link.invalidate()
                    return
                }
                if systemScroll.alignStart == 0 {
                    systemScroll.alignStart = link.timestamp
                }
                let curve = systemScroll.alignCurve
                let progress = min(1, CGFloat((link.targetTimestamp - systemScroll.alignStart) / curve.duration))
                let eased = curve.value(at: progress)
                driver.contentOffset = CGPoint(
                    x: 0,
                    y: systemScroll.alignFrom + (systemScroll.alignTo - systemScroll.alignFrom) * eased,
                )
                if progress >= 1 {
                    systemScrollCancelAlign()
                    systemScrollSettled()
                }
            }

            // MARK: - Engine Sync & Overscroll

            func systemScrollSyncFromEngine(afterMotion: Bool = false) {
                guard let driver = systemScroll.driver, bounds.height > 0,
                      let position = surface?.smoothScrollPosition() else { return }
                let scale = resolvedDisplayScale()
                let engineMax = position.maxPixels
                let size = CGSize(width: bounds.width, height: bounds.height + CGFloat(engineMax) / scale)
                if systemScrollBusy(countingRecentScroll: !afterMotion) {
                    let viewMax = Int((max(0, driver.contentSize.height - driver.bounds.height) * scale).rounded())
                    if position.isAtBottom {
                        systemScroll.shiftPixels = engineMax - viewMax
                    } else if driver.contentSize.height < size.height {
                        systemScroll.isSyncing = true
                        driver.contentSize = CGSize(
                            width: size.width,
                            height: size.height - CGFloat(systemScroll.shiftPixels) / scale,
                        )
                        systemScroll.isSyncing = false
                    }
                    return
                }
                let target = CGFloat(position.pixels) / scale
                systemScroll.isSyncing = true
                if driver.contentSize != size {
                    driver.contentSize = size
                }
                if abs(driver.contentOffset.y - target) > 0.001 || driver.contentOffset.x != 0 {
                    driver.contentOffset = CGPoint(x: 0, y: target)
                }
                systemScroll.isSyncing = false
                applyOverscroll(0)
                systemScroll.shiftPixels = 0
            }

            /// Whole-pixel sublayer translation for rubber-band bounce without resampling blur.
            func applyOverscroll(_ shown: CGFloat) {
                let pixels = shown.rounded()
                let points = pixels / resolvedDisplayScale()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.sublayerTransform = pixels == 0
                    ? CATransform3DIdentity
                    : CATransform3DMakeTranslation(0, points, 0)
                if let fill = systemScroll.overscrollFill {
                    fill.isHidden = pixels == 0
                    if pixels != 0 {
                        let height = abs(points)
                        fill.frame = CGRect(x: 0, y: points > 0 ? -height : bounds.height, width: bounds.width, height: height)
                        fill.backgroundColor = terminalBackgroundColor.cgColor
                    }
                }
                CATransaction.commit()
            }

            private var terminalBackgroundColor: UIColor {
                let color = core.controller?.backgroundColor ?? TerminalColor(red: 0, green: 0, blue: 0)
                return UIColor(
                    red: CGFloat(color.red) / 255,
                    green: CGFloat(color.green) / 255,
                    blue: CGFloat(color.blue) / 255,
                    alpha: 1,
                )
            }

            func systemScrollSettled() {
                if let driver = systemScroll.driver, driver.isTracking || driver.isDragging || momentumScroll.panIsActive {
                    return
                }
                if !scrollRestsAnywhere {
                    systemScrollAlign(animated: true)
                }
                if systemScroll.alignLink == nil {
                    systemScrollSyncFromEngine(afterMotion: true)
                }
            }

            func systemScrollBarChanged() {
                let busy = systemScrollIsBusy
                systemScrollSyncFromEngine()
                if busy {
                    systemScrollResyncSoon()
                }
            }

            func systemScrollResyncSoon() {
                systemScroll.resyncToken += 1
                let token = systemScroll.resyncToken
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self, systemScroll.resyncToken == token, !systemScrollIsBusy else { return }
                    systemScrollSyncFromEngine()
                }
            }
        }
    #endif
#endif
