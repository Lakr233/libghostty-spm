import AppKit
import Combine
import Foundation
@testable import GhosttyTerminal
import Testing

/// The platform view hears appearance changes from window attach and
/// effective-appearance callbacks, which SwiftUI can run inside its update
/// pass; adopting the scheme from there must not publish synchronously.
@Suite("TerminalColorSchemeAdoption", .serialized)
struct TerminalColorSchemeAdoptionTests {
    @Test
    @MainActor
    func `the view adopts its appearance on the next turn`() async {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }
        let state = TerminalViewState()
        let view = AppTerminalView(frame: .zero)
        view.appearance = NSAppearance(named: .darkAqua)
        view.delegate = state
        view.controller = state.controller
        #expect(state.controller.effectiveColorScheme == .light)

        var published = 0
        let sink = state.objectWillChange.sink { published += 1 }
        defer { sink.cancel() }

        view.updateColorScheme()
        #expect(published == 0)
        #expect(state.controller.effectiveColorScheme == .light)

        try? await Task.sleep(for: .milliseconds(100))
        #expect(published > 0)
        #expect(state.controller.effectiveColorScheme == .dark)
    }

    @Test
    @MainActor
    func `a surface created after deferred layout inherits the controller's dark color scheme`() async throws {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }

        let controller = TerminalController()
        controller.setColorScheme(.dark)
        #expect(controller.effectiveColorScheme == .dark)

        let outbound = LockedBytes()
        let session = InMemoryTerminalSession(
            write: { outbound.append($0) },
            resize: { _ in },
        )
        let view = AppTerminalView(frame: .zero)
        view.appearance = NSAppearance(named: .darkAqua)
        view.controller = controller
        view.configuration = TerminalSurfaceOptions(backend: .inMemory(session))

        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: 480, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false,
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        defer {
            view.removeFromSuperview()
            window.contentView = nil
        }

        // Attach at zero bounds so viewDidMoveToWindow() runs while surface == nil,
        // then size the view so Ghostty creates the surface on layout.
        window.contentView?.addSubview(view)
        #expect(view.surface == nil)

        view.frame = NSRect(x: 0, y: 0, width: 400, height: 280)
        view.layoutSubtreeIfNeeded()
        #expect(view.surface != nil)

        let reply = await queryColorScheme(on: session, outbound: outbound)
        #expect(reply == "\u{1B}[?997;1n")
    }

    @Test
    @MainActor
    func `rebuilding a surface preserves the controller's dark color scheme`() async throws {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }

        let controller = try #require(harness.coordinator.controller)
        controller.setColorScheme(.dark)
        #expect(controller.effectiveColorScheme == .dark)

        let outbound = LockedBytes()
        let replacement = InMemoryTerminalSession(
            write: { outbound.append($0) },
            resize: { _ in },
        )
        harness.coordinator.configuration = TerminalSurfaceOptions(backend: .inMemory(replacement))
        #expect(harness.surface != nil)

        let reply = await queryColorScheme(on: replacement, outbound: outbound)
        #expect(reply == "\u{1B}[?997;1n")
    }

    @Test
    @MainActor
    func `switching color scheme on an existing surface updates CSI 996n replies`() async throws {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }

        let controller = try #require(harness.coordinator.controller)
        #expect(controller.effectiveColorScheme == .light)

        harness.receive("\u{1B}[?996n")
        // Verify initial light scheme via harness drain.
        let initial = await queryColorScheme(on: harness)
        #expect(initial == "\u{1B}[?997;2n")

        controller.setColorScheme(.dark)
        let dark = await queryColorScheme(on: harness)
        #expect(dark == "\u{1B}[?997;1n")

        controller.setColorScheme(.light)
        let lightAgain = await queryColorScheme(on: harness)
        #expect(lightAgain == "\u{1B}[?997;2n")
    }

    @Test
    @MainActor
    func `switching color scheme updates CSI 996n even when light and dark themes are identical`() async throws {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }

        let controller = try #require(harness.coordinator.controller)
        controller.setTheme(TerminalTheme())
        controller.setColorScheme(.dark)

        let dark = await queryColorScheme(on: harness)
        #expect(dark == "\u{1B}[?997;1n")
    }

    @Test
    @MainActor
    func `setting color scheme directly on a surface updates CSI 996n without changing controller scheme`() async throws {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }

        let controller = try #require(harness.coordinator.controller)
        let surface = try #require(harness.surface)
        #expect(controller.effectiveColorScheme == .light)
        #expect(controller.lastConfigurationIssue == nil)

        surface.setColorScheme(TerminalColorScheme.dark.ghosttyValue)
        let dark = await queryColorScheme(on: harness)
        #expect(dark == "\u{1B}[?997;1n")

        surface.setColorScheme(TerminalColorScheme.light.ghosttyValue)
        let light = await queryColorScheme(on: harness)
        #expect(light == "\u{1B}[?997;2n")
    }

    @Test
    @MainActor
    func `switching color scheme delivers one config change per surface and preserves theme colors`() async throws {
        let harness = await GhosttySurfaceHarness.make()
        defer { harness.tearDown() }

        let controller = try #require(harness.coordinator.controller)
        var configChanges = 0
        harness.coordinator.bridge.onRenderRequest = { configChanges += 1 }

        controller.setColorScheme(.dark)
        #expect(controller.lastConfigurationIssue == nil)
        #expect(configChanges == 1)

        // Default dark theme (.afterglow) has background #212121.
        harness.receive("")
        harness.session.receive(Data("\u{1B}]11;?\u{1B}\\\u{1B}[?996n".utf8))
        harness.session.waitForPendingOutput()
        let reply = String(decoding: await harness.takeOutbound(), as: UTF8.self)
        #expect(reply.contains("rgb:2121/2121/2121"))
        #expect(reply.contains("\u{1B}[?997;1n"))
    }

    @MainActor
    private func queryColorScheme(on harness: GhosttySurfaceHarness) async -> String {
        harness.receive("")
        harness.session.receive(Data("\u{1B}[?996n".utf8))
        harness.session.waitForPendingOutput()
        let bytes = await harness.takeOutbound()
        return String(decoding: bytes, as: UTF8.self)
    }

    @MainActor
    private func queryColorScheme(
        on session: InMemoryTerminalSession,
        outbound: LockedBytes,
    ) async -> String {
        outbound.removeAll()
        session.receive(Data("\u{1B}[?996n\u{1B}[c".utf8))
        session.waitForPendingOutput()

        let marker = Data("\u{1B}[?62;22".utf8)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while clock.now < deadline {
            let bytes = outbound.bytes
            if let reply = bytes.range(of: marker) {
                return String(decoding: bytes[..<reply.lowerBound], as: UTF8.self)
            }
            await Task.yield()
        }
        Issue.record("device attributes reply never arrived")
        return String(decoding: outbound.bytes, as: UTF8.self)
    }
}
