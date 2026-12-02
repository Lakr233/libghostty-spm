import AppKit
import CoreGraphics
import Foundation
import GhosttyKit
@testable import GhosttyTerminal
import Testing

@MainActor
struct TerminalReadLinkTests {
    #if GHOSTTY_HAS_READ_LINK
        private func grid(
            _ surface: TerminalSurface, in harness: GhosttySurfaceHarness, scale: CGFloat = 1,
        ) async throws -> TerminalSelectionGrid {
            let initial = try #require(surface.size())
            surface.setSize(width: initial.cellWidthPixels * 50, height: initial.cellHeightPixels * 12)
            let metrics = try #require(surface.size())

            // The I/O thread applies the new terminal dimensions after the
            // renderer reports them. Wait for terminal geometry to catch up.
            harness.receive("resize marker")
            let deadline = ContinuousClock.now + .seconds(5)
            repeat {
                _ = surface.performBindingAction("select_all")
                if surface.selectionRegion()?.columns == Int(metrics.columns) { break }
                try await Task.sleep(for: .milliseconds(10))
            } while ContinuousClock.now < deadline
            try #require(surface.selectionRegion()?.columns == Int(metrics.columns))

            harness.receive("\u{1B}[?1049h\u{1B}[H\u{1B}[2J")
            let first = try #require(surface.readCells(0 ... 0, columns: Int(metrics.columns), viewport: true))
            return try #require(TerminalSelectionGrid(
                metrics: metrics, scale: scale, firstBaseline: first.firstBaseline, imeBottom: surface.imePoint().y,
            ))
        }

        private func center(_ grid: TerminalSelectionGrid, column: Int, row: Int = 0) -> CGPoint {
            let cell = grid.rect(for: row * grid.columns + column, viewportOffset: 0)
            return CGPoint(x: cell.midX, y: cell.midY)
        }

        @Test
        func testContentScaleTwoUsesViewPoints() async throws {
            let harness = await GhosttySurfaceHarness.make()
            defer { harness.tearDown() }
            let surface = try #require(harness.surface)
            let initial = try #require(surface.size())
            harness.coordinator.scaleFactor = { 2 }
            harness.coordinator.synchronizeMetrics()
            let deadline = ContinuousClock.now + .seconds(5)
            while surface.size()?.cellHeightPixels == initial.cellHeightPixels, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(surface.size()?.cellHeightPixels != initial.cellHeightPixels)
            let grid = try await grid(surface, in: harness, scale: 2)

            let target = "https://scale-two.test"
            harness.receive("\u{1B}[4;15H\u{1B}]8;;\(target)\u{1B}\\x\u{1B}]8;;\u{1B}\\")
            let point = center(grid, column: 14, row: 3)
            #expect(surface.readLink(at: point)?.url == target)
            #expect(surface.readLink(at: CGPoint(x: point.x * 2, y: point.y * 2)) == nil)
            #expect(surface.readLink(at: center(grid, column: 13, row: 3)) == nil)
        }

        @Test
        func `AppKit hit testing maps the top and bottom of the view to the matching terminal rows`() async throws {
            let turn = await GhosttySurfaceHarness.make()
            turn.coordinator.freeSurface()
            defer { turn.tearDown() }
            let rig = AppKitInputRig()
            defer { rig.tearDown() }
            let view = rig.view
            let surface = try #require(view.surface)
            let scale = CGFloat(view.core.scaleFactor())
            let metrics = try #require(surface.size())

            rig.receive("\u{1B}[?1049h\u{1B}[H\u{1B}[2Jfirst")
            let deadline = ContinuousClock.now + .seconds(5)
            repeat {
                _ = surface.performBindingAction("select_all")
                if surface.selectionRegion()?.rows == Int(metrics.rows) { break }
                try await Task.sleep(for: .milliseconds(10))
            } while ContinuousClock.now < deadline
            try #require(surface.selectionRegion()?.rows == Int(metrics.rows))

            let top = "https://top.test"
            let bottom = "https://bottom.test"
            rig.receive(
                "\u{1B}[H\u{1B}[2J\u{1B}]8;;\(top)\u{1B}\\first\u{1B}]8;;\u{1B}\\"
                    + "\u{1B}[\(metrics.rows);1H\u{1B}]8;;\(bottom)\u{1B}\\last\u{1B}]8;;\u{1B}\\\u{1B}[H",
            )
            let first = try #require(surface.readCells(0 ... 0, columns: Int(metrics.columns), viewport: true))
            let grid = try #require(TerminalSelectionGrid(
                metrics: metrics, scale: scale, firstBaseline: first.firstBaseline, imeBottom: surface.imePoint().y,
            ))
            let topCell = center(grid, column: 2)
            let bottomCell = center(grid, column: 2, row: Int(metrics.rows) - 1)
            #expect(view.readLink(at: CGPoint(x: topCell.x, y: view.bounds.height - topCell.y))?.url == top)
            #expect(view.readLink(at: CGPoint(x: bottomCell.x, y: view.bounds.height - bottomCell.y))?.url == bottom)
            #expect(view.readLink(at: CGPoint(x: view.bounds.minX - 1, y: view.bounds.midY)) == nil)
        }

        @Test
        func `a soft wrap preserves the target and hard edges decline an undelimited text match`() async throws {
            let harness = await GhosttySurfaceHarness.make()
            defer { harness.tearDown() }
            let surface = try #require(harness.surface)
            let grid = try await grid(surface, in: harness)
            let first = center(grid, column: 5)
            let second = center(grid, column: 5, row: 1)
            let prefix = "https://example.test/"
            let firstRow = prefix + String(repeating: "x", count: grid.columns - prefix.count)
            let continuation = "more-path?field=1"
            let reset = "\u{1B}[H\u{1B}[2J"

            harness.receive(firstRow + continuation)
            #expect(surface.readLink(at: first)?.url == firstRow + continuation)
            #expect(surface.readLink(at: first)?.kind == .unknown)
            #expect(surface.readLink(at: second)?.url == firstRow + continuation)

            for edge in [firstRow, String(firstRow.dropLast()) + ".", String(firstRow.dropLast(2)) + "字"] {
                harness.receive(reset + edge + "\r\n" + continuation)
                #expect(surface.readLink(at: first) == nil)
                #expect(surface.readLink(at: second) == nil)
            }

            let ordinary = prefix + "path"
            harness.receive(reset + ordinary + ". " + String(repeating: "x", count: grid.columns - ordinary.count - 2))
            #expect(surface.readLink(at: first)?.url == ordinary)
        }

        @Test
        func `OSC 8 returns its full Unicode destination independently of its label and row breaks`() async throws {
            let harness = await GhosttySurfaceHarness.make()
            defer { harness.tearDown() }
            let surface = try #require(harness.surface)
            let grid = try await grid(surface, in: harness)
            let target = "mailto:例@example.test"
            let osc8 = "\u{1B}]8;;"
            let end = "\u{1B}\\"
            harness.receive(osc8 + target + end + "https://label.test\r\n字" + osc8 + end)

            let link = try #require(surface.readLink(at: center(grid, column: 5)))
            #expect(link.kind == .osc8)
            #expect(surface.readLink(at: center(grid, column: 0, row: 1))?.url == target)
            #expect(surface.readLink(at: center(grid, column: 1, row: 1))?.url == target)
            #expect(surface.readLink(at: center(grid, column: 2, row: 1)) == nil)
            harness.receive("\u{1B}[H\u{1B}[2Jplain")
            #expect(surface.readLink(at: center(grid, column: 5)) == nil)
            #expect(link.url == target)
        }

        @Test
        func `points outside the grid miss without clamping or overflowing`() async throws {
            let harness = await GhosttySurfaceHarness.make()
            defer { harness.tearDown() }
            let surface = try #require(harness.surface)
            let grid = try await grid(surface, in: harness)
            let open = "\u{1B}]8;;https://actual.test\u{1B}\\"
            let close = "\u{1B}]8;;\u{1B}\\"
            harness.receive(open + String(repeating: "x", count: grid.columns) + close)
            let first = grid.rect(for: 0, viewportOffset: 0)
            let last = grid.rect(for: grid.columns - 1, viewportOffset: 0)
            #expect(surface.readLink(at: CGPoint(x: first.midX, y: first.midY))?.url == "https://actual.test")
            #expect(surface.readLink(at: CGPoint(x: last.midX, y: last.midY))?.url == "https://actual.test")
            for point in [
                CGPoint(x: first.minX - 0.5, y: first.midY),
                CGPoint(x: first.midX, y: first.minY - 0.5),
                CGPoint(x: last.maxX, y: last.midY),
                CGPoint(x: last.midX, y: 10_000),
            ] {
                #expect(surface.readLink(at: point) == nil)
            }

            // Call the native API directly as Swift rejects non-finite
            // values before the bridge.
            let raw = try #require(surface.rawValue)
            for x in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
                let miss = ghostty_surface_read_link(raw, x, first.midY, nil)
                #expect(miss.ptr == nil)
                ghostty_string_free(miss)
            }
            harness.coordinator.freeSurface()
            #expect(surface.readLink(at: CGPoint(x: first.midX, y: first.midY)) == nil)
        }

        @Test
        func `lookup leaves selection and callbacks untouched while the program owns the mouse`() async throws {
            let harness = await GhosttySurfaceHarness.make()
            defer { harness.tearDown() }
            let surface = try #require(harness.surface)
            let grid = try await grid(surface, in: harness)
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

            let url = "https://example.test"
            harness.receive("\u{1B}[?1003h\u{1B}[?1006h\u{1B}[>1s" + url)
            #expect(surface.isMouseCaptured)
            #expect(surface.performBindingAction("select_all"))
            let selection = try #require(surface.readSelection())
            let point = center(grid, column: 5)
            #expect(surface.readLink(at: point)?.url == url)
            #expect(surface.readLink(at: point)?.url == url)
            #expect(surface.readSelection() == selection)
            #expect(hovered.isEmpty && shapes.isEmpty && opened.isEmpty)
            #expect((await harness.takeOutbound()).isEmpty)
        }
    #else
        @Test
        func `the previous published binary returns nil without attempting link lookup through input`() async throws {
            let harness = await GhosttySurfaceHarness.make()
            defer { harness.tearDown() }
            let surface = try #require(harness.surface)
            let url = "https://example.test/"
            harness.receive("\u{1B}[?1003h\u{1B}[?1006h" + url)
            #expect(surface.readLink(at: CGPoint(x: 20, y: 8)) == nil)
            #expect((await harness.takeOutbound()).isEmpty)
        }
    #endif
}
