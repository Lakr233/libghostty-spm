import CoreGraphics
import Foundation

/// Mirrors Ghostty's `Surface.zig` font-size state because the C API has no point-size getter.
struct TerminalFontSize: Equatable {
    static let bounds: ClosedRange<Float> = 1 ... 255

    private(set) var points: Float
    private(set) var configured: Float
    private(set) var isAdjusted: Bool

    init(configured: Float, option: Float?) {
        self.configured = configured
        if let option, option > 0 {
            points = min(max(option, 1), 255)
            isAdjusted = true
        } else {
            points = configured
            isAdjusted = false
        }
    }

    mutating func apply(_ action: TerminalFontSizeAction) {
        switch action {
        case let .increase(step):
            points = min(points + min(max(step, 0), 255), 255)
            isAdjusted = true
        case let .decrease(step):
            points = max(points - min(max(step, 0), 255), 1)
            isAdjusted = true
        case let .set(value):
            points = min(max(value, 1), 255)
            isAdjusted = true
        case .reset:
            points = configured
            isAdjusted = false
        }
    }

    mutating func reloadConfiguration(configured: Float) {
        self.configured = configured
        guard !isAdjusted else { return }
        points = min(max(configured, 1), 255)
    }
}

enum TerminalFontSizeAction: Equatable {
    case increase(Float)
    case decrease(Float)
    case set(Float)
    case reset

    /// Parses Ghostty font-size binding actions, rejecting NaN and malformed arguments.
    init?(bindingAction: String) {
        let parts = bindingAction.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let name = parts[0]
        guard parts.count == 2 else {
            guard name == "reset_font_size" else { return nil }
            self = .reset
            return
        }
        guard let value = Float(parts[1]), !value.isNaN else { return nil }
        switch name {
        case "increase_font_size": self = .increase(value)
        case "decrease_font_size": self = .decrease(value)
        case "set_font_size": self = .set(value)
        default: return nil
        }
    }

    /// Maps Cmd+(=/+, -/_, 0) under Ghostty's default keybinds.
    init?(commandKeyCharacters candidates: [String?]) {
        if candidates.contains(where: { $0 == "+" || $0 == "=" }) {
            self = .increase(1)
        } else if candidates.contains(where: { $0 == "-" || $0 == "_" }) {
            self = .decrease(1)
        } else if candidates.contains("0") {
            self = .reset
        } else {
            return nil
        }
    }
}

/// Converts pinch scale deltas into font-size steps clamped to 4...64 (narrower than Ghostty's 1...255).
struct TerminalPinchFontZoom {
    static let minFontSize: Float = 4
    static let maxFontSize: Float = 64
    static let scaleStep: CGFloat = 0.1

    private(set) var lastScale: CGFloat = 1

    mutating func begin(scale: CGFloat) { lastScale = scale }
    mutating func end() { lastScale = 1 }

    mutating func takeSteps(at scale: CGFloat) -> Int {
        let steps = Int((scale - lastScale) / Self.scaleStep)
        lastScale += CGFloat(steps) * Self.scaleStep
        return steps
    }

    static func bindingAction(growing: Bool, from fontSize: Float) -> String? {
        if growing { return fontSize < maxFontSize ? "increase_font_size:1" : nil }
        return fontSize > minFontSize ? "decrease_font_size:1" : nil
    }
}
