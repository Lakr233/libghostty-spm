//
//  UITerminalView+SystemScrollDelegate.swift
//  libghostty-spm
//

#if canImport(UIKit)
    #if !targetEnvironment(macCatalyst)
        import CoreGraphics
        import Foundation
        import GhosttyKit
        import QuartzCore
        import UIKit

        /// Records main run-loop wake time so `systemScrollWaitForFrame` budgets from turn start.
        @MainActor
        enum TerminalMainTurnClock {
            private nonisolated(unsafe) static var wokeAt: CFTimeInterval = 0
            private static var installed = false

            static func install() {
                guard !installed else { return }
                installed = true
                wokeAt = CACurrentMediaTime()
                let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, _ in
                    wokeAt = CACurrentMediaTime()
                }
                CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            }

            static var turnStart: CFTimeInterval { wokeAt }
        }

        @MainActor
        final class TerminalScrollDriverDelegate: NSObject, UIScrollViewDelegate {
            weak var view: UITerminalView?

            init(view: UITerminalView) {
                self.view = view
            }

            func scrollViewDidScroll(_ scrollView: UIScrollView) {
                view?.systemScrollDidScroll(scrollView)
            }

            func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
                view?.systemScrollWillBeginDragging(scrollView)
            }

            func scrollViewWillEndDragging(
                _ scrollView: UIScrollView,
                withVelocity velocity: CGPoint,
                targetContentOffset: UnsafeMutablePointer<CGPoint>,
            ) {
                view?.systemScrollWillEndDragging(scrollView, velocity: velocity, targetContentOffset: targetContentOffset)
            }

            func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
                view?.systemScrollDidEndDragging(scrollView, willDecelerate: decelerate)
            }

            func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
                view?.systemScrollDidEndMoving(scrollView)
            }

            func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
                view?.systemScrollDidEndMoving(scrollView)
            }
        }

        extension UITerminalView {
            // Budgeted from turn start so the Metal present still commits within a 120 Hz frame.
            static let frameWaitBudget: CFTimeInterval = 0.0065
            static let frameWaitMissLimit = 3
            static let frameWaitBackoff: CFTimeInterval = 0.25

            func systemScrollDidScroll(_ scrollView: UIScrollView) {
                guard scrollView === systemScroll.driver else { return }
                let moved = scrollView.contentOffset.y - systemScroll.lastOffset
                systemScroll.lastOffset = scrollView.contentOffset.y
                guard !systemScroll.isSyncing, let (mapping, position) = systemScrollMapping() else { return }
                systemScroll.lastDidScroll = CACurrentMediaTime()
                systemScroll.drag.scrolled()
                core.holdDisplayLinkForScroll()
                if abs(moved) > 0.01 {
                    systemScroll.motionDirection = moved > 0 ? 1 : -1
                }
                let offsetPixels = scrollView.contentOffset.y * mapping.scale
                applyOverscroll(mapping.overscroll(offsetPixels: offsetPixels))
                let delta = position.pixels(to: mapping.enginePixels(offsetPixels: offsetPixels))
                guard position.isAvailable, abs(delta) > 0.001 else { return }
                surface?.smoothScrollTracked(byPixels: delta)
                systemScrollWaitForFrame()
            }

            private func systemScrollWaitForFrame() {
                guard let surface else { return }
                guard CACurrentMediaTime() >= systemScroll.frameWaitSuspendedUntil else { return }
                let deadline = TerminalMainTurnClock.turnStart + Self.frameWaitBudget
                while !surface.smoothScrollPresented() {
                    if CACurrentMediaTime() >= deadline {
                        systemScroll.frameWaitMisses += 1
                        if systemScroll.frameWaitMisses >= Self.frameWaitMissLimit {
                            systemScroll.frameWaitMisses = 0
                            systemScroll.frameWaitSuspendedUntil = CACurrentMediaTime() + Self.frameWaitBackoff
                        }
                        return
                    }
                    usleep(50)
                }
                systemScroll.frameWaitMisses = 0
            }

            func systemScrollWillBeginDragging(_ scrollView: UIScrollView) {
                guard scrollView === systemScroll.driver else { return }
                TerminalDebugLog.log(.input, "system scroll drag began")
                if momentumScroll.displayLink != nil {
                    stopMomentumScrolling(settle: .none)
                }
                core.scrollSettler.cancel()
                systemScrollCancelAlign()
                systemScroll.isUIKitMoving = false
                systemScroll.caughtDirection = 0
                let delay = touchSelection.scrollGesture?.recognitionDelay ?? 0
                systemScroll.drag.began(late: delay > TerminalTouchPanTravel.recognitionTime)
                momentumScroll.panIsActive = true
                momentumScroll.settleToken += 1
                softwareKeyboard.tapCandidateArmed = false
                if !usesInlineTextSelection {
                    dismissTouchSelection(restoringViewport: false)
                }
            }

            func systemScrollWillEndDragging(
                _ scrollView: UIScrollView,
                velocity: CGPoint,
                targetContentOffset: UnsafeMutablePointer<CGPoint>,
            ) {
                guard scrollView === systemScroll.driver else { return }
                systemScrollTakeLostDrag(scrollView, targetContentOffset: targetContentOffset)
                systemScroll.releaseVelocity = 0
                guard !scrollRestsAnywhere, let (mapping, _) = systemScrollMapping() else { return }
                let current = scrollView.contentOffset.y
                if velocity.y == 0, !systemScrollIsOutOfRange {
                    // Slow lift UIKit treated as a stop: keep current offset and let `systemScrollAlign` carry velocity.
                    targetContentOffset.pointee.y = current
                    systemScroll.releaseVelocity = -scrollView.panGestureRecognizer.velocity(in: self).y
                    return
                }
                targetContentOffset.pointee.y = mapping.landingOffset(
                    proposed: targetContentOffset.pointee.y,
                    current: current,
                )
            }

            private func systemScrollTakeLostDrag(
                _ scrollView: UIScrollView,
                targetContentOffset: UnsafeMutablePointer<CGPoint>,
            ) {
                let pan = scrollView.panGestureRecognizer
                guard pan.state == .ended, !systemScrollIsOutOfRange, let lost = systemScroll.drag.takeLostTravel(
                    pan.translation(in: self).y,
                    fingerTravel: touchSelection.scrollGesture?.fingerTravel(to: pan.location(in: self), in: self),
                    from: scrollView.contentOffset.y,
                    landing: targetContentOffset.pointee.y,
                    maxOffset: max(0, scrollView.contentSize.height - scrollView.bounds.height),
                ) else { return }
                TerminalDebugLog.log(.input, "system scroll drag had not moved: to=\(String(format: "%.2f", lost.offset))")
                scrollView.contentOffset.y = lost.offset
                targetContentOffset.pointee.y = lost.target
            }

            func systemScrollDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
                guard scrollView === systemScroll.driver else { return }
                momentumScroll.panIsActive = false
                let releaseVelocity = systemScroll.releaseVelocity
                systemScroll.releaseVelocity = 0
                if decelerate {
                    systemScroll.isUIKitMoving = true
                    systemScroll.lastDidScroll = CACurrentMediaTime()
                    watchUIKitMotion()
                } else {
                    if !scrollRestsAnywhere {
                        systemScrollAlign(animated: true, velocity: releaseVelocity, lifted: true)
                    }
                    systemScrollResyncSoon()
                }
            }

            private func watchUIKitMotion() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self, systemScroll.isUIKitMoving, let driver = systemScroll.driver else { return }
                    if driver.isDecelerating || CACurrentMediaTime() - systemScroll.lastDidScroll < 0.25 {
                        watchUIKitMotion()
                        return
                    }
                    systemScroll.isUIKitMoving = false
                    systemScrollSettled()
                }
            }

            func systemScrollDidEndMoving(_ scrollView: UIScrollView) {
                guard scrollView === systemScroll.driver else { return }
                systemScroll.isUIKitMoving = false
                systemScrollSettled()
            }

            func systemScrollTouchEnded() {
                guard systemScroll.driver != nil, !momentumScroll.panIsActive else { return }
                settleScrollSoon()
            }
        }
    #endif
#endif
