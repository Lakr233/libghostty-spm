//
//  TerminalColorScheme.swift
//  libghostty-spm
//

import GhosttyKit

public enum TerminalColorScheme: Sendable {
    case light
    case dark

    var ghosttyValue: ghostty_color_scheme_e {
        self == .light ? GHOSTTY_COLOR_SCHEME_LIGHT : GHOSTTY_COLOR_SCHEME_DARK
    }
}

#if canImport(SwiftUI)
    import SwiftUI

    extension TerminalColorScheme {
        init(_ colorScheme: ColorScheme) {
            self = colorScheme == .dark ? .dark : .light
        }
    }
#endif
