//
//  TerminalSmoothScrollSettler.swift
//  libghostty-spm
//

import CoreGraphics
import Foundation
import QuartzCore

/// Brings a smooth-scrolled viewport (Patches/ghostty/0022) back to a whole row once scrolling stops,
/// carrying forward recent velocity or easing from rest. Views call `hold()` during active gestures.
@MainActor
final class TerminalSmoothScrollSettler {
    static let idleDelay: TimeInterval = 0.12
    /// Fallback delay if a gesture's `release` is lost.
    static let heldIdleDelay: TimeInterval = 1.0
    static let snapDuration: TimeInterval = 0.18
    static let snapLongestDuration: TimeInterval = 0.4
    static let velocityWindow: TimeInterval = 0.05
    static let velocityStaleAfter: TimeInterval = 0.1
    static let snapInterval: TimeInterval = 1.0 / 120
    /// Finishes the remaining fraction in one step so Float rounding near a whole row isn't dropped by the engine.
    static let snapFinishPixels: Double = 0.01

    private struct ActiveSnap {
        let timer: Timer
        let row: Int
        let total: Double
        let start: CFTimeInterval
        let curve: TerminalScrollAlignmentCurve
    }

    private let surface: () -> TerminalSurface?

    var settlesAutomatically = true {
        didSet { if !settlesAutomatically { cancel() } }
    }

    private(set) var isHeld = false
    /// Most recent precision scroll delta (positive toward scrollback).
    var lastTravel: Double { recentScrolls.last?.pixels ?? 0 }
    private var recentScrolls: [(time: CFTimeInterval, pixels: Double)] = []
    private var settleToken = 0
    private var settleFollowsTravel = false
    /// Direction a lift without movement should resume (`touchDown`).
    private(set) var touchFollowsTravel = false
    private var activeSnap: ActiveSnap?

    init(surface: @escaping () -> TerminalSurface?) {
        self.surface = surface
    }

    var isSnapping: Bool { activeSnap != nil }

    func didScroll(up pixels: Double) {
        let now = CACurrentMediaTime()
        recentScrolls.removeAll { now - $0.time >= Self.velocityWindow }
        recentScrolls.append((now, pixels))
        cancelSnap()
        schedule(after: isHeld ? Self.heldIdleDelay : Self.idleDelay, followingTravel: !isHeld)
    }

    /// Pixels/sec toward scrollback over `velocityWindow`, fading to 0 by `velocityStaleAfter`.
    func velocity(at now: CFTimeInterval = CACurrentMediaTime()) -> Double {
        guard let last = recentScrolls.last else { return 0 }
        let age = now - last.time
        guard age < Self.velocityStaleAfter else { return 0 }
        let pixels = recentScrolls.reduce(0) { $1.time > last.time - Self.velocityWindow ? $0 + $1.pixels : $0 }
        let fade = min(1, (Self.velocityStaleAfter - age) / (Self.velocityStaleAfter - Self.velocityWindow))
        return pixels / Self.velocityWindow * fade
    }

    /// Call before `hold()` when fingers land so an unmoved lift resumes in the same direction.
    func touchDown(moving: Bool) {
        touchFollowsTravel = moving || settleFollowsTravel
    }

    func hold() {
        isHeld = true
        cancel()
    }

    func release(after delay: TimeInterval = 0, followingTravel: Bool) {
        isHeld = false
        schedule(after: delay, followingTravel: followingTravel)
    }

    func cancel() {
        settleToken += 1
        cancelSnap()
    }

    /// Immediately aligns to the nearest row before row-based hit testing or dismissal.
    func settleNow() {
        cancel()
        isHeld = false
        guard let surface = surface(), let position = surface.smoothScrollPosition(),
              position.isAvailable, position.fraction != 0 else { return }
        surface.smoothScroll(byPixels: position.pixelsToNearestRow)
    }

    private func schedule(after delay: TimeInterval, followingTravel: Bool) {
        settleToken += 1
        settleFollowsTravel = followingTravel
        guard settlesAutomatically else { return }
        let token = settleToken
        guard delay > 0 else {
            startSnap(followingTravel: followingTravel)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, token == self.settleToken else { return }
                self.isHeld = false
                self.startSnap(followingTravel: followingTravel)
            }
        }
    }

    private func startSnap(followingTravel: Bool) {
        cancelSnap()
        guard let position = surface()?.smoothScrollPosition(), position.isAvailable else { return }
        let total = position.pixelsToRow(following: followingTravel ? lastTravel : 0)
        guard total != 0 else { return }
        let startVelocity = followingTravel ? velocity() : 0
        let curve = TerminalScrollAlignmentCurve(
            distance: CGFloat(total),
            velocity: CGFloat(startVelocity),
            longest: startVelocity * total > 0 ? Self.snapLongestDuration : Self.snapDuration,
            preferredSlope: 2,
        )
        TerminalDebugLog.log(.input, "smooth scroll snap \(String(format: "%.2f", total)) px at \(String(format: "%.0f", startVelocity)) px/s")
        let timer = Timer(timeInterval: Self.snapInterval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated { self.snapTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        activeSnap = ActiveSnap(
            timer: timer,
            row: position.row + (total > 0 ? 0 : 1),
            total: total,
            start: CACurrentMediaTime(),
            curve: curve,
        )
    }

    private func snapTick() {
        guard let snap = activeSnap, let surface = surface(),
              let position = surface.smoothScrollPosition(), position.isAvailable
        else {
            cancelSnap()
            return
        }
        let remaining = position.pixels(to: snap.row * position.cellHeight)
        // Stop if aligned or if external activity (output, keybind, resize) moved the viewport off-target.
        guard remaining != 0, abs(remaining) <= abs(snap.total) + 0.5, remaining * snap.total >= 0 else {
            cancelSnap()
            return
        }
        let progress = min(1, (CACurrentMediaTime() - snap.start) / snap.curve.duration)
        let wanted = snap.total * (1 - Double(snap.curve.value(at: CGFloat(progress))))
        let finishing = progress >= 1 || abs(wanted) < Self.snapFinishPixels
        let step = finishing ? remaining : remaining - wanted
        // Wait for the curve if ahead rather than stepping backward across a row boundary.
        if step * remaining > 0 {
            surface.smoothScroll(byPixels: step)
        }
        if finishing {
            cancelSnap()
        }
    }

    private func cancelSnap() {
        activeSnap?.timer.invalidate()
        activeSnap = nil
    }
}
