import Foundation
import GhosttyTerminal

public enum CommandResult: Sendable {
    case output(String)
    case clear
    case exit
}

public struct CommandContext: Sendable {
    public let command: String
    public let arguments: String
    public let username: String
    public let terminalSize: InMemoryTerminalViewport
}

public struct ShellCommand: Sendable {
    public let name: String
    public let summary: String
    let handler: @Sendable (CommandContext) -> CommandResult

    public init(
        _ name: String,
        summary: String = "",
        handler: @escaping @Sendable (CommandContext) -> CommandResult,
    ) {
        self.name = name
        self.summary = summary
        self.handler = handler
    }
}

@resultBuilder
public enum ShellCommandBuilder {
    public static func buildBlock(_ components: [ShellCommand]...) -> [ShellCommand] {
        components.flatMap(\.self)
    }

    public static func buildExpression(_ expression: ShellCommand) -> [ShellCommand] {
        [expression]
    }

    public static func buildOptional(_ component: [ShellCommand]?) -> [ShellCommand] {
        component ?? []
    }

    public static func buildEither(first component: [ShellCommand]) -> [ShellCommand] {
        component
    }

    public static func buildEither(second component: [ShellCommand]) -> [ShellCommand] {
        component
    }

    public static func buildArray(_ components: [[ShellCommand]]) -> [ShellCommand] {
        components.flatMap(\.self)
    }
}

public struct ShellDefinition: Sendable {
    public let prompt: String
    public let welcomeMessage: String
    public let fallbackMessage: @Sendable (String) -> String
    /// The prompt's last line: what a redraw reprints after returning to the
    /// start of the input's row, and the only part that shares a row with it.
    let promptLastLine: String
    let promptDisplayWidth: Int
    private let commands: [String: ShellCommand]
    private let commandOrder: [String]

    public init(
        prompt: String = "$ ",
        welcomeMessage: String? = nil,
        fallback: (@Sendable (String) -> String)? = nil,
        @ShellCommandBuilder _ build: () -> [ShellCommand],
    ) {
        self.prompt = prompt
        self.welcomeMessage = welcomeMessage ?? Self.defaultWelcomeMessage
        fallbackMessage = fallback ?? { "\($0): command not found" }

        let scalars = prompt.unicodeScalars
        let lastLineStart = scalars.lastIndex { $0 == "\n" || $0 == "\r" }
            .map(scalars.index(after:)) ?? scalars.startIndex
        promptLastLine = String(scalars[lastLineStart...])
        promptDisplayWidth = promptLastLine.terminalDisplayWidth

        var ordered: [String] = []
        var map: [String: ShellCommand] = [:]
        for cmd in build() {
            let key = cmd.name.lowercased()
            if map[key] == nil {
                ordered.append(key)
            }
            map[key] = cmd
        }
        commandOrder = ordered
        commands = map
    }

    func processCommand(
        _ input: String,
        username: String,
        terminalSize: InMemoryTerminalViewport,
    ) -> CommandResult {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .output("") }

        let parts = trimmed.split(separator: " ", maxSplits: 1)
        let cmd = String(parts[0]).lowercased()
        let args = parts.count > 1 ? String(parts[1]) : ""

        guard let command = commands[cmd] else {
            return .output(cmd == "help" ? generateHelp() : fallbackMessage(trimmed) + "\r\n")
        }

        return command.handler(CommandContext(
            command: cmd,
            arguments: args,
            username: username,
            terminalSize: terminalSize,
        ))
    }

    private func generateHelp() -> String {
        let entries = [("help", "Show this help message")] + commandOrder.map { name in
            let cmd = commands[name]!
            return (name, cmd.summary.isEmpty ? cmd.name : cmd.summary)
        }
        let padWidth = (entries.map(\.0.count).max() ?? 4) + 2
        let body = entries.map { name, summary in
            "  \(name.padding(toLength: padWidth, withPad: " ", startingAt: 0))- \(summary)\r"
        }
        return (["Available commands:\r"] + body + [""]).joined(separator: "\n")
    }

    private static let defaultWelcomeMessage = """
    \r\n  ShellCraftKit Sandbox Demo\r
    \r\n  This terminal runs inside App Sandbox.\r
      No real processes are started.\r
      Type 'help' for available commands.\r\n\r\n
    """
}

extension String {
    var terminalDisplayWidth: Int {
        terminalVisibleText.reduce(0) { $0 + $1.terminalCellWidth }
    }

    /// The text a terminal draws, with escape sequences removed: CSI
    /// (`ESC [` … final), OSC and other string controls (`ESC ]`, `P`, `X`,
    /// `^`, `_` … BEL or `ESC \\`), and short escapes (`ESC`, intermediates, final).
    private var terminalVisibleText: String {
        var visible = String.UnicodeScalarView()
        var scalars = unicodeScalars.makeIterator()

        while let scalar = scalars.next() {
            guard scalar == "\u{1B}" else {
                visible.append(scalar)
                continue
            }
            guard let next = scalars.next() else { break }

            switch next {
            case "[":
                while let param = scalars.next() {
                    if (0x40 ... 0x7E).contains(param.value) { break }
                }

            case "]", "P", "X", "^", "_":
                var previous: Unicode.Scalar?
                while let payload = scalars.next() {
                    if payload == "\u{07}" || (previous == "\u{1B}" && payload == "\\") { break }
                    previous = payload
                }

            default:
                var final = next
                while (0x20 ... 0x2F).contains(final.value), let following = scalars.next() {
                    final = following
                }
            }
        }

        return String(visible)
    }
}

extension StringProtocol {
    /// Cells occupied once this text is appended to a block already `width`
    /// cells long in a `terminalColumns`-wide terminal. A width-2 glyph at the
    /// last column leaves a spacer cell and starts the next row.
    func terminalWrappedDisplayWidth(after width: Int, terminalColumns: Int) -> Int {
        let columns = Swift.max(terminalColumns, 1)
        return reduce(width) { width, character in
            let cellWidth = character.terminalCellWidth
            return alignedCellWidth(for: cellWidth, after: width, columns: columns) + cellWidth
        }
    }

    /// Offset of the first character that `terminalWrappedDisplayWidth`
    /// places on row `line` or later, or `count` when every character sits
    /// above it.
    func terminalCharacterOffset(startingLine line: Int, after width: Int, terminalColumns: Int) -> Int {
        let columns = Swift.max(terminalColumns, 1)
        var width = width
        for (offset, character) in enumerated() {
            let cellWidth = character.terminalCellWidth
            width = alignedCellWidth(for: cellWidth, after: width, columns: columns)
            if width / columns >= line {
                return offset
            }
            width += cellWidth
        }
        return count
    }
}

private func alignedCellWidth(for cellWidth: Int, after width: Int, columns: Int) -> Int {
    cellWidth == 2 && width % columns == columns - 1 ? width + 1 : width
}

extension Character {
    /// Matches Ghostty's default Unicode grapheme width (mode 2027): width of
    /// the base scalar, widened by VS16 or narrowed by VS15 on emoji bases.
    var terminalCellWidth: Int {
        guard let first = unicodeScalars.first else { return 0 }
        let width = first.terminalCellWidth
        guard first.properties.isEmoji else { return width }
        if width == 1, unicodeScalars.contains("\u{FE0F}") { return 2 }
        if width == 2, unicodeScalars.contains("\u{FE0E}") { return 1 }
        return width
    }
}

private extension UnicodeScalar {
    /// Locale-independent UAX #11 East Asian Wide/Fullwidth + emoji presentation
    /// table; POSIX/Apple wcwidth() is locale-dependent and diverged from Ghostty.
    var terminalCellWidth: Int {
        switch properties.generalCategory {
        case .control, .format, .nonspacingMark, .enclosingMark:
            return 0
        default:
            break
        }
        if properties.isEmojiPresentation {
            return 2
        }

        switch value {
        case 0x1100 ... 0x115F,
             0x2329 ... 0x232A,
             0x2E80 ... 0x2FFB,
             0x3000 ... 0x303E,
             0x3041 ... 0x4DBF,
             0x4E00 ... 0xA4C6,
             0xA960 ... 0xA97C,
             0xAC00 ... 0xD7A3,
             0xF900 ... 0xFAFF,
             0xFE10 ... 0xFE19,
             0xFE30 ... 0xFE6B,
             0xFF01 ... 0xFF60,
             0xFFE0 ... 0xFFE6,
             0x1F1E6 ... 0x1F1FF,
             0x1F200 ... 0x1F265,
             0x1F300 ... 0x1F64F,
             0x1F680 ... 0x1F6FF,
             0x1F900 ... 0x1F9FF,
             0x1FA70 ... 0x1FAFF,
             0x20000 ... 0x2FFFD,
             0x30000 ... 0x3FFFD:
            return 2

        default:
            return 1
        }
    }
}
