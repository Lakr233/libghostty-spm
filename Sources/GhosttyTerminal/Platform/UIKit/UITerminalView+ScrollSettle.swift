//
//  UITerminalView+ScrollSettle.swift
//  libghostty-spm
//

#if canImport(UIKit)
    import CoreGraphics
    import Foundation
    import GhosttyKit
    import UIKit

    extension UITerminalView {
        enum ScrollSettle {
            case none
            case later
            case now
            case pointer
        }

        static let scrollTouchDownSettleDelay: TimeInterval = 0.12

        var scrollRestsAnywhere: Bool {
            core.configuration.scrollBehavior == .restsAnywhere
        }

        func snapScrollToRow() {
            guard !momentumScroll.scrollsLocally else { return }
            #if !targetEnvironment(macCatalyst)
                if scrollRestsAnywhere, !systemScrollIsOutOfRange { return }
                if systemScrollIsActive {
                    systemScrollAlign(animated: true)
                    return
                }
            #endif
            core.scrollSettler.release(followingTravel: false)
        }

        func settleScrollNow() {
            momentumScroll.settleToken += 1
            core.scrollSettler.settleNow()
            #if !targetEnvironment(macCatalyst)
                systemScrollStop()
                if systemScrollIsActive {
                    systemScrollAlign(animated: false)
                }
            #endif
        }

        func settleScrollNow(keeping point: CGPoint) -> CGPoint {
            var shift: CGFloat = 0
            if scrollRestsAnywhere, let position = surface?.smoothScrollPosition(), position.isAvailable {
                shift = CGFloat(position.pixelsToNearestRow) / resolvedDisplayScale()
            }
            settleScrollNow()
            return CGPoint(x: point.x, y: point.y + shift)
        }

        func settleScrollForPointer() {
            guard scrollRestsAnywhere else {
                settleScrollNow()
                return
            }
            momentumScroll.settleToken += 1
            #if !targetEnvironment(macCatalyst)
                systemScrollStop()
            #endif
        }

        func settleScrollSoon() {
            momentumScroll.settleToken += 1
            let token = momentumScroll.settleToken
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.scrollTouchDownSettleDelay) { [weak self] in
                guard let self, token == momentumScroll.settleToken, !momentumScroll.panIsActive,
                      momentumScroll.displayLink == nil else { return }
                #if !targetEnvironment(macCatalyst)
                    if systemScrollBusy(countingRecentScroll: false, countingOutOfRange: false) { return }
                #endif
                snapScrollToRow()
            }
        }
    }
#endif
