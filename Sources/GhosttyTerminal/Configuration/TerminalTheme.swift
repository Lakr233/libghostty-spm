//
//  TerminalTheme.swift
//  libghostty-spm
//
//  Created by Lakr233 on 2026/3/17.
//

public struct TerminalTheme: Sendable, Hashable {
    public var light: TerminalConfiguration
    public var dark: TerminalConfiguration

    public init(
        light: TerminalConfiguration = .init(),
        dark: TerminalConfiguration = .init(),
    ) {
        self.light = light
        self.dark = dark
    }

    func configuration(for colorScheme: TerminalColorScheme) -> TerminalConfiguration {
        colorScheme == .light ? light : dark
    }
}

public extension TerminalTheme {
    /// Afterglow (dark) + Alabaster (light) default theme.
    static let `default` = TerminalTheme(light: .alabaster, dark: .afterglow)
}

public extension TerminalConfiguration {
    /// Alabaster — light terminal theme (Background: #F7F7F7, Foreground: #000000).
    static let alabaster = paletteTheme(
        background: "F7F7F7",
        foreground: "000000",
        cursor: "007ACC",
        selection: "C9D0D9",
        palette: [
            "#000000", "#AA3731", "#448C27", "#CB8800", "#325CC0", "#7A3E9D", "#0083B2", "#F7F7F7",
            "#777777", "#F03E31", "#60CB00", "#FFBC5D", "#007ACC", "#E64CE6", "#00AACB", "#F7F7F7",
        ],
    )

    /// Afterglow — dark terminal theme (Background: #212121, Foreground: #D0D0D0).
    static let afterglow = paletteTheme(
        background: "212121",
        foreground: "D0D0D0",
        cursor: "D0D0D0",
        selection: "303030",
        palette: [
            "#151515", "#AC4142", "#7E8E50", "#E4B567", "#6C99BB", "#9F4E86", "#7DD5CF", "#D0D0D0",
            "#505050", "#AC4142", "#7E8E50", "#E4B567", "#6C99BB", "#9F4E86", "#7DD5CF", "#F5F5F5",
        ],
    )

    private static func paletteTheme(
        background: String,
        foreground: String,
        cursor: String,
        selection: String,
        palette: [String],
    ) -> TerminalConfiguration {
        TerminalConfiguration { builder in
            builder.withBackground(background)
            builder.withForeground(foreground)
            builder.withCursorColor(cursor)
            builder.withSelectionBackground(selection)
            for (index, color) in palette.enumerated() {
                builder.withPalette(index, color: color)
            }
        }
    }
}
