import CoreGraphics
import Foundation

/// Resamples asynchronous AppKit touch-display pan reports to display refreshes (`refresh - latency`)
/// so uneven report cadence (e.g. 60/100 Hz on 120 Hz) does not stutter or double-step frames.
struct TerminalTouchResampler {
    static let latency: TimeInterval = 0.005
    static let longestPrediction: TimeInterval = 0.017
    static let longestGap: TimeInterval = 0.05
    /// Reports closer than this arrived in the same delivery batch; keep only the latest position.
    static let shortestGap: TimeInterval = 0.001
    static let velocityWindow: TimeInterval = 0.025

    private var samples: [(time: TimeInterval, position: CGPoint)] = []
    private var handedOut: CGPoint = .zero
    private var lastAdded: CGPoint = .zero
    private var direction: CGPoint = .zero

    mutating func begin() {
        samples.removeAll(keepingCapacity: true)
        handedOut = .zero
        lastAdded = .zero
        direction = .zero
    }

    mutating func add(_ position: CGPoint, at time: TimeInterval) {
        if position.x != lastAdded.x { direction.x = position.x > lastAdded.x ? 1 : -1 }
        if position.y != lastAdded.y { direction.y = position.y > lastAdded.y ? 1 : -1 }
        lastAdded = position
        if let last = samples.last, time - last.time < Self.shortestGap {
            samples[samples.count - 1].position = position
            return
        }
        samples.append((time, position))
        if samples.count > 8 { samples.removeFirst() }
    }

    /// Lift velocity over `velocityWindow`. Used instead of `NSPanGestureRecognizer.velocity(in:)`,
    /// whose exponential average lags deceleration and over-reports speed after a finger stops.
    func velocity(at time: TimeInterval) -> CGPoint? {
        guard let last = samples.last, let first = samples.first,
              last.time - first.time >= Self.velocityWindow / 2 else { return nil }
        let start = interpolatedPosition(at: time - Self.velocityWindow)
        let span = CGFloat(min(Self.velocityWindow, time - first.time))
        guard span > 0 else { return nil }
        return CGPoint(x: (last.position.x - start.x) / span, y: (last.position.y - start.y) / span)
    }

    mutating func advance(to refresh: TimeInterval, grid: CGFloat = 0) -> CGPoint {
        guard var position = position(at: refresh) else { return .zero }
        if grid > 0 {
            position.x = (position.x / grid).rounded() * grid
            position.y = (position.y / grid).rounded() * grid
        }
        let step = clampToDirection(CGPoint(x: position.x - handedOut.x, y: position.y - handedOut.y))
        handedOut.x += step.x
        handedOut.y += step.y
        return step
    }

    mutating func finish(followingDirection: Bool = false) -> CGPoint {
        guard let last = samples.last else { return .zero }
        let raw = CGPoint(x: last.position.x - handedOut.x, y: last.position.y - handedOut.y)
        let step = followingDirection ? clampToDirection(raw) : raw
        handedOut = last.position
        return step
    }

    private func position(at refresh: TimeInterval) -> CGPoint? {
        guard let last = samples.last else { return nil }
        let time = refresh - Self.latency
        if time <= last.time { return interpolatedPosition(at: time) }
        guard samples.count >= 2 else { return last.position }
        let previous = samples[samples.count - 2]
        let gap = last.time - previous.time
        guard gap >= Self.shortestGap, gap <= Self.longestGap else { return last.position }
        let ahead = CGFloat(min(time - last.time, gap, Self.longestPrediction) / gap)
        return CGPoint(
            x: last.position.x + (last.position.x - previous.position.x) * ahead,
            y: last.position.y + (last.position.y - previous.position.y) * ahead,
        )
    }

    private func interpolatedPosition(at time: TimeInterval) -> CGPoint {
        if time <= samples[0].time { return samples[0].position }
        if time >= samples[samples.count - 1].time { return samples[samples.count - 1].position }
        for index in 1 ..< samples.count where samples[index].time >= time {
            let before = samples[index - 1], after = samples[index]
            let part = CGFloat((time - before.time) / (after.time - before.time))
            return CGPoint(
                x: before.position.x + (after.position.x - before.position.x) * part,
                y: before.position.y + (after.position.y - before.position.y) * part,
            )
        }
        return samples[samples.count - 1].position
    }

    private func clampToDirection(_ step: CGPoint) -> CGPoint {
        CGPoint(
            x: step.x * direction.x < 0 ? 0 : step.x,
            y: step.y * direction.y < 0 ? 0 : step.y,
        )
    }
}

/// Post-lift scroll deceleration driven by display ticks, normalized for frame rate.
struct TerminalScrollMomentum {
    static let minimumSpeed: CGFloat = 50
    static let decayPerFrame: Double = 0.92
    /// Caps a runloop stall so it cannot produce one huge scroll jump.
    static let longestStep: TimeInterval = 0.1

    private(set) var velocity: CGPoint

    init?(velocity: CGPoint) {
        guard Self.isMoving(velocity) else { return nil }
        self.velocity = velocity
    }

    mutating func advance(by interval: TimeInterval) -> CGPoint? {
        let step = min(max(0, interval), Self.longestStep)
        let decay = CGFloat(pow(Self.decayPerFrame, step * 60))
        velocity.x *= decay
        velocity.y *= decay
        guard Self.isMoving(velocity) else { return nil }
        return CGPoint(x: velocity.x * step, y: velocity.y * step)
    }

    private static func isMoving(_ velocity: CGPoint) -> Bool {
        abs(velocity.x) >= minimumSpeed || abs(velocity.y) >= minimumSpeed
    }
}
