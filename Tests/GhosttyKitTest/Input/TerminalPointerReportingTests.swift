import AppKit
import Foundation
import GhosttyKit
@testable import GhosttyTerminal
import Testing

/// Ghostty encodes mouse protocols. UIKit only translates physical input.
@MainActor
struct TerminalPointerReportingTests {
    @Test
    func `SGR click is encoded when mouse tracking is on`() async {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }
        guard let surface = harness.surface else { return }
        harness.receive("\u{1B}[?1000h\u{1B}[?1006h")

        surface.sendMousePos(x: 12, y: 12)
        _ = surface.sendMouseButton(
            state: GHOSTTY_MOUSE_PRESS,
            button: GHOSTTY_MOUSE_LEFT,
        )
        _ = surface.sendMouseButton(
            state: GHOSTTY_MOUSE_RELEASE,
            button: GHOSTTY_MOUSE_LEFT,
        )

        let bytes = await harness.drain()
        #expect(bytes.contains(Data("\u{1B}[<".utf8)))
    }

    @Test
    func `a click is not a mouse report when tracking is off`() async {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }
        guard let surface = harness.surface else { return }

        surface.sendMousePos(x: 12, y: 12)
        _ = surface.sendMouseButton(
            state: GHOSTTY_MOUSE_PRESS,
            button: GHOSTTY_MOUSE_LEFT,
        )
        _ = surface.sendMouseButton(
            state: GHOSTTY_MOUSE_RELEASE,
            button: GHOSTTY_MOUSE_LEFT,
        )

        let bytes = await harness.drain()
        #expect(!bytes.contains(Data("\u{1B}[<".utf8)))
        #expect(!bytes.contains(Data("\u{1B}[M".utf8)))
    }

    @Test(arguments: [(2, 1), (3, 128), (4, 129)] as [(Int, Int)])
    func `AppKit middle and side buttons keep their own SGR codes`(number: Int, code: Int) async throws {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }
        let rig = AppKitInputRig()
        defer { rig.tearDown() }
        rig.receive("\u{1B}[?1000h\u{1B}[?1006h")

        try rig.view.otherMouseDown(with: otherMouseEvent(.otherMouseDown, number: number))
        let press = await rig.take().visible
        #expect(press.hasPrefix("\\e[<\(code);") && press.hasSuffix("M"), "\(press)")

        try rig.view.otherMouseUp(with: otherMouseEvent(.otherMouseUp, number: number))
        let release = await rig.take().visible
        #expect(release.hasPrefix("\\e[<\(code);") && release.hasSuffix("m"), "\(release)")
    }

    /// The event has no window, so its location is the screen's, which the
    /// view reads as its own.
    private func otherMouseEvent(_ type: CGEventType, number: Int) throws -> NSEvent {
        let screenHeight = CGDisplayBounds(CGMainDisplayID()).height
        let source = try #require(CGEvent(
            mouseEventSource: nil, mouseType: type,
            mouseCursorPosition: CGPoint(x: 200, y: screenHeight - 300), mouseButton: .center,
        ))
        source.setIntegerValueField(.mouseEventButtonNumber, value: Int64(number))
        source.flags = []
        let event = try #require(NSEvent(cgEvent: source))
        #expect(event.buttonNumber == number)
        return event
    }
}
