import Foundation
import GhosttyKit
@testable import GhosttyTerminal
import Testing

/// The view state's link closures on a live surface: the link under the
/// pointer, and a Cmd-click's way from Ghostty to `onOpenURL`. What the
/// closure's answer means is in `TerminalOpenURLDelegateTests`.
@Suite("TerminalViewStateLink", .serialized)
@MainActor
struct TerminalViewStateLinkTests {
    @Test
    func `a link under the pointer reaches the host, and its end as nil`() {
        let state = TerminalViewState()
        var hovered: [String?] = []
        state.onHoverLink = { hovered.append($0) }
        let bridge = TerminalCallbackBridge(delegate: state)

        Self.hover("https://example.com/a", through: bridge)
        Self.hover("", through: bridge)

        #expect(hovered == ["https://example.com/a", nil])
    }

    @Test
    func `an OSC 8 hyperlink under a Cmd-held pointer reports its URI before the move returns, and nil after it leaves`() async {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }
        let state = TerminalViewState()
        var hovered: [String?] = []
        state.onHoverLink = { hovered.append($0) }
        harness.coordinator.delegate = state
        harness.receive("\u{1B}]8;;https://example.com/pull/1\u{1B}\\the pull request\u{1B}]8;;\u{1B}\\ end")
        _ = await harness.drain()
        let surface = harness.surface

        surface?.sendMousePos(x: 30, y: 8, modifiers: .super_)
        #expect(hovered == ["https://example.com/pull/1"])

        surface?.sendMousePos(x: 30, y: 200, modifiers: .super_)
        #expect(hovered == ["https://example.com/pull/1", nil])
    }

    @Test
    func `a Cmd-click on an OSC 8 hyperlink hands its URI to the host`() async {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }
        let state = TerminalViewState()
        var opened: [String] = []
        state.onOpenURL = { url, _ in
            opened.append(url)
            return true
        }
        harness.coordinator.delegate = state
        harness.receive("\u{1B}]8;;https://example.com/pull/1\u{1B}\\the pull request\u{1B}]8;;\u{1B}\\ end")
        _ = await harness.drain()
        let surface = harness.surface

        surface?.sendMousePos(x: 30, y: 8, modifiers: .super_)
        surface?.sendMouseButton(state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT, modifiers: .super_)
        surface?.sendMouseButton(state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT, modifiers: .super_)

        #expect(opened == ["https://example.com/pull/1"])
    }

    @Test
    func `a link probe captures detected and OSC 8 links without notifying hover or mouse shape`() async {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }
        let state = TerminalViewState()
        var hovered: [String?] = []
        var shapes: [ghostty_action_mouse_shape_e] = []
        var opened: [String] = []
        state.onHoverLink = { hovered.append($0) }
        state.onOpenURL = { url, _ in
            opened.append(url)
            return true
        }
        harness.coordinator.delegate = state
        harness.coordinator.bridge.onMouseShape = { shapes.append($0) }
        harness.receive(
            "https://example.com/web\r\n"
                + "\u{1B}]8;;https://example.com/osc8\u{1B}\\osc8-web\u{1B}]8;;\u{1B}\\\r\n"
                + "\u{1B}]8;;mailto:test@example.com\u{1B}\\mail-link\u{1B}]8;;\u{1B}\\\r\n"
                + "plain text only",
        )
        _ = await harness.drain()
        let surface = harness.surface

        func probe(row: Int, click: Bool = false) -> TerminalLinkProbe {
            Self.probe(row: row, click: click, in: harness)
        }

        // Settle initial off-view state before counting stray notifications.
        surface?.sendMousePos(x: -1, y: -1, mods: GHOSTTY_MODS_NONE)
        hovered.removeAll()
        shapes.removeAll()

        let webFirst = probe(row: 0)
        let webSecond = probe(row: 0, click: true)
        let osc8Web = probe(row: 1, click: true)
        let osc8Mail = probe(row: 2)
        let plain = probe(row: 3)

        #expect(webFirst.found)
        #expect(webFirst.url == "https://example.com/web")
        #expect(!webFirst.opened)
        #expect(webSecond.found)
        #expect(webSecond.url == "https://example.com/web")
        #expect(webSecond.opened)
        #expect(osc8Web.found)
        #expect(osc8Web.url == "https://example.com/osc8")
        #expect(osc8Web.opened)
        #expect(osc8Mail.found)
        #expect(osc8Mail.url == "mailto:test@example.com")
        #expect(!plain.found)
        #expect(plain.url == nil)
        #expect(opened == ["https://example.com/web", "https://example.com/osc8"])
        #expect(hovered.isEmpty)
        #expect(shapes.isEmpty)

        // When the host declines or leaves onOpenURL nil, opened stays false.
        state.onOpenURL = nil
        let unhandled = probe(row: 0, click: true)
        #expect(unhandled.found)
        #expect(unhandled.url == "https://example.com/web")
        #expect(!unhandled.opened)
    }

    @Test
    func `a pointer shape the program set is neither taken for a link nor disturbed by a probe`() async throws {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }
        let state = TerminalViewState()
        var hovered: [String?] = []
        var shapes: [ghostty_action_mouse_shape_e] = []
        var opened: [String] = []
        state.onHoverLink = { hovered.append($0) }
        state.onOpenURL = { url, _ in
            opened.append(url)
            return true
        }
        harness.coordinator.delegate = state
        harness.coordinator.bridge.onMouseShape = { shapes.append($0) }
        harness.receive("\u{1B}]22;pointer\u{1B}\\" + Self.linkRows)
        _ = await harness.drain()
        try await Self.wait { shapes.last == GHOSTTY_MOUSE_SHAPE_POINTER }
        shapes.removeAll()

        #expect(!Self.probe(row: 0, in: harness).found)
        for (row, url) in Self.links {
            let link = Self.probe(row: row, click: true, in: harness)
            #expect(link.found, "row \(row)")
            #expect(link.url == url)
            #expect(link.opened)
        }
        let plain = Self.probe(row: 0, click: true, in: harness)
        #expect(!plain.found)
        #expect(plain.url == nil)
        #expect(opened == Self.links.map(\.url))
        #expect(hovered.isEmpty)
        #expect(shapes.isEmpty)

        // The program's shape is what the pointer goes back to when it leaves a link.
        let surface = try #require(harness.surface)
        surface.sendMousePos(x: 20, y: Self.y(ofRow: 1, on: surface), modifiers: .super_)
        surface.sendMousePos(x: -1, y: -1, modifiers: [])
        #expect(shapes.last == GHOSTTY_MOUSE_SHAPE_POINTER)
        #expect(hovered == ["https://example.com/web", nil])
    }

    @Test
    func `a probe finds no link while the program tracks the mouse, whatever pointer shape it set`() async throws {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }
        var shapes: [ghostty_action_mouse_shape_e] = []
        harness.coordinator.bridge.onMouseShape = { shapes.append($0) }
        // Tracking resets the shape, so the program sets its own after it.
        harness.receive("\u{1B}[?1000h\u{1B}[?1006h\u{1B}]22;pointer\u{1B}\\" + Self.linkRows)
        _ = await harness.drain()
        try await Self.wait { shapes.last == GHOSTTY_MOUSE_SHAPE_POINTER }
        #expect(harness.surface?.isMouseCaptured == true)

        for row in 0 ... 3 {
            #expect(!Self.probe(row: row, in: harness).found, "row \(row)")
        }
    }

    @Test(arguments: [1000, 1003])
    func `a click through a probe sends the program that click alone, on the cell aimed at`(mode: Int) async {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }
        harness.receive("\u{1B}[?\(mode)h\u{1B}[?1006h" + Self.linkRows)
        _ = await harness.takeOutbound()

        _ = Self.probe(row: 1, click: true, in: harness)

        let column = 1 + 20 / Int(harness.surface?.size()?.cellWidthPixels ?? 1)
        let motion = mode == 1003 ? "\u{1B}[<35;\(column);2M" : ""
        let sent = await String(decoding: harness.takeOutbound(), as: UTF8.self)
        #expect(sent == motion + "\u{1B}[<0;\(column);2M\u{1B}[<0;\(column);2m")
    }

    @Test(arguments: [nil, "pointer"])
    func `with link previews off a probe finds a link but not its URL`(programShape: String?) async throws {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }
        harness.coordinator.controller = TerminalController { $0.withCustom("link-previews", "false") }
        var shapes: [ghostty_action_mouse_shape_e] = []
        harness.coordinator.bridge.onMouseShape = { shapes.append($0) }
        if let programShape {
            harness.receive("\u{1B}]22;\(programShape)\u{1B}\\")
        }
        harness.receive(Self.linkRows)
        _ = await harness.drain()
        if programShape != nil {
            try await Self.wait { shapes.contains(GHOSTTY_MOUSE_SHAPE_POINTER) }
        }

        #expect(!Self.probe(row: 0, in: harness).found)
        for (row, _) in Self.links {
            let link = Self.probe(row: row, in: harness)
            #expect(link.found, "row \(row)")
            #expect(link.url == nil)
        }
    }

    /// Plain text, then a detected URL, an OSC 8 hyperlink and a file path.
    private static let linkRows = "plain text only\r\n"
        + "https://example.com/web\r\n"
        + "\u{1B}]8;;mailto:test@example.com\u{1B}\\mail-link\u{1B}]8;;\u{1B}\\\r\n"
        + "/usr/share/dict/words"

    private static let links = [
        (row: 1, url: "https://example.com/web"),
        (row: 2, url: "mailto:test@example.com"),
        (row: 3, url: "/usr/share/dict/words"),
    ]

    /// The probe the iOS touch menu makes, in the middle of `row`.
    private static func probe(row: Int, click: Bool = false, in harness: GhosttySurfaceHarness) -> TerminalLinkProbe {
        guard let surface = harness.surface else {
            Issue.record("no surface to probe")
            return TerminalLinkProbe()
        }
        let bridge = harness.coordinator.bridge
        return bridge.probeLink(x: 20, y: y(ofRow: row, on: surface), mods: .super_, on: surface) { link in
            guard click else { return link }
            surface.sendMouseButton(state: GHOSTTY_MOUSE_PRESS, button: GHOSTTY_MOUSE_LEFT, modifiers: .super_)
            surface.sendMouseButton(state: GHOSTTY_MOUSE_RELEASE, button: GHOSTTY_MOUSE_LEFT, modifiers: .super_)
            return bridge.linkProbe ?? link
        }
    }

    private static func y(ofRow row: Int, on surface: TerminalSurface) -> Double {
        (Double(row) + 0.5) * Double(surface.size()?.cellHeightPixels ?? 16)
    }

    private static func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "the program's pointer shape never arrived")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func hover(_ url: String, through bridge: TerminalCallbackBridge) {
        url.withCString { pointer in
            var action = ghostty_action_s()
            action.tag = GHOSTTY_ACTION_MOUSE_OVER_LINK
            action.action.mouse_over_link.url = pointer
            action.action.mouse_over_link.len = numericCast(url.utf8.count)
            bridge.handleAction(action)
        }
    }
}
