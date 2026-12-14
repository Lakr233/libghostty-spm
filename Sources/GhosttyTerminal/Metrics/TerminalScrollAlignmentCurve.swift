//
//  TerminalScrollAlignmentCurve.swift
//  libghostty-spm
//

import CoreGraphics
import Foundation

/// Cubic Hermite curve aligning a scroll to a whole row without a velocity jump:
/// `startSlope` 0 is smoothstep (from rest), 3 is cubic ease-out (fastest start
/// without overshoot); faster scrolls shorten `duration` instead of overshooting.
struct TerminalScrollAlignmentCurve: Equatable {
    var duration: TimeInterval
    var startSlope: CGFloat

    static let shortestDuration: TimeInterval = 0.1

    /// `distance` and `velocity` share units (per second); velocity away from the
    /// row counts as rest. `preferredSlope` 3 is ease-out; 2 decelerates linearly.
    init(distance: CGFloat, velocity: CGFloat, longest: TimeInterval, preferredSlope: CGFloat = 3) {
        let speed = distance == 0 ? 0 : max(0, velocity * (distance < 0 ? -1 : 1))
        guard speed > 0 else {
            duration = longest
            startSlope = 0
            return
        }
        let span = abs(distance)
        duration = min(longest, max(Self.shortestDuration, Double(preferredSlope * span / speed)))
        startSlope = min(3, speed * CGFloat(duration) / span)
    }

    func value(at progress: CGFloat) -> CGFloat {
        let u = min(max(0, progress), 1)
        let u2 = u * u
        let u3 = u2 * u
        return (u3 - 2 * u2 + u) * startSlope + (3 * u2 - 2 * u3)
    }
}
