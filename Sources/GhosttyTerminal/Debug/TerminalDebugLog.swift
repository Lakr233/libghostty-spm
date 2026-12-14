import Foundation
import GhosttyKit

public struct TerminalDebugCategory: OptionSet, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    public static let lifecycle = Self(rawValue: 1 << 0)
    public static let metrics = Self(rawValue: 1 << 1)
    public static let input = Self(rawValue: 1 << 2)
    public static let output = Self(rawValue: 1 << 3)
    public static let ime = Self(rawValue: 1 << 4)
    public static let actions = Self(rawValue: 1 << 5)
    public static let render = Self(rawValue: 1 << 6)

    public static let standard: Self = [.lifecycle, .metrics, .input, .output, .ime, .actions]
    public static let all: Self = [.standard, .render]
}

public enum TerminalDebugLog {
    public typealias Sink = @Sendable (String) -> Void

    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var isEnabled = false
        var categories: TerminalDebugCategory = .standard
        var sink: Sink = { Swift.print($0) }
    }

    private static let store = Store()

    public static var isEnabled: Bool {
        get { withStore(\.isEnabled) }
        set { withStore { $0.isEnabled = newValue } }
    }

    public static var categories: TerminalDebugCategory {
        get { withStore(\.categories) }
        set { withStore { $0.categories = newValue } }
    }

    public static var sink: Sink {
        get { withStore(\.sink) }
        set { withStore { $0.sink = newValue } }
    }

    public static func enable(_ categories: TerminalDebugCategory = .standard) {
        withStore {
            $0.isEnabled = true
            $0.categories = categories
        }
    }

    public static func disable() {
        withStore { $0.isEnabled = false }
    }

    static func log(_ category: TerminalDebugCategory, _ message: @autoclosure () -> String) {
        guard let sink: Sink = withStore({ $0.isEnabled && $0.categories.contains(category) ? $0.sink : nil }) else {
            return
        }
        sink("[GhosttyTerminal][\(String(format: "%.3f", Date().timeIntervalSince1970))][\(label(for: category))] \(message())")
    }

    static func describe(_ string: String?, limit: Int = 96) -> String {
        guard let string else { return "nil" }
        return "\"\(escaped(string, limit: limit))\""
    }

    static func describe(_ data: Data, limit: Int = 48) -> String {
        let preview = data.prefix(limit)
        let text = String(decoding: preview, as: UTF8.self)
        let hex = preview.map { String(format: "%02X", $0) }.joined(separator: " ")
        let suffix = data.count > limit ? "..." : ""
        return "bytes=\(data.count) utf8=\"\(escaped(text, limit: limit))\(suffix)\" hex=\(hex)\(suffix)"
    }

    static func describe(_ range: NSRange) -> String {
        "{location=\(range.location), length=\(range.length)}"
    }

    static func describe(_ action: ghostty_input_action_e) -> String {
        switch action {
        case GHOSTTY_ACTION_PRESS: "press"
        case GHOSTTY_ACTION_RELEASE: "release"
        case GHOSTTY_ACTION_REPEAT: "repeat"
        default: "unknown(\(action.rawValue))"
        }
    }

    static func describe(_ state: ghostty_input_mouse_state_e) -> String {
        switch state {
        case GHOSTTY_MOUSE_PRESS: "press"
        case GHOSTTY_MOUSE_RELEASE: "release"
        default: "unknown(\(state.rawValue))"
        }
    }

    static func describe(_ tag: ghostty_action_tag_e) -> String {
        switch tag {
        case GHOSTTY_ACTION_SET_TAB_TITLE: "set_tab_title"
        case GHOSTTY_ACTION_RELOAD_CONFIG: "reload_config"
        default: "tag(\(tag.rawValue))"
        }
    }

    private static func withStore<T>(_ body: (Store) -> T) -> T {
        store.lock.lock()
        defer { store.lock.unlock() }
        return body(store)
    }

    private static func label(for category: TerminalDebugCategory) -> String {
        switch category {
        case .lifecycle: "lifecycle"
        case .metrics: "metrics"
        case .input: "input"
        case .output: "output"
        case .ime: "ime"
        case .actions: "actions"
        case .render: "render"
        default: "debug"
        }
    }

    private static func escaped(_ string: String, limit: Int) -> String {
        var result = ""
        var emitted = 0
        for scalar in string.unicodeScalars {
            guard emitted < limit else {
                result.append("...")
                break
            }
            switch scalar.value {
            case 0x09: result.append("\\t")
            case 0x0A: result.append("\\n")
            case 0x0D: result.append("\\r")
            case 0x1B: result.append("\\e")
            case 0x00 ..< 0x20, 0x7F: result.append(String(format: "\\u{%02X}", Int(scalar.value)))
            default: result.append(Character(scalar))
            }
            emitted += 1
        }
        return result
    }
}

extension TerminalGridMetrics {
    var debugSummary: String {
        "cols=\(columns) rows=\(rows) pixels=\(widthPixels)x\(heightPixels) cell=\(cellWidthPixels)x\(cellHeightPixels)"
    }
}

extension TerminalViewportMetrics {
    var debugSummary: String {
        "\(surfaceSize.debugSummary) scale=\(String(format: "%.2f", scale))"
    }
}

extension TerminalSurfaceOptions {
    var debugSummary: String {
        let backendName = switch backend {
        case .exec: "exec"
        case .inMemory: "in-memory"
        }
        let contextName = switch context {
        case .window: "window"
        case .split: "split"
        }
        let fontSizeDescription = fontSize.map { String($0) } ?? "nil"
        return "backend=\(backendName) fontSize=\(fontSizeDescription) workingDirectory=\(workingDirectory ?? "nil") context=\(contextName)"
    }
}
