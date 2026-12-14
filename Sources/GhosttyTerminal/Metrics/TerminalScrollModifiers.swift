//
//  TerminalScrollModifiers.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import CoreGraphics
import GhosttyKit

#if !canImport(UIKit) && canImport(AppKit)
    import AppKit
#endif

public struct TerminalScrollModifiers: Sendable {
    public let rawValue: ghostty_input_scroll_mods_t

    public init(rawValue: ghostty_input_scroll_mods_t = 0) {
        self.rawValue = rawValue
    }

    public init(precision: Bool, momentum: Momentum = .none) {
        rawValue = (precision ? 1 : 0) | (momentum.rawValue << 1)
    }

    public var precision: Bool { (rawValue & 1) != 0 }

    public var momentum: Momentum {
        Momentum(rawValue: (rawValue >> 1) & 0x3) ?? .none
    }

    public enum Momentum: Int32, Sendable {
        case none = 0
        case began = 1
        case stationary = 2
        case changed = 3
    }

    #if !canImport(UIKit) && canImport(AppKit)
        static func momentumFrom(phase: NSEvent.Phase) -> Momentum {
            if phase.contains(.began) { return .began }
            if phase.contains(.stationary) { return .stationary }
            if phase.contains(.changed) { return .changed }
            return .none
        }
    #endif
}

/// Ghostty divides precision scroll deltas directly by pixel cell height without
/// applying content scale, so view-point deltas must be scaled to pixels.
enum TerminalScrollDistance {
    static func scrollPixels(for delta: CGPoint, displayScale: CGFloat) -> CGPoint {
        CGPoint(x: delta.x * displayScale, y: delta.y * displayScale)
    }
}
