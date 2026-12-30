import XCTest

// These tests drive a UIKit app (iPhone, iPad, Mac Catalyst). The whole file
// sits in the UIKit branch so every `targetEnvironment` check below is nested
// inside it, the order AGENTS.md requires: Catalyst imports UIKit *and*
// AppKit, so UIKit is always asked first.
#if canImport(UIKit)
    import UIKit

    #if targetEnvironment(macCatalyst)
        import AppKit
    #endif

    final class MobileGhosttyAppUITests: XCTestCase {
        private var app: XCUIApplication!
        /// Set by a launch, cleared by the first text to show after it.
        private var awaitsFirstOutput = false
        private var testStart = Date()

        override func setUpWithError() throws {
            continueAfterFailure = false
            testStart = Date()
            if ProcessInfo.processInfo.environment["LIBGHOSTTY_INLINE_SELECTION"] == "0",
               name.contains("testInline")
            {
                throw XCTSkip("Inline selection is disabled in this test pass")
            }
            app = XCUIApplication()
            installSystemAlertHandler()
            #if !targetEnvironment(macCatalyst)
                XCUIDevice.shared.orientation = launchOrientation
            #endif
            launchApp()
        }

        /// Comfortably past the 0.7 s long-press recognizer. At 0.8 s an iPad
        /// press ended as a single tap: no menu, and the keyboard toggled
        /// away. A loaded runner can still shorten it, see `longPress`.
        private static let longPressDuration: TimeInterval = 1.2

        /// How long the app may take to show itself, to take the keyboard and
        /// to show its first text, after a launch or a return to the front.
        /// The first keyboard delivery on a fresh hosted simulator was seen
        /// to take 12 s.
        private static let launchTimeout: TimeInterval = 30

        /// How long a step may take to show what it asked for. The slowest
        /// one to pass on a hosted runner took 4 s. It only decides when a
        /// failure is called, so there is no reason to cut it fine.
        private static let stepTimeout: TimeInterval = 15

        /// How long a menu may take to close. All 421 that closed on hosted
        /// runners were gone at the first look, a second after the tap. A
        /// slow query does not count against it, see `waitFor`.
        private static let menuCloseTimeout: TimeInterval = 4

        /// Pins the app to English so menu titles and key labels match the
        /// strings below on any host language (a Chinese system localizes
        /// UIKit's edit menu and the keyboard's Space and Return keys).
        ///
        /// Every launch goes through here: a test that set `launchArguments` itself dropped `--no-inline-selection`
        /// and ran with inline selection on in the pass that turns it off.
        private func launchApp(_ arguments: [String] = []) {
            app.launchArguments = ["--ui-testing"] + arguments + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            if ProcessInfo.processInfo.environment["LIBGHOSTTY_INLINE_SELECTION"] == "0" {
                app.launchArguments.append("--no-inline-selection")
            }
            awaitsFirstOutput = true
            app.launch()
        }

        override func tearDownWithError() throws {
            if app != nil {
                capture("final-state")
            }
            #if !targetEnvironment(macCatalyst)
                if XCUIDevice.shared.orientation != launchOrientation {
                    XCUIDevice.shared.orientation = launchOrientation
                }
            #endif
            app = nil
        }

        #if !targetEnvironment(macCatalyst)
            private var launchOrientation: UIDeviceOrientation {
                UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
            }
        #endif

        // MARK: - Lifecycle and stress

        func testTypedCommandBurstProducesEveryOutputInOrder() throws {
            let terminal = try requireTerminalInteractionTarget()
            typeTerminalText("clear\n", in: terminal)
            let expected = (1 ... 8).map { String(format: "burst-%02d", $0) }
            let burst = expected.map { "echo \($0)\n" }.joined()
            typeTerminalText(burst, in: terminal)

            let viewport = waitForViewport("all burst outputs") { text in
                Self.outputLines(of: text).filter { $0.hasPrefix("burst-") } == expected
            }
            XCTAssertNotNil(viewport)
            capture("burst-output")
        }

        func testBackgroundForegroundKeepsTerminalUsable() throws {
            let terminal = try requireTerminalInteractionTarget()
            typeTerminalText("echo before-background\n", in: terminal)
            waitForOutputLine("before-background")

            for cycle in 1 ... 3 {
                sendAppToBackgroundAndBack()
                capture("foreground-\(cycle)")
                XCTAssertTrue(
                    Self.outputLines(of: viewportText()).contains("before-background"),
                    "Earlier output was lost after background cycle \(cycle)",
                )
                typeTerminalText("echo after-foreground-\(cycle)\n", in: terminal)
                waitForOutputLine("after-foreground-\(cycle)")
            }
        }

        func testLongOutputScrollsBackAndReturnsOnTyping() throws {
            let terminal = try requireTerminalInteractionTarget()
            typeTerminalText(String(repeating: "help\n", count: 6) + "echo long-output-done\n", in: terminal)
            // Trimmed lines lose the prompt's trailing space.
            let bottom = waitForViewport("six help blocks") { text in
                let lines = Self.outputLines(of: text)
                return lines.contains("long-output-done") && lines.last?.hasSuffix("%") == true
            }
            let bottomText = try XCTUnwrap(bottom)

            scrollTerminalIntoHistory(terminal)
            waitForViewport("viewport scrolled into history") { $0 != bottomText }
            capture("scrolled-into-history")

            typeTerminalText("echo after-scroll\n", in: terminal)
            waitForOutputLine("after-scroll")
            capture("scrolled-back-on-typing")
        }

        func testRelaunchStartsAFreshUsableTerminal() throws {
            var terminal = try requireTerminalInteractionTarget()
            typeTerminalText("echo before-relaunch\n", in: terminal)
            waitForOutputLine("before-relaunch")

            app.terminate()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
            launchApp()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))

            terminal = try requireTerminalInteractionTarget()
            let fresh = waitForViewport("welcome banner after relaunch") {
                $0.contains("GhosttyKit Sandbox Demo")
            }
            XCTAssertFalse(fresh?.contains("before-relaunch") ?? true)
            typeTerminalText("echo after-relaunch\n", in: terminal)
            waitForOutputLine("after-relaunch")
        }

        #if targetEnvironment(macCatalyst)
            func testWindowResizeChangesGridAndKeepsTerminalUsable() throws {
                let terminal = try requireTerminalInteractionTarget()
                let original = try XCTUnwrap(terminalGridSize(in: terminal))

                let window = app.windows.firstMatch
                let originalWidth = window.frame.width
                // The left edge: a window as wide as the screen has its right
                // edge on the display border, where a drag does not resize.
                dragWindowLeftEdge(window, by: 240)
                waitForFrameWidth(of: window) { $0 < originalWidth - 100 }
                let narrowed = try XCTUnwrap(terminalGridSize(in: terminal))
                let narrowedWidth = window.frame.width
                XCTAssertLessThan(narrowed.columns, original.columns)
                capture("window-narrowed")

                dragWindowLeftEdge(window, by: -240)
                // The window manager can leave screen-edge margins when growing
                // back. Verify both resize directions without requiring the old frame.
                waitForFrameWidth(of: window) { $0 > narrowedWidth + 100 }
                let restored = try XCTUnwrap(terminalGridSize(in: terminal))
                XCTAssertGreaterThan(restored.columns, narrowed.columns)
                typeTerminalText("echo after-resize\n", in: terminal)
                waitForOutputLine("after-resize")
            }
        #else
            func testRotationResizesGridAndKeepsTerminalUsable() throws {
                let terminal = try requireTerminalInteractionTarget()
                let original = try XCTUnwrap(terminalGridSize(in: terminal))
                let rotated: UIDeviceOrientation = isIPad ? .portrait : .landscapeLeft

                XCUIDevice.shared.orientation = rotated
                let turned = try XCTUnwrap(waitForGridSize(in: terminal) { $0.columns != original.columns })
                if isIPad {
                    XCTAssertLessThan(turned.columns, original.columns)
                } else {
                    XCTAssertGreaterThan(turned.columns, original.columns)
                }
                capture("rotated")
                typeTerminalText("echo rotated\n", in: terminal)
                waitForOutputLine("rotated")

                XCUIDevice.shared.orientation = launchOrientation
                let restored = try XCTUnwrap(waitForGridSize(in: terminal) { $0.columns == original.columns })
                XCTAssertEqual(restored.columns, original.columns)
                typeTerminalText("echo rotated-back\n", in: terminal)
                waitForOutputLine("rotated-back")
            }

            func testSoftwareKeyboardToggleResizesAndKeepsTerminalUsable() throws {
                let terminal = try requireTerminalInteractionTarget()
                requireSoftwareKeyboard(in: terminal)
                let keyboard = app.keyboards.firstMatch
                XCTAssertTrue(keyboard.waitForExistence(timeout: Self.stepTimeout))
                let shownGrid = try XCTUnwrap(terminalGridSize(in: terminal))
                let shownHeight = terminal.frame.height

                for cycle in 1 ... 3 {
                    toggleKeyboard(in: terminal, to: false)
                    XCTAssertTrue(keyboard.waitForNonExistence(timeout: Self.stepTimeout), "Keyboard stayed up, cycle \(cycle)")
                    XCTAssertGreaterThan(terminal.frame.height, shownHeight, "Terminal did not grow, cycle \(cycle)")
                    toggleKeyboard(in: terminal, to: true)
                    XCTAssertTrue(keyboard.waitForExistence(timeout: Self.stepTimeout), "Keyboard did not return, cycle \(cycle)")
                }
                capture("keyboard-toggled")

                // The last tap can have brought up the accessory bar alone.
                requireSoftwareKeyboard(in: terminal)
                let finalGrid = try XCTUnwrap(terminalGridSize(in: terminal))
                XCTAssertEqual(finalGrid, shownGrid)
                typeTerminalText("echo after-keyboard-toggle\n", in: terminal)
                waitForOutputLine("after-keyboard-toggle")
            }

            /// A tap far below the prompt raises the keyboard without
            /// pushing the screen's few lines into scrollback: the tap's
            /// click must not pin a blank row the resize would trim.
            func testLowTapRaisingKeyboardKeepsScreenContent() throws {
                let terminal = try requireTerminalInteractionTarget()
                requireSoftwareKeyboard(in: terminal)
                let keyboard = app.keyboards.firstMatch
                XCTAssertTrue(keyboard.waitForExistence(timeout: Self.stepTimeout))
                typeTerminalText("clear\necho low-tap-anchor\n", in: terminal)
                waitForOutputLine("low-tap-anchor")
                let rows = viewportText().components(separatedBy: "\n").count

                toggleKeyboard(in: terminal, to: false)
                XCTAssertTrue(keyboard.waitForNonExistence(timeout: Self.stepTimeout))
                let low = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
                if isIPad {
                    low.tap()
                } else {
                    low.press(forDuration: 0.01)
                }
                // On a simulator a tap can bring up the accessory bar alone, and
                // `keyboard` exists even then, below the screen.
                requireSoftwareKeyboard(in: terminal)
                waitForViewport("the grid as high as before") { $0.components(separatedBy: "\n").count == rows }
                // The next command's output comes after the resize, so a line
                // the resize pushed out is gone by then.
                typeTerminalText("echo low-tap-after\n", in: terminal)
                let viewport = waitForViewport("output after the low tap") {
                    Self.outputLines(of: $0).contains("low-tap-after")
                }
                XCTAssertTrue(Self.outputLines(of: viewport ?? "").contains("low-tap-anchor"), viewport ?? "")
                capture("low-tap-keyboard-raised")
            }
        #endif

        // MARK: - Lifecycle helpers

        private struct GridSize: Equatable {
            var columns: Int
            var rows: Int
        }

        private var outputElement: XCUIElement {
            app.descendants(matching: .any)["terminal.output"].firstMatch
        }

        private func viewportText() -> String {
            (outputElement.value as? String) ?? ""
        }

        private static func outputLines(of viewport: String) -> [String] {
            viewport.components(separatedBy: "\n").map {
                $0.trimmingCharacters(in: .whitespaces)
            }.filter { !$0.isEmpty }
        }

        @discardableResult
        private func waitForViewport(
            _ description: String,
            until condition: (String) -> Bool,
        ) -> String? {
            let text = waitFor(
                "viewport: \(description)",
                timeout: awaitsFirstOutput ? Self.launchTimeout : Self.stepTimeout,
                // Not `snapshot()`, which cuts a value off after 512 characters.
                // `value` fails the test on an element that is not there; this
                // one stays from the launch on.
                read: { outputElement.exists ? outputElement.value as? String : nil },
                until: condition,
            )
            if text != nil {
                awaitsFirstOutput = false
            }
            return text
        }

        private func waitForOutputLine(_ line: String) {
            waitForViewport("output line \(line)") {
                Self.outputLines(of: $0).contains(line)
            }
        }

        /// Clears the screen and runs `size`, so the one `columns:` line on
        /// screen is the grid the shell sees now.
        private func terminalGridSize(in terminal: XCUIElement) -> GridSize? {
            typeTerminalText("clear\nsize\n", in: terminal)
            var grid: GridSize?
            waitForViewport("size output") { text in
                grid = Self.parseGridSize(text)
                return grid != nil
            }
            return grid
        }

        private func waitForGridSize(
            in terminal: XCUIElement,
            until condition: (GridSize) -> Bool,
        ) -> GridSize? {
            waitFor("the expected grid size", timeout: Self.stepTimeout, read: {
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                return terminalGridSize(in: terminal)
            }, until: condition)
        }

        private static func parseGridSize(_ viewport: String) -> GridSize? {
            for line in outputLines(of: viewport).reversed() where line.hasPrefix("columns: ") {
                let numbers = line.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                guard numbers.count >= 2 else { continue }
                return GridSize(columns: numbers[0], rows: numbers[1])
            }
            return nil
        }

        private func sendAppToBackgroundAndBack() {
            #if targetEnvironment(macCatalyst)
                // Once: none of 19 runs on hosted runners needed a second Cmd+H.
                let window = app.windows.firstMatch
                app.typeKey("h", modifierFlags: .command)
                waitFor("the window hidden", timeout: Self.launchTimeout, read: { window.isHittable }) { !$0 }
                app.activate()
                XCTAssertTrue(window.waitForExistence(timeout: Self.stepTimeout))
            #else
                let before = waitForSettledKeyboard()
                // One press, and time for it: under load the app was seen to leave
                // the screen ten seconds later, and XCTest to call it in front for
                // six more. A second press would arrive as late, and could take the
                // app away again once it is back.
                XCUIDevice.shared.press(.home)
                let away = waitFor("the app in the background", timeout: Self.launchTimeout, failing: false, read: { app.state }) {
                    $0 == .runningBackground || $0 == .runningBackgroundSuspended
                }
                if away == nil {
                    let now = try? terminalFocus()
                    XCTFail("""
                    The app did not leave for the Home screen: XCTest state \(app.state.rawValue), \
                    the app before \(String(describing: before)), now \(String(describing: now))
                    """)
                }
                app.activate()
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: Self.launchTimeout))
                // XCTest says so before the scene is active, and text typed
                // in between is lost.
                waitFor("the app active again", timeout: Self.launchTimeout, read: terminalFocus) {
                    $0.isActive && $0.activations > before?.activations ?? 0
                }
            #endif
        }

        private func scrollTerminalIntoHistory(_ terminal: XCUIElement) {
            #if targetEnvironment(macCatalyst)
                terminal.scroll(byDeltaX: 0, deltaY: 300)
            #else
                dragFinger(
                    from: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)),
                    to: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)),
                )
            #endif
        }

        #if targetEnvironment(macCatalyst)
            private func dragWindowLeftEdge(_ window: XCUIElement, by dx: CGFloat) {
                let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                    .withOffset(CGVector(dx: 1, dy: 0))
                // A mouse drag. Since Xcode 27 `press(forDuration:thenDragTo:)`
                // plays a touch digitizer gesture on the Mac, which moves no
                // window edge and selects nothing.
                edge.click(forDuration: 0.3, thenDragTo: edge.withOffset(CGVector(dx: dx, dy: 0)))
            }

            private func waitForFrameWidth(of window: XCUIElement, _ condition: (CGFloat) -> Bool) {
                waitFor("the expected window width", timeout: Self.stepTimeout, read: { window.frame.width }, until: condition)
            }
        #endif

        #if !targetEnvironment(macCatalyst)
            func testInlineLongPressSelectionCopiesWithAccessoryCommand() throws {
                launchApp(["--ui-testing-copy-fixture"])
                let terminal = try requireTerminalInteractionTarget()
                waitForOutputLine("touch-copy-ready")
                requireSoftwareKeyboard(in: terminal)
                longPress(in: terminal, at: pointerCell(in: terminal, column: 4))
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                let command = accessoryKey("Command")
                XCTAssertTrue(command.waitForExistence(timeout: Self.stepTimeout))
                command.tap()
                app.keys["c"].tap()
                XCTAssertEqual(copiedSelectionText(in: terminal), "touch-copy-ready")
                waitForMenuToClose("Copy")

                // Copy spends the armed modifier; ordinary typing and the
                // next Command shortcut must still reach the shell afterwards.
                // The visible suffix confirms that delayed Space delivery has
                // finished before arming Command for the next key.
                tapSoftwareKeys("echo x")
                waitForViewport("ordinary software keys committed") {
                    Self.outputLines(of: $0).last?.hasSuffix("% echo x") == true
                }
                command.tap()
                app.keys["v"].tap()
                app.buttons["Return"].tap()
                waitForOutputLine("xtouch-copy-ready")
            }

            func testInlinePublicKeyCopiesWithExplicitAndStickyCommand() throws {
                for sticky in [false, true] {
                    launchApp(["--ui-testing-copy-fixture", "--ui-testing-public-copy"]
                        + (sticky ? ["--ui-testing-sticky-copy"] : []))
                    let terminal = try requireTerminalInteractionTarget()
                    waitForOutputLine("touch-copy-ready")
                    // Before the copy: raising the keyboard can type through
                    // XCTest, which replaces the pasteboard.
                    requireSoftwareKeyboard(in: terminal)
                    longPress(in: terminal, at: pointerCell(in: terminal, column: 4))
                    XCTAssertTrue(app.menuItems["Send Key"].waitForExistence(timeout: Self.stepTimeout))
                    app.menuItems["Send Key"].tap()
                    XCTAssertEqual(copiedSelectionText(in: terminal), "touch-copy-ready")
                    waitForMenuToClose("Copy")

                    // A public key spends an armed modifier exactly once.
                    tapSoftwareKeys("echo x")
                    waitForViewport("ordinary software keys committed") {
                        Self.outputLines(of: $0).last?.hasSuffix("% echo x") == true
                    }
                    accessoryKey("Command").tap()
                    app.keys["v"].tap()
                    app.buttons["Return"].tap()
                    waitForOutputLine("xtouch-copy-ready")
                }
            }

            func testInlineKeyCommandsAndAccessoryArrowsClearSelection() throws {
                launchApp(["--ui-testing-copy-fixture", "--ui-testing-key-commands"])
                let terminal = try requireTerminalInteractionTarget()
                waitForOutputLine("touch-copy-ready")
                for input in ["arrow", "control", "escape"] {
                    longPress(in: terminal, at: pointerCell(in: terminal, column: 4))
                    XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                    switch input {
                    case "arrow": accessoryKey("Left Arrow").tap()
                    case "control": revealNativeMenuItem("Send Control A").tap()
                    default: revealNativeMenuItem("Send Escape").tap()
                    }
                    waitForMenuToClose("Copy")
                    // A range kept behind the dismissed menu would take this
                    // tap instead of the keyboard.
                    let settled = try XCTUnwrap(waitForSettledKeyboard())
                    toggleKeyboard(in: terminal, to: !settled.isFocused)
                }
            }

            func testInlineLongPressSelectionCopiesWithKeyboard() throws {
                let terminal = try requireTerminalInteractionTarget()
                typeTerminalText("clear\necho touch-copy-ready\n", in: terminal)
                waitForOutputLine("touch-copy-ready")
                longPress(in: terminal, at: pointerCell(in: terminal, column: 4))
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                waitForKeyboardFocus(in: terminal)
                app.typeKey("c", modifierFlags: .command)
                waitForMenuToClose("Copy")
                XCTAssertEqual(copiedSelectionText(in: terminal), "touch-copy-ready")
            }

            func testInlineTouchSelectionKeepsKeyboardHidden() throws {
                for capturesMouse in [false, true] {
                    launchApp(["--ui-testing-hidden-selection"] + (capturesMouse ? ["--ui-testing-mouse-capture"] : []))
                    let terminal = try requireTerminalInteractionTarget()
                    waitForOutputLine("touch-copy-ready")
                    XCTAssertFalse(app.keyboards.firstMatch.exists)

                    let word = pointerCell(in: terminal, column: 4)
                    for gesture in ["double tap", "triple tap", "long press"] {
                        switch gesture {
                        case "double tap": word.doubleTap()
                        case "triple tap": terminal.tap(withNumberOfTaps: 3, numberOfTouches: 1)
                        default: longPress(in: terminal, at: pointerCell(in: terminal, column: 4))
                        }
                        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                        XCTAssertFalse(app.keyboards.firstMatch.exists)
                        app.menuItems["Copy"].tap()
                        waitForMenuToClose("Copy")
                        XCTAssertEqual(copiedSelectionText(in: terminal), "touch-copy-ready")
                        XCTAssertFalse(app.keyboards.firstMatch.exists)
                    }

                    for action in ["Select", "Select All"] {
                        longPress(in: terminal, at: pointerCell(in: terminal, column: 24))
                        XCTAssertTrue(app.menuItems[action].waitForExistence(timeout: Self.stepTimeout))
                        XCTAssertFalse(app.keyboards.firstMatch.exists)
                        app.menuItems[action].tap()
                        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                        XCTAssertFalse(app.keyboards.firstMatch.exists)
                        if action == "Select" {
                            app.menuItems["Select All"].tap()
                            XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                            XCTAssertFalse(app.keyboards.firstMatch.exists)
                        }
                        app.menuItems["Copy"].tap()
                        waitForMenuToClose("Copy")
                        XCTAssertTrue((copiedSelectionText(in: terminal) ?? "").contains("touch-copy-ready"))
                        XCTAssertFalse(app.keyboards.firstMatch.exists)
                    }
                }
            }

            func testInlineSelectFromWhitespaceAllowsBothHandlesToTrimTheText() throws {
                launchApp(["--ui-testing-hidden-selection"])
                let terminal = try requireTerminalInteractionTarget()
                waitForOutputLine("touch-copy-ready")
                longPress(in: terminal, at: pointerCell(in: terminal, column: 24))
                XCTAssertTrue(app.menuItems["Select"].waitForExistence(timeout: Self.stepTimeout))
                app.menuItems["Select"].tap()
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                capture("inline-select-row-text")

                // Select ends at the text, so its handle can trim within the row.
                let end = pointerCell(in: terminal, column: 16, fraction: 0)
                let trimmedEnd = pointerCell(in: terminal, column: 10, fraction: 0)
                makeDrag { end.press(forDuration: 0.1, thenDragTo: trimmedEnd) }
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                // Grab inside the handle's hit target, away from the screen edge
                // where XCTest clamps touch coordinates, and move six columns.
                let start = pointerCell(in: terminal, column: 2, fraction: 0)
                let trimmedStart = pointerCell(in: terminal, column: 8, fraction: 0)
                makeDrag { start.press(forDuration: 0.1, thenDragTo: trimmedStart) }
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                capture("inline-select-row-trimmed")
                app.menuItems["Copy"].tap()
                // UIKit's pan threshold and XCTest's interpolation can shift the
                // final cell. Both ends must still trim within the original row.
                let copied = try XCTUnwrap(copiedSelectionText(in: terminal))
                XCTAssertTrue("touch-copy-ready".contains(copied))
                XCTAssertTrue(copied.contains("copy"))
                XCTAssertFalse(copied.hasPrefix("touch-"))
                XCTAssertFalse(copied.hasSuffix("-ready"))
                XCTAssertFalse(app.keyboards.firstMatch.exists)
            }

            func testInlineSelectionSwitchesBetweenTouchPointerAndKeyboard() throws {
                guard isIPad else { throw XCTSkip("Pointer mixing requires iPad") }
                launchApp()
                let terminal = try requireTerminalInteractionTarget()
                typeTerminalText("clear\necho mixed-input left middle right\n", in: terminal)
                waitForOutputLine("mixed-input left middle right")
                let word = pointerCell(in: terminal, column: 4)
                word.doubleTap()
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.8)).click()
                waitForMenuToClose("Copy")

                typeTerminalText("clear\necho \(iPadPointerSelectionPrefix)\(expectedPointerSelection)\n", in: terminal)
                waitForOutputLine("\(iPadPointerSelectionPrefix)\(expectedPointerSelection)")
                dismissTerminalKeyboard(in: terminal)
                let rightClick = dragIPadPointerSelection(in: terminal)
                openCopyMenuAndCopySelection(in: terminal, screenshotName: "mixed-pointer-copy", rightClickCoordinate: rightClick)

                typeTerminalText("clear\necho touch-copy-ready\n", in: terminal)
                waitForOutputLine("touch-copy-ready")
                pointerCell(in: terminal, column: 4).doubleTap()
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                waitForKeyboardFocus(in: terminal)
                app.typeKey("c", modifierFlags: .command)
                waitForMenuToClose("Copy")
                let copied = try XCTUnwrap(copiedSelectionText(in: terminal))
                XCTAssertEqual(copied, "touch-copy-ready")
                // XCTest's typeText can deliver through the pasteboard and
                // would replace the copy; hardware keys never touch it.
                for key in ["e", "c", "h", "o", XCUIKeyboardKey.space.rawValue] {
                    app.typeKey(key, modifierFlags: [])
                }
                app.typeKey("v", modifierFlags: .command)
                waitForViewport("touch selection pasted at the prompt") {
                    Self.outputLines(of: $0).last?.hasSuffix("% echo \(copied)") == true
                }
            }

            func testInlinePinchChangesTheGridAndKeepsTypingUsable() throws {
                launchApp()
                let terminal = try requireTerminalInteractionTarget()
                let original = try XCTUnwrap(terminalGridSize(in: terminal))
                makeDrag { terminal.pinch(withScale: 1.4, velocity: 1.0) }
                let zoomed = try XCTUnwrap(waitForGridSize(in: terminal) { $0.columns < original.columns })
                XCTAssertLessThan(zoomed.columns, original.columns)
                typeTerminalText("echo after-pinch\n", in: terminal)
                waitForOutputLine("after-pinch")
            }

            func testInlineSingleTapTogglesKeyboardAndKeepsNativeAccessory() throws {
                launchApp()
                let terminal = try requireTerminalInteractionTarget()
                typeTerminalText("echo tap-keyboard\n", in: terminal)
                XCTAssertTrue(accessoryKey("Control").exists)
                toggleKeyboard(in: terminal, to: false)
                XCTAssertFalse(accessoryKey("Control").isHittable)
                capture("inline-keyboard-hidden")
                toggleKeyboard(in: terminal, to: true)
                XCTAssertTrue(accessoryKey("Control").waitForExistence(timeout: Self.stepTimeout))
                XCTAssertFalse(app.menuItems["Select"].exists)
                capture("inline-keyboard-shown")
            }

            func testInlineSingleTapClosesMenuBeforeTogglingKeyboard() throws {
                launchApp()
                let terminal = try requireTerminalInteractionTarget()
                typeTerminalText("echo menu-priority\n", in: terminal)
                longPress(in: terminal, at: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.8)))
                XCTAssertTrue(app.menuItems["Select"].waitForExistence(timeout: Self.stepTimeout))
                terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.8)).tap()
                waitForMenuToClose("Select")
                waitForKeyboardFocus(in: terminal)
                toggleKeyboard(in: terminal, to: false)
            }

            func testInlineLongPressDragExtendsSelectionAndOpensMenuOnLift() throws {
                launchApp(["--ui-testing-link-fixture"])
                let terminal = try requireTerminalInteractionTarget()
                waitForOutputLine("alpha beta gamma")
                let start = pointerCell(in: terminal, column: 2, row: 3)
                let end = pointerCell(in: terminal, column: 9, row: 3)
                makeDrag {
                    start.press(
                        forDuration: Self.longPressDuration, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1,
                    )
                }
                logDelivery(of: "long-press", attempt: 1)
                // Not made again if it arrives as something else: there are links around.
                if isUndelivered("long press", gestures.last?.touch, lasting: \.held, atLeast: Self.longPressRecognition) {
                    failUndelivered("long press")
                }
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                app.menuItems["Copy"].tap()
                let copied = try XCTUnwrap(copiedSelectionText(in: terminal))
                XCTAssertTrue(copied.contains("alpha"), copied)
                XCTAssertTrue(copied.contains("beta"), copied)
            }

            func testTouchTapOpensWebLinksAndRespectsCommand() throws {
                launchApp(["--ui-testing-open-url", "--ui-testing-link-fixture"])
                let terminal = try requireTerminalInteractionTarget()
                waitForOutputLine("alpha beta gamma")
                waitForKeyboardFocus(in: terminal)
                let opened = app.staticTexts["terminal.openedURL"]
                XCTAssertTrue(opened.waitForExistence(timeout: Self.stepTimeout))

                func shortTap(_ coordinate: XCUICoordinate) {
                    if isIPad {
                        coordinate.tap()
                    } else {
                        coordinate.press(forDuration: 0.01)
                    }
                }

                // Plain tap on an http(s) URL opens it without toggling the keyboard.
                shortTap(pointerCell(in: terminal, column: 10, row: 0))
                waitForOpenedURL("https://example.com/tap", in: opened)
                XCTAssertEqual(opened.value as? String, "https://example.com/tap")
                waitForKeyboardFocus(in: terminal)

                // Plain tap on an OSC 8 http(s) hyperlink opens its URI without toggling the keyboard.
                shortTap(pointerCell(in: terminal, column: 4, row: 1))
                waitForOpenedURL("https://example.com/osc8", in: opened)
                waitForKeyboardFocus(in: terminal)

                // Command armed on the accessory bar opens non-web links too, leaving the keyboard alone.
                let command = accessoryKey("Command")
                XCTAssertTrue(command.waitForExistence(timeout: Self.stepTimeout))
                command.tap()
                shortTap(pointerCell(in: terminal, column: 4, row: 2))
                waitForOpenedURL("mailto:test@example.com", in: opened)
                waitForKeyboardFocus(in: terminal)

                // Plain tap on a non-web link toggles the keyboard and does not open it again.
                let beforePlainNonWeb = opened.value as? String ?? ""
                shortTap(pointerCell(in: terminal, column: 4, row: 2))
                waitForKeyboardFocus(false, in: terminal)
                XCTAssertEqual(opened.value as? String ?? "", beforePlainNonWeb)

                // If the host declines the URL, the plain tap falls back to toggling the keyboard.
                launchApp(["--ui-testing-open-url", "--ui-testing-decline-open-url", "--ui-testing-link-fixture"])
                let declinedTerminal = try requireTerminalInteractionTarget()
                waitForOutputLine("alpha beta gamma")
                waitForKeyboardFocus(in: declinedTerminal)
                shortTap(pointerCell(in: declinedTerminal, column: 10, row: 0))
                waitForKeyboardFocus(false, in: declinedTerminal)
            }

            func testTouchTapLeavesWebLinksToHostOverride() throws {
                try checkTapOnWebLinkOpensNothing(["--ui-testing-no-web-links-on-tap"], hook: "tap:declined", keyboardStays: false)
            }

            func testTouchTapLeavesWebLinksToMouseTrackingProgram() throws {
                try checkTapOnWebLinkOpensNothing(["--ui-testing-mouse-capture"], hook: nil, keyboardStays: false)
            }

            func testTouchTapHandledByHostDuringMouseTrackingKeepsKeyboard() throws {
                try checkTapOnWebLinkOpensNothing(
                    ["--ui-testing-mouse-capture", "--ui-testing-host-handles-taps"], hook: "tap:handled", keyboardStays: true,
                )
            }

            func testTouchTapDeclinedByHostDuringMouseTrackingTogglesKeyboard() throws {
                try checkTapOnWebLinkOpensNothing(
                    ["--ui-testing-mouse-capture", "--ui-testing-no-web-links-on-tap"], hook: "tap:declined", keyboardStays: false,
                )
            }

            /// Taps the fixture's http link once. `hook` is what the example app's tap override says of itself.
            private func checkTapOnWebLinkOpensNothing(_ arguments: [String], hook: String?, keyboardStays: Bool) throws {
                launchApp(["--ui-testing-open-url", "--ui-testing-link-fixture"] + arguments)
                let terminal = try requireTerminalInteractionTarget()
                waitForOutputLine("alpha beta gamma")
                waitForKeyboardFocus(in: terminal)
                let opened = app.staticTexts["terminal.openedURL"]
                XCTAssertTrue(opened.waitForExistence(timeout: Self.stepTimeout))

                let link = pointerCell(in: terminal, column: 10, row: 0)
                if isIPad {
                    link.tap()
                } else {
                    link.press(forDuration: 0.01)
                }
                // The hook, the click and the keyboard toggle share one main-thread turn, so once
                // the hook has spoken, a keyboard still up was left alone.
                if let hook {
                    waitFor("the tap hook to say \(hook)", timeout: Self.stepTimeout, read: { terminal.value as? String }) { $0 == hook }
                }
                waitForKeyboardFocus(keyboardStays, in: terminal)
                XCTAssertEqual(opened.value as? String ?? "", "")
            }

            func testInlineTouchMenuOpensLinks() throws {
                launchApp(["--ui-testing-open-url", "--ui-testing-link-fixture"])
                let terminal = try requireTerminalInteractionTarget()
                waitForOutputLine("alpha beta gamma")
                let opened = app.staticTexts["terminal.openedURL"]
                XCTAssertTrue(opened.waitForExistence(timeout: Self.stepTimeout))

                // Long press on a web link selects it and leads the menu with Open Link.
                // Not made again if it arrives as a tap, which opens the link.
                longPress(in: terminal, at: pointerCell(in: terminal, column: 10, row: 0), mayRepeat: false)
                XCTAssertTrue(app.menuItems["Open Link"].waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                XCTAssertTrue(app.menuItems["Copy"].exists)
                app.menuItems["Open Link"].tap()
                waitForOpenedURL("https://example.com/tap", in: opened)
                waitForMenuToClose("Copy")

                // Long press on a non-web OSC 8 link also leads the menu with Open Link.
                longPress(in: terminal, at: pointerCell(in: terminal, column: 4, row: 2), mayRepeat: false)
                XCTAssertTrue(app.menuItems["Open Link"].waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                app.menuItems["Open Link"].tap()
                waitForOpenedURL("mailto:test@example.com", in: opened)

                // Plain text does not offer Open Link.
                longPress(in: terminal, at: pointerCell(in: terminal, column: 2, row: 3))
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                XCTAssertFalse(app.menuItems["Open Link"].exists)
            }

            func testInlineSelectionMenuAndCopy() throws {
                launchApp(["--ui-testing-pasteboard", "--ui-testing-host-menu"])
                let terminal = try requireTerminalInteractionTarget()
                typeTerminalText("clear\n", in: terminal)
                typeTerminalText("echo inline-selection 你好\n", in: terminal)
                waitForOutputLine("inline-selection 你好")
                longPress(in: terminal, at: pointerCell(in: terminal, column: 4))
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                XCTAssertTrue(app.menuItems["Select All"].exists)
                XCTAssertTrue(app.menuItems["Paste"].exists)
                capture("inline-selection-word")
                let endHandle = pointerCell(in: terminal, column: "inline-selection".count, fraction: 0)
                // Finish well beyond the wide glyph: the handle does not
                // follow the finger until iOS lets the touch through. The
                // drag is not made again: the text would not say whether the
                // handle had moved.
                let extended = pointerCell(in: terminal, column: "inline-selection".count + 16)
                dragFinger(from: endHandle, to: extended, thenHoldForDuration: 0, mayRepeat: false)
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                capture("inline-selection-drag")
                app.menuItems["Copy"].tap()
                XCTAssertEqual(copiedSelectionText(in: terminal), "inline-selection 你好")
                // Select again after Copy clears the selection, then expand and Select All.
                longPress(in: terminal, at: pointerCell(in: terminal, column: 4))
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                try assertSuppliedSystemMenuIsVisible()
                XCTAssertTrue(revealNativeMenuItem("Copy").exists)
                XCTAssertTrue(revealNativeMenuItem("Select All").exists)
                capture("inline-selection-selected-expanded")
                revealNativeMenuItem("Select All").tap()
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                capture("inline-selection-all")
                app.menuItems["Copy"].tap()
                XCTAssertTrue((copiedSelectionText(in: terminal) ?? "").contains("inline-selection 你好"))

                let output = app.descendants(matching: .any)["terminal.output"].firstMatch
                let viewport = try XCTUnwrap(output.value as? String)
                let nearestLine = try XCTUnwrap(
                    viewport.components(separatedBy: .newlines)
                        .last { !$0.trimmingCharacters(in: .whitespaces).isEmpty },
                )
                // Select from empty space below the prompt, then copy the nearest text row.
                longPress(in: terminal, at: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.8)))
                XCTAssertTrue(app.menuItems["Select"].waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                XCTAssertTrue(app.menuItems["Select All"].exists)
                XCTAssertTrue(app.menuItems["Paste"].exists)
                capture("inline-selection-menu")
                try assertSuppliedSystemMenuIsVisible()
                XCTAssertTrue(revealNativeMenuItem("Select").exists)
                capture("inline-selection-expanded")
                revealNativeMenuItem("Select").tap()
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                app.menuItems["Copy"].tap()
                let copiedLine = try XCTUnwrap(copiedSelectionText(in: terminal))
                XCTAssertEqual(
                    copiedLine.trimmingCharacters(in: .whitespacesAndNewlines),
                    nearestLine.trimmingCharacters(in: .whitespacesAndNewlines),
                )
            }

            func testInlineMenuHidesUnavailablePasteAndProvidesHostActions() throws {
                launchApp(["--ui-testing-touch-menu"])
                let terminal = try requireTerminalInteractionTarget()
                typeTerminalText("clear\n", in: terminal)
                typeTerminalText("echo inline-selection\n", in: terminal)
                longPress(in: terminal, at: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.8)))
                XCTAssertTrue(app.menuItems["Select"].waitForExistence(timeout: Self.stepTimeout))
                XCTAssertFalse(app.menuItems["Paste"].exists)
                XCTAssertTrue(revealNativeMenuItem("Host Action").waitForExistence(timeout: Self.stepTimeout))
                XCTAssertFalse(nativeMenuItem("Inspect Selection").exists)
                XCTAssertFalse(app.staticTexts["Paste"].exists)
                try assertSuppliedSystemMenuIsVisible()
                revealNativeMenuItem("Host Action").tap()
                XCTAssertEqual(terminal.value as? String, "host:none")
                longPress(in: terminal, at: terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.025)))
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                XCTAssertTrue(app.menuItems["Select All"].exists)
                XCTAssertFalse(app.menuItems["Paste"].exists)
                // A selection menu can page its trailing host items behind
                // UIKit's overflow arrow on a narrow phone.
                XCTAssertTrue(revealNativeMenuItem("Inspect Selection").waitForExistence(timeout: Self.stepTimeout))
                XCTAssertFalse(nativeMenuItem("Host Action").exists)
                try assertSuppliedSystemMenuIsVisible()
                XCTAssertFalse(app.staticTexts["Paste"].exists)
                capture("inline-selection-host-menu")
                revealNativeMenuItem("Inspect Selection").tap()
                XCTAssertTrue((terminal.value as? String ?? "").hasPrefix("host:"))
                XCTAssertNotEqual(terminal.value as? String, "host:none")
            }

            private func assertSuppliedSystemMenuIsVisible() throws {
                let status = app.staticTexts["terminal.systemMenus"]
                let count = try XCTUnwrap(Int(status.value as? String ?? ""))
                log("system-menu-items", status.label)
                // UIKit can supply an empty or deferred AutoFill menu on simulators.
                // Concrete actions must survive both host override paths.
                if count > 0 {
                    XCTAssertTrue(revealNativeMenuItem("AutoFill").waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                } else {
                    let attachment = XCTAttachment(
                        string: "UIKit supplied no concrete AutoFill actions: \(status.label)",
                    )
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }

            private func revealNativeMenuItem(_ title: String) -> XCUIElement {
                // UIKit uses an expanded menu on newer systems and pages on
                // older ones. Navigate its controls instead of assuming a layout.
                for direction in [["Next Page", "Forward"], ["Back"]] {
                    for _ in 0 ..< 4 {
                        let item = nativeMenuItem(title)
                        if item.exists, item.isHittable {
                            return item
                        }
                        guard let next = direction.map({ app.buttons[$0] })
                            .first(where: { $0.exists && $0.isHittable && $0.isEnabled })
                        else { break }
                        next.tap()
                    }
                }
                return nativeMenuItem(title)
            }

            func testInlineDoubleTripleTapAndSelectionDismissal() throws {
                launchApp()
                let terminal = try requireTerminalInteractionTarget()
                typeTerminalText("clear\n" + String(repeating: "echo alpha beta\n", count: 25), in: terminal)
                let wordPoint = pointerCell(in: terminal, column: 1)
                wordPoint.doubleTap()
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                app.menuItems["Copy"].tap()
                let word = try XCTUnwrap(copiedSelectionText(in: terminal))
                XCTAssertFalse(word.contains(" "), word)
                XCTAssertFalse(word.contains("\n"), word)
                terminal.tap(withNumberOfTaps: 3, numberOfTouches: 1)
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                capture("inline-selection-row")
                app.menuItems["Copy"].tap()
                let row = try XCTUnwrap(copiedSelectionText(in: terminal))
                XCTAssertTrue(row.contains("alpha beta"), row)
                wordPoint.doubleTap()
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.9)).tap()
                waitForMenuToClose("Copy")
                waitForKeyboardFocus(in: terminal)
            }

            func testInlineSelectionScrollsAtBothEdgesAndCopiesHistory() throws {
                // The app writes the 45 commands itself: XCTest types a string
                // this long key by key whenever the keyboard is down, slower
                // than the test waits, and returns before it has all arrived.
                launchApp(["--ui-testing-history-fixture"])
                let terminal = try requireTerminalInteractionTarget()
                waitForOutputLine("history-044 left middle right")
                // The keyboard on its way up moves the rows under a finger.
                waitForKeyboardFocus(in: terminal, timeout: Self.launchTimeout)
                let output = app.descendants(matching: .any)["terminal.output"].firstMatch
                func rows(in text: String) -> [Int] {
                    text.components(separatedBy: "history-").dropFirst().compactMap { Int($0.prefix(3)) }
                }
                func viewport() -> String {
                    output.value as? String ?? ""
                }
                func firstRow() throws -> Int {
                    try XCTUnwrap(rows(in: viewport()).min())
                }
                func dragSelection(to edge: Double) {
                    let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
                    let end = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: edge))
                    makeDrag { start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 2) }
                    XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                }
                let live = try XCTUnwrap(output.value as? String)
                let liveFirst = try XCTUnwrap(rows(in: live).min())

                // Past the top edge: the viewport scrolls into history, and the
                // copy carries rows from above the live screen.
                terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).doubleTap()
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                dragSelection(to: 0.003)
                XCTAssertLessThan(try firstRow(), liveFirst, viewport())
                capture("inline-scroll-top")
                app.menuItems["Copy"].tap()
                let copiedTop = try XCTUnwrap(copiedSelectionText(in: terminal))
                XCTAssertLessThan(try XCTUnwrap(rows(in: copiedTop).min()), liveFirst, copiedTop)
                // The selection that scrolled the viewport is gone, so the
                // viewport is back where the selection began: the live rows.
                waitForViewport("viewport back at the live rows") {
                    rows(in: $0).min() == liveFirst
                }

                // Past the bottom edge: scrolled into history again, the same
                // selection dragged down scrolls back toward the live rows.
                terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).doubleTap()
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout))
                dragSelection(to: 0.003)
                let history = try XCTUnwrap(output.value as? String)
                let historyFirst = try XCTUnwrap(rows(in: history).min())
                XCTAssertLessThan(historyFirst, liveFirst, history)
                dragSelection(to: 0.997)
                XCTAssertGreaterThan(try firstRow(), historyFirst, viewport())
                capture("inline-scroll-bottom")
                app.menuItems["Copy"].tap()
                let copiedBottom = try XCTUnwrap(copiedSelectionText(in: terminal))
                XCTAssertGreaterThan(
                    try XCTUnwrap(rows(in: copiedBottom).max()),
                    try XCTUnwrap(rows(in: history).max()),
                    copiedBottom,
                )
            }

            private func nativeMenuItem(_ title: String) -> XCUIElement {
                let compact = app.menuItems[title]
                return compact.exists ? compact : app.buttons[title]
            }

        #endif

        /// Hardware Control chords reach the surface, Shift included. The
        /// text input system takes a plain Ctrl+letter before `pressesBegan`
        /// (hence the Control key commands), and Cocoa's key bindings, which
        /// Mac Catalyst runs, give Ctrl+Shift+A, E and V selection commands
        /// of their own. `terminal.keyLog` lists what the view sent to the
        /// surface; the encoding after that is Ghostty's.
        func testHardwareControlChordsReachTheTerminal() throws {
            let terminal = try requireTerminalInteractionTarget()
            typeTerminalText("clear\n", in: terminal)
            let log = app.descendants(matching: .any)["terminal.keyLog"].firstMatch
            XCTAssertTrue(log.waitForExistence(timeout: Self.stepTimeout))

            // Cocoa binds Ctrl+Shift+A, B, E, F, N, P and V; Ctrl+Shift+Q is
            // a letter it leaves alone.
            var chords: [(key: String, flags: XCUIElement.KeyModifierFlags, sent: String)] = [
                ("a", .control, "keycode=0 mods=0x2 "),
                ("a", [.control, .shift], "keycode=0 mods=0x3 "),
                ("b", [.control, .shift], "keycode=11 mods=0x3 "),
                ("e", [.control, .shift], "keycode=14 mods=0x3 "),
                ("f", [.control, .shift], "keycode=3 mods=0x3 "),
                ("n", [.control, .shift], "keycode=45 mods=0x3 "),
                ("p", [.control, .shift], "keycode=35 mods=0x3 "),
                ("v", [.control, .shift], "keycode=9 mods=0x3 "),
                ("q", [.control, .shift], "keycode=12 mods=0x3 "),
                ("'", .control, "keycode=39 mods=0x2 "),
                ("'", [.control, .shift], "keycode=39 mods=0x3 "),
                ("/", .control, "keycode=44 mods=0x2 "),
            ]
            #if targetEnvironment(macCatalyst)
                // On the iPhone simulator Ctrl+Backspace reaches neither
                // `pressesBegan` nor its key command: the text input system
                // keeps it there, and that is not understood yet.
                chords.append((XCUIKeyboardKey.delete.rawValue, .control, "keycode=51 mods=0x2 "))
            #else
                // On a Mac, Ctrl+arrows belong to Mission Control, and
                // Ctrl+Tab never reached the view on the Catalyst runner,
                // even registered as a key command with priority over the
                // system's behavior: something above the view keeps it.
                chords += [
                    (XCUIKeyboardKey.tab.rawValue, .control, "keycode=48 mods=0x2 "),
                    (XCUIKeyboardKey.leftArrow.rawValue, .control, "keycode=123 mods=0x2 "),
                    (XCUIKeyboardKey.rightArrow.rawValue, .control, "keycode=124 mods=0x2 "),
                    (XCUIKeyboardKey.upArrow.rawValue, .control, "keycode=126 mods=0x2 "),
                    (XCUIKeyboardKey.leftArrow.rawValue, [.control, .shift], "keycode=123 mods=0x3 "),
                ]
            #endif
            var missing: [String] = []
            // For all of them, so that the list of missing ones is out before
            // the 300 s a test gets: the slowest run to pass took 58 s here.
            let deadline = Date().addingTimeInterval(140)
            for chord in chords {
                let name = "\(chord.flags.rawValue)+\(chord.key)"
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else {
                    missing.append("\(name) (no time left to press it)")
                    continue
                }
                app.typeKey(chord.key, modifierFlags: chord.flags)
                let arrived = waitFor(
                    "the chord \(name)", timeout: min(left, Self.stepTimeout), failing: false, read: { log.value as? String },
                    until: { $0.contains(chord.sent) },
                )
                if arrived == nil {
                    missing.append(name)
                }
            }
            print("chords missing: \(missing)")
            capture("hardware-control-chords")
            XCTAssertEqual(missing, [], "\(log.value as? String ?? "")")
        }

        func testTerminalUserOperations() throws {
            let terminal = try requireTerminalInteractionTarget()

            capture("01-launch")
            typeTerminalText("uname\n", in: terminal)
            let expectedReturnOutput = "Darwin ghostty-sandbox host-managed"
            let viewport = try XCTUnwrap(waitForViewport("uname output") { $0.contains(expectedReturnOutput) })
            XCTAssertEqual(viewport.nonOverlappingCount(of: expectedReturnOutput), 1)
            capture("02-single-line-input")

            typeTerminalText("echo first line\n", in: terminal)
            typeTerminalText("echo second line\n", in: terminal)
            capture("03-multiple-lines")

            typeTerminalText("中文键盘测试，标点和全角字符。\n", in: terminal)
            capture("04-chinese-input")

            typeTerminalText("日本語キーボードテスト、かなと漢字。\n", in: terminal)
            capture("05-japanese-input")

            typeTerminalText("Mixed input: English 中文 日本語 123\n", in: terminal)
            capture("06-multilingual-input")

            toggleKeyboard(in: terminal, to: false)
            capture("07-tap-dismiss-keyboard")
            toggleKeyboard(in: terminal, to: true)
            capture("08-tap-refocus")

            typeTerminalText("help\n", in: terminal)
            capture("09-help-output")

            makeDrag { terminal.swipeUp() }
            capture("10-swipe-up")
            makeDrag { terminal.swipeDown() }
            capture("11-swipe-down")

            #if targetEnvironment(macCatalyst)
                app.typeKey("=", modifierFlags: .command)
            #else
                makeDrag { terminal.pinch(withScale: 1.25, velocity: 1.0) }
            #endif
            capture("12-zoom-in")
            // Use the keyboard zoom-out path on iOS because XCTest's second
            // pinch in one test session can report an invalid coordinate.
            app.typeKey("-", modifierFlags: .command)
            capture("13-zoom-out")

            typeTerminalText("clear\n", in: terminal)
            capture("14-clear-command")

            let pointerSelectionCommand: String
            #if targetEnvironment(macCatalyst)
                pointerSelectionCommand = "echo \(catalystPointerSelectionPrefix)\(expectedPointerSelection)\n"
            #else
                pointerSelectionCommand = isIPad
                    ? "echo \(iPadPointerSelectionPrefix)\(expectedPointerSelection)\n"
                    : "echo \(expectedPointerSelection)\n"
            #endif
            typeTerminalText(pointerSelectionCommand, in: terminal)
            #if targetEnvironment(macCatalyst)
                dragPointerSelection(in: terminal)
                capture("15-pointer-selection-catalyst")
                openCopyMenuAndCopySelection(in: terminal, screenshotName: "16-pointer-copy-menu-catalyst")
                longPressTerminal(in: terminal)
                capture("17-long-press-catalyst")
            #else
                if isIPad {
                    longPressTerminal(in: terminal, offset: CGVector(dx: 0.35, dy: 0.18))
                    if app.launchArguments.contains("--no-inline-selection") {
                        XCTAssertFalse(app.menuItems["Select"].waitForExistence(timeout: 1))
                    } else {
                        XCTAssertTrue(app.menuItems["Select"].waitForExistence(timeout: Self.stepTimeout))
                        tapTerminal(in: terminal)
                        waitForMenuToClose("Select")
                    }

                    dismissTerminalKeyboard(in: terminal)
                    capture("16-ipad-keyboard-hidden-before-pointer")
                    let rightClick = dragIPadPointerSelection(in: terminal)
                    capture("17-ipad-pointer-selection")
                    openCopyMenuAndCopySelection(
                        in: terminal,
                        screenshotName: "18-ipad-pointer-copy-menu",
                        rightClickCoordinate: rightClick,
                    )
                } else {
                    longPressTerminal(in: terminal, offset: CGVector(dx: 0.35, dy: 0.18))
                    if app.launchArguments.contains("--no-inline-selection") {
                        XCTAssertFalse(app.menuItems["Select"].waitForExistence(timeout: 1))
                    } else {
                        XCTAssertTrue(app.menuItems["Select"].waitForExistence(timeout: Self.stepTimeout))
                    }
                    capture("15-long-press-selection")
                }
            #endif

            #if !targetEnvironment(macCatalyst)
                if isIPad {
                    // The pointer raised the keyboard again: a tap here would
                    // send it off, and the accessory bar with it.
                    tapAccessoryButton("Tab", in: terminal, sends: "keycode=48 ", screenshotName: "19-accessory-tab")
                    tapAccessoryButton("Escape", in: terminal, sends: "keycode=53 ", screenshotName: "20-accessory-esc")
                    tapAccessoryButton("Right Arrow", in: terminal, sends: "keycode=124 ", screenshotName: "21-accessory-right")
                }
            #endif

            #if targetEnvironment(macCatalyst)
                openThemeMenuAndSelectPopularTheme()
                capture("22-theme-menu-selection")
            #else
                if isIPad {
                    openThemeMenuAndSelectPopularTheme()
                    capture("22-theme-menu-selection")
                }
            #endif
        }

        private func installSystemAlertHandler() {
            addUIInterruptionMonitor(withDescription: "System alert") { alert in
                guard alert.elementType == .alert || alert.elementType == .sheet else { return false }
                let preferredButtons = [
                    "OK", "Ok", "好", "确定", "允许", "Allow", "继续", "Continue",
                    "关闭", "Close", "Dismiss",
                ]
                for title in preferredButtons {
                    let button = alert.buttons[title].firstMatch
                    if button.exists {
                        self.activateInterruptionButton(button)
                        return true
                    }
                }

                return false
            }
        }

        private func activateInterruptionButton(_ button: XCUIElement) {
            #if targetEnvironment(macCatalyst)
                button.click()
            #else
                button.tap()
            #endif
        }

        private func requireTerminalInteractionTarget() throws -> XCUIElement {
            let terminal = app.descendants(matching: .any)["terminal.surface"].firstMatch
            XCTAssertTrue(terminal.waitForExistence(timeout: Self.launchTimeout))
            waitFor("a terminal to tap", timeout: Self.launchTimeout, read: { terminal.isHittable }) { $0 }
            return terminal
        }

        private func tapTerminal(in element: XCUIElement) {
            let coordinate = element.coordinate(withNormalizedOffset: terminalInteractionOffset)
            #if targetEnvironment(macCatalyst)
                coordinate.click()
            #else
                if isIPad {
                    coordinate.tap()
                } else {
                    coordinate.press(forDuration: 0.01)
                }
            #endif
        }

        private func typeTerminalText(_ text: String, in element: XCUIElement) {
            #if targetEnvironment(macCatalyst)
                element.coordinate(withNormalizedOffset: terminalInteractionOffset).click()
                app.typeText(text)
            #else
                // No tap to bring the keyboard up: the terminal has it unless
                // a test took it away, and a tap on a keyboard that is only
                // late sends it off again.
                waitForKeyboardFocus(in: element, timeout: Self.launchTimeout)
                element.typeText(text)
            #endif
        }

        /// Taps the terminal and waits for the keyboard the tap toggles; a
        /// tap before that is done does not toggle it back. A click on the
        /// Mac toggles nothing.
        private func toggleKeyboard(in terminal: XCUIElement, to shown: Bool) {
            tapTerminal(in: terminal)
            #if !targetEnvironment(macCatalyst)
                waitForKeyboardFocus(shown, in: terminal)
            #endif
        }

        #if !targetEnvironment(macCatalyst)
            /// What the app's `terminal.focus` element says about taking keys.
            private struct TerminalFocus: Decodable {
                var isActive: Bool
                var isFocused: Bool
                /// `shown` (the input accessory bar alone counts), `hidden`,
                /// or `moving` between the two.
                var keyboard: String
                /// How often the scene has become active.
                var activations: Int
            }

            private func terminalFocus() throws -> TerminalFocus? {
                // `snapshot()` throws while the app is away, where `value` would
                // fail the test. It cuts off after 512 characters; this has under 100.
                let value = try app.staticTexts["terminal.focus"].snapshot().value as? String
                return try value.map { try JSONDecoder().decode(TerminalFocus.self, from: Data($0.utf8)) }
            }

            private func waitForSettledKeyboard() -> TerminalFocus? {
                waitFor("a keyboard at rest", timeout: Self.launchTimeout, read: terminalFocus) {
                    $0.isActive && $0.keyboard == ($0.isFocused ? "shown" : "hidden")
                }
            }

            /// Waits for the terminal to have the keyboard, or to have given
            /// it up, its animation included.
            private func waitForKeyboardFocus(
                _ focused: Bool = true,
                in element: XCUIElement,
                timeout: TimeInterval = stepTimeout,
                file: StaticString = #filePath,
                line: UInt = #line,
            ) {
                waitFor("the keyboard \(focused ? "up" : "away")", timeout: timeout, file: file, line: line, read: terminalFocus) {
                    $0.isActive && $0.isFocused == focused && $0.keyboard == (focused ? "shown" : "hidden")
                }
                waitFor(
                    "hasKeyboardFocus == \(focused)", timeout: timeout, file: file, line: line,
                    read: { element.value(forKey: "hasKeyboardFocus") as? Bool },
                    until: { $0 == focused },
                )
            }

            private func waitForMenuToClose(_ item: String) {
                waitFor("the menu with \(item) closed", timeout: Self.menuCloseTimeout, read: { app.menuItems[item].exists }) { !$0 }
            }

            private func waitForOpenedURL(_ url: String, in opened: XCUIElement) {
                waitFor("\(url) opened", timeout: Self.stepTimeout, read: { opened.value as? String }) { $0.contains(url) }
            }
        #endif

        private func longPressTerminal(in element: XCUIElement, offset: CGVector? = nil) {
            longPress(in: element, at: element.coordinate(withNormalizedOffset: offset ?? terminalInteractionOffset))
        }

        #if targetEnvironment(macCatalyst)
            private func dragPointerSelection(in element: XCUIElement) {
                let start = pointerCell(in: element, column: catalystPointerSelectionPrefix.count, fraction: 0)
                let end = pointerCell(in: element, column: catalystPointerSelectionPrefix.count + expectedPointerSelection.count + 1)
                // A mouse drag, not `press(...thenDragTo:)`: see `dragWindowLeftEdge`.
                start.click(forDuration: 0.3, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            }
        #else
            private var isIPad: Bool {
                UIDevice.current.userInterfaceIdiom == .pad
            }

            /// Returns the right-click coordinate for the follow-up copy menu.
            ///
            /// The drag's own click makes the terminal first responder, which
            /// summons the software keyboard and shrinks the terminal mid-drag.
            /// A normalized offset resolved *after* that (the right click) would
            /// use the post-keyboard frame and land on a different row than the
            /// selection. Snapshot the frame once and convert every point to a
            /// screen-absolute coordinate so all events target the same spot —
            /// the text itself does not move when the view shrinks.
            private func dragIPadPointerSelection(in element: XCUIElement) -> XCUICoordinate {
                let start = pointerCell(in: element, column: iPadPointerSelectionPrefix.count, fraction: 0.25)
                // Finish in the empty cells after the text so pointer interpolation
                // cannot stop just before the last character.
                let end = pointerCell(in: element, column: iPadPointerSelectionPrefix.count + expectedPointerSelection.count + 1)
                let rightClick = pointerCell(in: element, column: iPadPointerSelectionPrefix.count + expectedPointerSelection.count / 2)
                makeDrag { start.click(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2) }
                return rightClick
            }

            /// The software keyboard's keys, for tests that tap them. On an
            /// iPad the simulator can start with only the accessory bar up, as
            /// if a hardware keyboard were attached, until XCTest first types;
            /// a tap cannot fix that, since it toggles the focused terminal's
            /// keyboard away. So: a typed space and its deletion, which leave
            /// the shell line unchanged. That typing can replace the
            /// pasteboard, so call this before a copy, never between a copy
            /// and its paste.
            private func requireSoftwareKeyboard(in terminal: XCUIElement) {
                waitForKeyboardFocus(in: terminal, timeout: Self.launchTimeout)
                let key = app.keys["c"]
                if waitFor("software keys", timeout: 4, failing: false, read: { key.isHittable }, until: { $0 }) != nil {
                    return
                }
                typeTerminalText(" " + XCUIKeyboardKey.delete.rawValue, in: terminal)
                waitFor("software keys", timeout: Self.stepTimeout, read: { key.isHittable }) { $0 }
            }

            private func tapSoftwareKeys(_ text: String) {
                for character in text {
                    let key = String(character)
                    // iPad's full keyboard labels Space with a literal space.
                    let element = key == " " && app.keys["space"].exists ? app.keys["space"] : app.keys[key]
                    XCTAssertTrue(element.waitForExistence(timeout: Self.stepTimeout))
                    element.tap()
                }
            }

            /// Sends the keyboard away. After a hardware key it can be folded
            /// to its accessory bar, and a tap sends that off as well.
            private func dismissTerminalKeyboard(in element: XCUIElement) {
                guard waitForSettledKeyboard()?.isFocused == true else {
                    print("keyboard-skip: the terminal has no keyboard to send away")
                    return
                }
                toggleKeyboard(in: element, to: false)
            }
        #endif

        #if !targetEnvironment(macCatalyst)
            /// `TerminalSurfaceOptions.scrollBehavior`, under a finger. A
            /// drag is held at its end, so nothing decelerates.
            func testFingerScrollSettlesOnARowByDefault() throws {
                let rows = try scrolledRows(launching: [], dragging: [5.5])
                XCTAssertGreaterThan(rows, 0.5)
                XCTAssertEqual(rows, rows.rounded(), accuracy: 0.05, "rested between rows")
                capture("scroll-settles-on-row")
            }

            func testFingerScrollRestsWhereItIsLeft() throws {
                // The drags set up the premise, a viewport left well between
                // two rows; the test is that it stays there. Each aims at the
                // middle of a row, given what the one before it fell short of
                // the finger's travel. A loaded runner can deliver a drag late
                // enough to glide, so more are made until one rests there. A
                // viewport that settles never does, and fails the premise.
                let rows = try scrolledRows(
                    launching: ["--ui-testing-scroll-anywhere"], dragging: [5.5, nil],
                    until: { (0.2 ... 0.8).contains($0 - $0.rounded(.down)) },
                )
                let part = rows - rows.rounded(.down)
                XCTAssertTrue((0.2 ... 0.8).contains(part), "\(rows) rows: came to rest on a row")
                let later = try scrollOffset()
                Thread.sleep(forTimeInterval: 1)
                XCTAssertEqual(try scrollOffset(), later, accuracy: 0.5, "moved after the finger left")
                capture("scroll-rests-anywhere")
            }

            /// The scroll view takes no drag here, and its offset follows
            /// the engine only at rest, so the scroll is read off the text:
            /// the finger moved the viewport, by whole rows. That no
            /// precision scroll leaves a fraction is
            /// `AppTerminalViewScrollBehaviorTests`' to check.
            func testFingerScrollMovesARowAtATime() throws {
                launchApp(["--ui-testing-history-fixture", "--ui-testing-scroll-rows"])
                let terminal = try requireTerminalInteractionTarget()
                waitForOutputLine("history-044 left middle right")
                // The keyboard on its way up moves the rows under a finger.
                waitForKeyboardFocus(in: terminal, timeout: Self.launchTimeout)
                let before = viewportText().components(separatedBy: "\n")
                let numbers = (app.staticTexts["terminal.grid"].value as? String ?? "")
                    .split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
                let cell = try XCTUnwrap(numbers.count == 3 ? numbers[1] : nil)
                let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                dragFinger(from: start, to: start.withOffset(CGVector(dx: 0, dy: 5.5 * cell)))
                let after = try XCTUnwrap(waitForViewport("the viewport moved into the scrollback") {
                    $0.components(separatedBy: "\n").firstIndex(of: before[0]).map { $0 > 0 } ?? false
                }).components(separatedBy: "\n")
                let rows = try XCTUnwrap(after.firstIndex(of: before[0]))
                XCTAssertEqual(Array(after[rows...]), Array(before.prefix(after.count - rows)))
                capture("scroll-row-at-a-time")
            }

            /// Resting anywhere with most of the engine's first row scrolled
            /// off, a double tap settles on to the next row before it
            /// selects, and the word it selects is still the one drawn under
            /// the finger: the tap moves with the picture, and its row is
            /// counted from where the settle left the viewport, not from the
            /// scrollbar report, which arrives a frame later.
            func testInlineDoubleTapRestingAnywhereSelectsTheWordDrawnThere() throws {
                let word = try restingAnywhereOutputNumber(atRowFraction: 0.5)
                word.point.doubleTap()
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                app.menuItems["Copy"].tap()
                let copied = try XCTUnwrap(copiedSelectionText(in: word.terminal))
                XCTAssertTrue(copied.contains(word.digits), "selected \(copied), drawn there: \(word.line)")
            }

            /// The same through a long press, low in the row: its settle
            /// moves the picture up under a point that stays where the
            /// finger was, unless it is moved with it.
            func testInlineLongPressRestingAnywhereSelectsTheWordDrawnThere() throws {
                let word = try restingAnywhereOutputNumber(atRowFraction: 0.85)
                // Not made again if it arrives as a tap: the keyboard it toggles
                // takes the rest between two rows away, and the point with it.
                longPress(in: word.terminal, at: word.point, mayRepeat: false)
                XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: Self.stepTimeout), app.debugDescription)
                app.menuItems["Copy"].tap()
                let copied = try XCTUnwrap(copiedSelectionText(in: word.terminal))
                XCTAssertTrue(copied.contains(word.digits), "selected \(copied), drawn there: \(word.line)")
            }

            /// Rests the viewport anywhere, 3.25 rows into the scrollback, so
            /// three quarters of the engine's first row is scrolled off (the
            /// example app sets the scroll view's offset: a synthesized drag
            /// lands anywhere within half a row), and finds a command's
            /// output near the top (`history-NNN left middle right`): the
            /// point over its number, at `fraction` of the height its row is
            /// drawn at. The rows above and below are prompts,
            /// `sandbox@ghostty % echo …`, with no digits in that column.
            private func restingAnywhereOutputNumber(
                atRowFraction fraction: Double,
            ) throws -> (point: XCUICoordinate, digits: String, line: String, terminal: XCUIElement) {
                launchApp([
                    "--ui-testing-history-fixture", "--ui-testing-scroll-anywhere", "--ui-testing-rest-rows=3.25",
                ])
                let terminal = try requireTerminalInteractionTarget()
                waitForKeyboardFocus(in: terminal, timeout: Self.launchTimeout)
                let scroll = app.staticTexts["terminal.scroll"]
                XCTAssertTrue(scroll.waitForExistence(timeout: Self.stepTimeout))
                waitFor("the viewport rested 3.25 rows back", timeout: Self.launchTimeout, read: { scroll.label }) {
                    $0 == "Terminal Scroll Rested"
                }
                let hidden = 0.75
                let lines = viewportText().components(separatedBy: "\n")
                let index = try XCTUnwrap(lines.indices.dropFirst(3).first { lines[$0].hasPrefix("history-") })
                let line = lines[index]
                let digits = String(line.dropFirst(8).prefix(3))
                let column = 9
                let numbers = (app.staticTexts["terminal.grid"].value as? String ?? "")
                    .split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
                let grid = try XCTUnwrap(numbers.count == 3 ? numbers : nil, "no cell geometry")
                let frame = terminal.frame
                let rows = try scrollOffset() / grid[1]
                XCTAssertEqual(
                    rows - rows.rounded(.down), hidden, accuracy: 0.1, "the viewport is not where the fixture rested it",
                )
                let point = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                    dx: frame.minX + grid[2] + (Double(column) + 0.5) * grid[0],
                    dy: frame.minY + grid[2] + (Double(index) + fraction - hidden) * grid[1],
                ))
                return (point, digits, line, terminal)
            }

            private func scrollOffset() throws -> Double {
                let element = app.staticTexts["terminal.scroll"]
                XCTAssertTrue(element.waitForExistence(timeout: Self.stepTimeout))
                return try XCTUnwrap(Double(element.value as? String ?? ""))
            }

            /// Rows the viewport went into the scrollback, after the drags
            /// and a rest. A `nil` drag is as long as it takes to end half
            /// a row past a row, given what the drag before it lost; while
            /// `until` refuses where the last one came to rest, up to five
            /// more are made.
            private func scrolledRows(
                launching arguments: [String],
                dragging drags: [Double?],
                until accepted: (Double) -> Bool = { _ in true },
            ) throws -> Double {
                launchApp(["--ui-testing-history-fixture"] + arguments)
                let terminal = try requireTerminalInteractionTarget()
                waitForOutputLine("history-044 left middle right")
                // The keyboard on its way up moves the rows under a finger.
                waitForKeyboardFocus(in: terminal, timeout: Self.launchTimeout)
                let geometry = app.staticTexts["terminal.grid"]
                XCTAssertTrue(geometry.waitForExistence(timeout: Self.stepTimeout))
                let numbers = (geometry.value as? String ?? "")
                    .split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
                let cell = try XCTUnwrap(numbers.count == 3 ? numbers[1] : nil)
                let bottom = try scrollOffset()

                var lost = 0.0
                var drags = drags
                var retries = 5
                while !drags.isEmpty {
                    let drag = drags.removeFirst()
                    let gone = (bottom - (try scrollOffset())) / cell
                    let wanted = drag ?? (4.5 - (gone - gone.rounded(.down)) + lost)
                    let start = terminal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                    dragFinger(from: start, to: start.withOffset(CGVector(dx: 0, dy: wanted * cell)))
                    let rested = (bottom - (try restingScrollOffset())) / cell
                    // A glide is no measure of what a held drag falls short.
                    if abs(rested - gone - wanted) < 1 {
                        lost = wanted - (rested - gone)
                    }
                    if drags.isEmpty, retries > 0, !accepted(rested) {
                        retries -= 1
                        drags.append(nil)
                    }
                }
                Thread.sleep(forTimeInterval: 1.2)
                return (bottom - (try scrollOffset())) / cell
            }

            /// The scroll view's offset once it has held still for half a
            /// second, or after five.
            private func restingScrollOffset() throws -> Double {
                var offset = try scrollOffset()
                var stillSince = Date()
                let deadline = Date().addingTimeInterval(5)
                while Date().timeIntervalSince(stillSince) < 0.5, Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.1)
                    let now = try scrollOffset()
                    if abs(now - offset) > 0.01 {
                        offset = now
                        stillSince = Date()
                    }
                }
                return offset
            }
        #endif

        // MARK: - Delivery

        /// Presses for as long as the terminal's long press takes, and makes sure that the app got it.
        ///
        /// A loaded simulator can hand a press of 1.2 s to the app as a tap. Only the app's own record of the touch says
        /// so (`terminal.touches`), never what the terminal made of it: a terminal that takes a long press for a tap has
        /// to fail the test. A press the app got is not made again, whatever comes of it.
        ///
        /// The terminal's recognizer goes by when touches arrive, and so does this. Should the library go by the times the
        /// touches carry (`UITouch.timestamp`), this has to change with it, or it presses again after one that worked.
        ///
        /// `point` is asked for again with every press, once the keyboard is back where the tap found it.
        private func longPress(
            in terminal: XCUIElement,
            at point: @autoclosure () -> XCUICoordinate,
            mayRepeat: Bool = true,
        ) {
            #if targetEnvironment(macCatalyst)
                point().press(forDuration: Self.longPressDuration)
            #else
                let isFocused = (try? terminalFocus())?.isFocused ?? true
                let height = terminal.frame.height
                for tries in 1 ... Self.deliveryTries {
                    let coordinate = point()
                    let touch = deliver("long press") { coordinate.press(forDuration: Self.longPressDuration) }
                    logDelivery(of: "long-press", attempt: tries)
                    guard isUndelivered("long press", touch, lasting: \.held, atLeast: Self.longPressRecognition) else {
                        return
                    }
                    guard mayRepeat, tries < Self.deliveryTries else {
                        return failUndelivered("long press")
                    }
                    undoTap(in: terminal, isFocused: isFocused, height: height)
                }
            #endif
        }

        #if !targetEnvironment(macCatalyst)
            /// A touch as the app got it: `terminal.touches`, by the time the app's window had each event.
            private struct DeliveredTouch: Decodable {
                var number: Int
                var type: Int
                var down: Date
                /// How long the app's main thread had been blocked when the touch came down.
                var blocked: Double
                /// The longest block between down and the lift: from when, in seconds since down, and for how long.
                var longestBlock: [Double]?
                /// `lifted` or `cancelled`; nil while the finger is down.
                var end: String?
                /// Down, each move and the lift: seconds since down, x, y.
                var points: [[Double]]

                var duration: Double {
                    points.last?[0] ?? 0
                }

                var travel: Double {
                    points.last.map(distance(to:)) ?? 0
                }

                /// How long the finger stayed within the 10 points that a long press may move.
                var held: Double {
                    points.first { distance(to: $0) > 10 }?[0] ?? duration
                }

                var trace: String {
                    let path = points.map { String(format: "%.3f (%.1f, %.1f)", $0[0], $0[1], $0[2]) }
                    return "touch \(number), type \(type), \(end ?? "still down"), \(blocks): \(path.joined(separator: " "))"
                }

                /// What kept the app's main thread from the touch, the thing to look at when a gesture did nothing.
                var blocks: String {
                    let before = String(format: "main thread blocked for %.3f s before it", blocked)
                    guard end != nil else { return before }
                    guard let longestBlock else { return "\(before) and never for 0.05 s during it" }
                    return before + String(
                        format: " and for %.3f s during it, from %+.3f s at %@", longestBlock[1], longestBlock[0],
                        MobileGhosttyAppUITests.clock.string(from: down.addingTimeInterval(longestBlock[0])),
                    )
                }

                private func distance(to point: [Double]) -> Double {
                    hypot(point[1] - points[0][1], point[2] - points[0][2])
                }
            }

            private struct Gesture: CustomStringConvertible {
                var name: String
                /// How long SpringBoard kept it waiting; nil when it was not asked.
                var wait: TimeInterval?
                var start: Date
                var end: Date
                var touch: DeliveredTouch?

                var description: String {
                    let clock = MobileGhosttyAppUITests.clock
                    let waited = wait.map { String(format: " after %.1f s of waiting for SpringBoard", $0) } ?? ""
                    let made = "\(name) \(clock.string(from: start)) to \(clock.string(from: end))\(waited)"
                    guard let touch else { return "\(made), no touch in the app" }
                    return made + String(
                        format: ", in the app \(touch.end ?? "not lifted"), down at %@ for %.3f s, held for %.3f s, %d moves, %.1f pt, %@",
                        clock.string(from: touch.down), touch.duration, touch.held, max(0, touch.points.count - 2),
                        touch.travel, touch.blocks,
                    )
                }
            }

            /// `minimumPressDuration` of the terminal's long press.
            private static let longPressRecognition: TimeInterval = 0.7

            /// How long iOS holds an app's gestures back at most. A drag that is over by then never reaches the terminal.
            private static let gestureHold: TimeInterval = 0.75

            /// How far the end of a drag may be from where it was sent, in points.
            private static let travelTolerance = 5.0

            /// How often a gesture is made that the simulator does not deliver.
            private static let deliveryTries = 3

            /// The drags and long presses of the test so far.
            private var gestures: [Gesture] = []

            private func deliveredTouches() throws -> [DeliveredTouch]? {
                let log = app.staticTexts["terminal.touches"]
                guard log.exists, let value = log.value as? String else { return nil }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .secondsSince1970
                return try decoder.decode([DeliveredTouch].self, from: Data(value.utf8))
            }

            /// Makes a gesture and waits for its touch in the app, until it lifts; nil when none got there.
            @discardableResult
            private func deliver(_ name: String, after wait: TimeInterval? = nil, _ gesture: () -> Void) -> DeliveredTouch? {
                let earlier = waitFor("the app's record of touches", timeout: Self.stepTimeout, read: deliveredTouches) { _ in true }
                let last = earlier?.last?.number ?? 0
                let start = Date()
                gesture()
                let end = Date()
                let touches = waitFor("a touch in the app", timeout: Self.stepTimeout, failing: false, read: deliveredTouches) {
                    let new = $0.filter { $0.number > last }
                    return !new.isEmpty && new.allSatisfy { $0.end != nil }
                }
                // Without a lift in time, what there is of it.
                let touch = (touches ?? (try? deliveredTouches()) ?? []).last { $0.number > last }
                gestures.append(Gesture(name: name, wait: wait, start: start, end: end, touch: touch))
                return touch
            }

            /// One line for every long press and slow drag, passed or not, to find in a run's log how often the app's main
            /// thread stands still, and when. Blocks under 0.05 s count as none.
            private func logDelivery(of kind: String, attempt: Int) {
                guard let touch = gestures.last?.touch else {
                    return print("gesture-delivery: \(kind) attempt=\(attempt) touch=none")
                }
                let block = touch.longestBlock.map { String(format: "%.3f from=%+.3f", $0[1], $0[0]) } ?? "none"
                print(String(
                    format: "gesture-delivery: %@ attempt=%d lasted=%.3f blocked-before=%.3f longest-block=%@",
                    kind, attempt, touch.duration, touch.blocked, block,
                ))
            }

            /// Whether the simulator cut the gesture short on its way to the app, the one reason to make it again.
            ///
            /// Two other cases are not made again: when nothing got to the app, or no lift, since it may still be on its way,
            /// and when the app's own main thread kept the touch waiting, which is no fault of the simulator. The first
            /// fails the test here, and so does the second unless `failsWhenBlocked` is off.
            private func isUndelivered(
                _ name: String,
                _ touch: DeliveredTouch?,
                lasting time: KeyPath<DeliveredTouch, Double>,
                atLeast needed: TimeInterval,
                isWhole: Bool = true,
                failsWhenBlocked: Bool = true,
            ) -> Bool {
                guard let touch else {
                    XCTFail("The simulator did not deliver the \(name): no touch got to the app in \(Int(Self.stepTimeout)) s")
                    return false
                }
                guard touch.end != nil else {
                    XCTFail("The simulator did not deliver all of the \(name): no lift got to the app in \(Int(Self.stepTimeout)) s")
                    return false
                }
                let got = touch[keyPath: time]
                guard got < needed || !isWhole else { return false }
                print("undelivered: \(gestures.last?.description ?? "")")
                if got < needed, got + touch.blocked >= needed {
                    let blocked = String(
                        format: "The app's main thread was blocked for %.3f s as the %@ arrived, and got %.3f s of it",
                        touch.blocked, name, got,
                    )
                    if failsWhenBlocked {
                        XCTFail(blocked)
                    } else {
                        print("undelivered: \(blocked), so it is not made again")
                    }
                    return false
                }
                return true
            }

            private func failUndelivered(_ name: String) {
                let tries = gestures.reversed().prefix { $0.name == name }.count
                XCTFail("The simulator did not deliver the \(name), last of \(tries): \(gestures.last?.description ?? "")")
            }

            /// Puts the keyboard back after a press that arrived as a tap, which toggles it. One too long for a tap and too
            /// short for a long press does nothing.
            private func undoTap(in terminal: XCUIElement, isFocused: Bool, height: CGFloat) {
                let isToggled = waitFor("the keyboard toggled by that tap", timeout: 5, failing: false, read: terminalFocus) {
                    $0.isFocused != isFocused && $0.keyboard == ($0.isFocused ? "shown" : "hidden")
                } != nil
                if isToggled {
                    toggleKeyboard(in: terminal, to: isFocused)
                }
                waitForKeyboardFocus(isFocused, in: terminal)
                // A tap can bring up the accessory bar alone.
                if isFocused, terminal.frame.height != height {
                    requireSoftwareKeyboard(in: terminal)
                }
            }
        #endif

        // MARK: - Drags

        /// Makes a synthesized drag or pinch once SpringBoard answers. iOS holds an app's gestures until SpringBoard says that a touch
        /// is not the system's, for 0.75 s at most, and a drag that is over by then never reaches the terminal.
        ///
        /// Mac Catalyst has no SpringBoard, and drags at once.
        private func makeDrag(_ gesture: () -> Void) {
            #if targetEnvironment(macCatalyst)
                gesture()
            #else
                let wait = requireSpringBoard()
                deliver("drag", after: wait, gesture)
            #endif
        }

        #if !targetEnvironment(macCatalyst)
            /// How long a dragged finger keeps moving: more than half of its travel then comes after the 0.75 s of
            /// `makeDrag(_:)`. What comes before is lost when iOS holds the touch that long.
            private static let dragDuration: TimeInterval = 1.8

            /// Drags a finger slowly, for a test that asks where the drag took something. It moves at once, and has to go
            /// 10 points in 0.7 s, or it is a long press: no drag shorter than 40 points.
            ///
            /// Made again when the simulator did not deliver it, and only while nothing on screen has moved. One that is not
            /// made again is for the test to judge, whole or not: the terminal can scroll all the way for a drag that the
            /// app got late and short, and a press too short is never a long press.
            private func dragFinger(
                from start: XCUICoordinate,
                to end: XCUICoordinate,
                thenHoldForDuration hold: TimeInterval = 0.6,
                mayRepeat: Bool = true,
            ) {
                let distance = hypot(end.screenPoint.x - start.screenPoint.x, end.screenPoint.y - start.screenPoint.y)
                for tries in 1 ... Self.deliveryTries {
                    let before = scrolledPicture()
                    makeDrag {
                        start.press(
                            forDuration: 0.05, thenDragTo: end,
                            withVelocity: XCUIGestureVelocity(rawValue: distance / Self.dragDuration), thenHoldForDuration: hold,
                        )
                    }
                    logDelivery(of: "slow-drag", attempt: tries)
                    let touch = gestures.last?.touch
                    let isWhole = touch.map { abs($0.travel - distance) <= Self.travelTolerance } ?? false
                    guard isUndelivered(
                        "drag", touch, lasting: \.duration, atLeast: Self.gestureHold, isWhole: isWhole, failsWhenBlocked: false,
                    ) else {
                        return
                    }
                    guard mayRepeat, tries < Self.deliveryTries else {
                        print("undelivered: not made again, the test judges what that drag did")
                        return
                    }
                    _ = try? restingScrollOffset()
                    guard scrolledPicture() == before else {
                        print("undelivered: that drag moved the picture, so it is not made again")
                        return
                    }
                }
            }

            /// Where the scroll view stands, and the text on screen.
            private func scrolledPicture() -> String {
                "\(app.staticTexts["terminal.scroll"].value ?? "")\n\(viewportText())"
            }

            /// An answer this quick says that SpringBoard is running; it takes 5 to 16 ms. A slower one is asked for again.
            private static let springBoardPromptAnswer: TimeInterval = 1

            /// How long a SpringBoard that was slow has to answer promptly before a drag. On CI one answered after 17.4 s and
            /// then in 7 ms, and the drag made right after was lost. Prompt answers are no proof that it lets a touch through
            /// again: on a simulator the first drag 24 s later was still held for 0.75 s. `dragDuration` is for that.
            private static let springBoardRecovery: TimeInterval = 2

            /// No question goes out later than this into a test. XCTest tries one without an answer three times, 30 s each,
            /// and takes a spindump: 105 s, which has to end within the 300 s of `Script/test-ui-simulator.sh`.
            private static let springBoardLastQuestion: TimeInterval = 170

            /// How XCTest words a question it gave up.
            private static let queryTimeout = "Timed out while evaluating UI query"

            /// Whether the question out now has an answer; nil with none out.
            private var springBoardAnswers: Bool?

            private var mayAskSpringBoard: Bool {
                Date().timeIntervalSince(testStart) < Self.springBoardLastQuestion
            }

            /// Returns how long it waited.
            private func requireSpringBoard() -> TimeInterval {
                let start = Date()
                var answered = true
                var promptSince = start
                var promptFor: TimeInterval = 0
                while mayAskSpringBoard {
                    let asked = Date()
                    answered = askSpringBoard()
                    if !answered || Date().timeIntervalSince(asked) >= Self.springBoardPromptAnswer {
                        promptSince = Date()
                        promptFor = Self.springBoardRecovery
                    } else if Date().timeIntervalSince(promptSince) >= promptFor {
                        break
                    } else {
                        Thread.sleep(forTimeInterval: 0.25)
                    }
                }
                let wait = Date().timeIntervalSince(start)
                // One that answers slowly to the end delays the drag and does not lose it.
                if !answered {
                    let report = String(
                        format: "The simulator's SpringBoard is stuck: no answer in %.0f s, so no drag was made", wait,
                    )
                    print("drag-failure: \(report)")
                    gestures = []
                    // The final screenshot would wait for SpringBoard as well.
                    app = nil
                    XCTFail(report)
                }
                return wait
            }

            /// Reads SpringBoard's windows, which its main thread has to answer. XCTest records a question it gives up as
            /// a failure of the test; `record(_:)` takes it as no answer instead.
            private func askSpringBoard() -> Bool {
                let continues = continueAfterFailure
                continueAfterFailure = true
                springBoardAnswers = true
                defer {
                    springBoardAnswers = nil
                    continueAfterFailure = continues
                }
                _ = XCUIApplication(bundleIdentifier: "com.apple.springboard").windows.firstMatch.exists
                return springBoardAnswers == true
            }

            /// Says of every failure after a drag or a long press what the app got of it, and after a drag how long
            /// SpringBoard had kept it waiting and whether it answers now, so a stuck simulator is not taken for a lost
            /// scroll. Printed as well: XCTest has spent 100 s on recording a failure, and the time limit can cut it off.
            override func record(_ issue: XCTIssue) {
                if springBoardAnswers != nil {
                    // Anything else that fails while the question is out, a crash of the app say, is a failure.
                    guard issue.compactDescription.contains(Self.queryTimeout) else { return super.record(issue) }
                    springBoardAnswers = false
                    return
                }
                guard !gestures.isEmpty else { return super.record(issue) }
                var report = "gestures: \(gestures.map(\.description).joined(separator: "; "))"
                let trace = gestures.compactMap(\.touch).map(\.trace).joined(separator: "\n")
                print("touch-trace: \(trace)")
                if gestures.contains(where: { $0.wait != nil }) {
                    let start = Date()
                    let answered = mayAskSpringBoard ? askSpringBoard() : nil
                    let took = String(format: "%.1f s", Date().timeIntervalSince(start))
                    let state = answered.map { "\($0 ? "answered" : "did not answer") in \(took)" } ?? "not asked, too late in the test"
                    report = "SpringBoard \(state), at \(Self.clock.string(from: start)); \(report)"
                }
                print("gesture-failure: \(issue.compactDescription) [\(report)]")
                var issue = issue
                issue.compactDescription += " [\(report)]"
                issue.add(XCTAttachment(string: trace))
                super.record(issue)
            }

            private static let clock: DateFormatter = {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "HH:mm:ss.SSS"
                return formatter
            }()
        #endif

        private func pointerCell(
            in element: XCUIElement,
            column: Int,
            row: Int = 1,
            fraction: CGFloat = 0.5,
        ) -> XCUICoordinate {
            let geometry = app.staticTexts["terminal.grid"]
            XCTAssertTrue(geometry.waitForExistence(timeout: Self.stepTimeout))
            let value = geometry.value as? String ?? ""
            let numbers = value.split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
            guard numbers.count == 3 else {
                XCTFail("Missing cell geometry: \(value)")
                return element.coordinate(withNormalizedOffset: .zero)
            }
            let offset = CGVector(
                dx: numbers[2] + (CGFloat(column) + fraction) * numbers[0],
                dy: numbers[2] + (CGFloat(row) + 0.5) * numbers[1],
            )
            #if targetEnvironment(macCatalyst)
                return element.coordinate(withNormalizedOffset: .zero).withOffset(offset)
            #else
                let frame = element.frame
                return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                    dx: frame.minX + offset.dx, dy: frame.minY + offset.dy,
                ))
            #endif
        }

        private func openCopyMenuAndCopySelection(
            in element: XCUIElement,
            screenshotName: String,
            rightClickCoordinate: XCUICoordinate? = nil,
        ) {
            UIPasteboard.general.string = nil
            let coordinate: XCUICoordinate
            if let rightClickCoordinate {
                log("pointer-copy-menu-coordinate", "screen-absolute right click from drag snapshot")
                coordinate = rightClickCoordinate
            } else {
                #if targetEnvironment(macCatalyst)
                    coordinate = pointerCell(in: element, column: catalystPointerSelectionPrefix.count + expectedPointerSelection.count / 2)
                #else
                    coordinate = pointerCell(in: element, column: iPadPointerSelectionPrefix.count + expectedPointerSelection.count / 2)
                #endif
            }
            coordinate.rightClick()
            let copy = copyMenuItem()
            if !copy.waitForExistence(timeout: Self.stepTimeout) {
                capture("\(screenshotName)-missing")
                XCTFail(
                    "Copy menu item not found after pointer selection right click. Hierarchy: \(app.debugDescription)",
                )
                return
            }
            capture(screenshotName)
            activateCopyMenuItem(copy)
            let actual = copiedSelectionText(in: element)
            log("pointer-selection-pasteboard", actual ?? "<nil>")
            XCTAssertEqual(actual, expectedPointerSelection)
        }

        private func activateCopyMenuItem(_ copy: XCUIElement) {
            #if targetEnvironment(macCatalyst)
                copy.click()
            #else
                copy.tap()
            #endif
        }

        private func copyMenuItem() -> XCUIElement {
            #if targetEnvironment(macCatalyst)
                app.menuItems["Copy"].firstMatch
            #else
                app.buttons["Copy"].firstMatch
            #endif
        }

        private func copiedSelectionText(in element: XCUIElement) -> String? {
            waitFor("a copied selection", timeout: Self.stepTimeout, failing: false, read: {
                #if targetEnvironment(macCatalyst)
                    UIPasteboard.general.string
                #else
                    element.value as? String
                #endif
            }, until: { !$0.isEmpty })
        }

        private func log(_ name: String, _ value: String) {
            let attachment = XCTAttachment(string: value)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        #if targetEnvironment(macCatalyst)
            private var isIPad: Bool {
                false
            }
        #endif

        private var terminalInteractionOffset: CGVector {
            CGVector(dx: 0.5, dy: 0.55)
        }

        #if !targetEnvironment(macCatalyst)
            /// A key of the terminal's accessory bar. An iPad's own keyboard
            /// can have a Tab and a Paste too, outside any scroll view.
            private func accessoryKey(_ label: String) -> XCUIElement {
                app.scrollViews.buttons[label]
            }

            private func tapAccessoryButton(
                _ label: String,
                in terminal: XCUIElement,
                sends key: String,
                screenshotName: String,
            ) {
                waitForKeyboardFocus(in: terminal)
                let button = accessoryKey(label)
                XCTAssertTrue(button.waitForExistence(timeout: Self.stepTimeout))
                button.tap()
                let log = app.descendants(matching: .any)["terminal.keyLog"].firstMatch
                waitFor("\(label) sent to the terminal", timeout: Self.stepTimeout, read: { log.value as? String }) {
                    $0.components(separatedBy: "\n").last?.contains(key) == true
                }
                capture(screenshotName)
            }
        #endif

        private func openThemeMenuAndSelectPopularTheme() {
            #if targetEnvironment(macCatalyst)
                let items = app.menuItems
            #else
                let items = app.buttons
            #endif
            let themeButton = app.buttons["terminal.themeButton"].firstMatch
            XCTAssertTrue(themeButton.waitForExistence(timeout: Self.stepTimeout))
            themeButton.tap()
            capture("theme-menu-open")
            let popular = items["Popular"].firstMatch
            XCTAssertTrue(popular.waitForExistence(timeout: Self.stepTimeout), menuHierarchy())
            popular.tap()
            capture("theme-menu-popular")
            let dracula = items["Dracula"].firstMatch
            XCTAssertTrue(dracula.waitForExistence(timeout: Self.stepTimeout), menuHierarchy())
            dracula.tap()
            XCTAssertTrue(dracula.waitForNonExistence(timeout: Self.stepTimeout), menuHierarchy())
        }

        /// The menus and buttons on screen, for a failure to say what a menu
        /// looks like to XCTest: that differs between iOS and the Mac.
        private func menuHierarchy() -> String {
            app.debugDescription.components(separatedBy: "\n")
                .filter { $0.contains("Menu") || $0.contains("Button") || $0.contains("Popover") }
                .joined(separator: "\n")
        }

        private func capture(_ name: String) {
            guard let app else { return }
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        private var expectedPointerSelection: String {
            "selection anchor"
        }

        private var iPadPointerSelectionPrefix: String {
            // iPadOS/XCTest clamps the indirect pointer drag start a couple of
            // cells inside the view edge. The prefix keeps the single fixed drag
            // selecting the same expected terminal text without retries.
            "xx"
        }

        #if targetEnvironment(macCatalyst)
            private var catalystPointerSelectionPrefix: String {
                // Mac Catalyst clamps the left-edge pointer drag inside the first
                // text cell on GitHub runners. The prefix keeps the copied text
                // anchored to the same expected selection.
                "x"
            }
        #endif
    }

    private extension String {
        func nonOverlappingCount(of needle: String) -> Int {
            guard !needle.isEmpty else { return 0 }
            var count = 0
            var searchStart = startIndex
            while searchStart < endIndex,
                  let range = range(of: needle, range: searchStart ..< endIndex)
            {
                count += 1
                searchStart = range.upperBound
            }
            return count
        }
    }
#endif
