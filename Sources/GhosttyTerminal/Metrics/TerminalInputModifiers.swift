//
//  TerminalInputModifiers.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/16.
//

import GhosttyKit

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

public struct TerminalInputModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let shift = TerminalInputModifiers(rawValue: 1 << 0)
    public static let ctrl = TerminalInputModifiers(rawValue: 1 << 1)
    public static let alt = TerminalInputModifiers(rawValue: 1 << 2)
    public static let super_ = TerminalInputModifiers(rawValue: 1 << 3)
    public static let caps = TerminalInputModifiers(rawValue: 1 << 4)
    public static let num = TerminalInputModifiers(rawValue: 1 << 5)
    public static let shiftRight = TerminalInputModifiers(rawValue: 1 << 6)
    public static let ctrlRight = TerminalInputModifiers(rawValue: 1 << 7)
    public static let altRight = TerminalInputModifiers(rawValue: 1 << 8)
    public static let superRight = TerminalInputModifiers(rawValue: 1 << 9)

    public var ghosttyMods: ghostty_input_mods_e {
        ghostty_input_mods_e(rawValue)
    }

    private static func mapping<F: OptionSet>(_ flags: F, _ pairs: [(F.Element, Self)]) -> Self {
        pairs.reduce(into: []) { if flags.contains($1.0) { $0.insert($1.1) } }
    }

    #if canImport(UIKit)
        public init(from flags: UIKeyModifierFlags) {
            self = Self.mapping(flags, [
                (.shift, .shift), (.control, .ctrl), (.alternate, .alt),
                (.command, .super_), (.alphaShift, .caps), (.numericPad, .num),
            ])
        }

    #elseif canImport(AppKit)
        public init(from flags: NSEvent.ModifierFlags) {
            self = Self.mapping(flags, [
                (.shift, .shift), (.control, .ctrl), (.option, .alt),
                (.command, .super_), (.capsLock, .caps), (.numericPad, .num),
                // Right-side device masks matter for `macos-option-as-alt = left`
                // so right Option keeps composing instead of reading as left Option.
                (.init(rawValue: UInt(NX_DEVICERSHIFTKEYMASK)), .shiftRight),
                (.init(rawValue: UInt(NX_DEVICERCTLKEYMASK)), .ctrlRight),
                (.init(rawValue: UInt(NX_DEVICERALTKEYMASK)), .altRight),
                (.init(rawValue: UInt(NX_DEVICERCMDKEYMASK)), .superRight),
            ])
        }
    #endif
}
