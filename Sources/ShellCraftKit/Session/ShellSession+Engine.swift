import Foundation
import GhosttyTerminal

actor Engine {
    private enum EscapeState {
        case none
        case escape
        case csi(Data)
    }

    private static let clearScreen = "\u{1B}[2J\u{1B}[H"

    private let shell: ShellDefinition
    private weak var session: InMemoryTerminalSession?
    private var startedAt = Date()
    private var currentInput = ""
    private var cursorPosition = 0
    private var isTerminated = false
    private var pendingText = Data()
    private var escapeState = EscapeState.none
    private var ignoreNextLineFeed = false
    private var hasStarted = false
    private var commandHistory: [String] = []
    private var historyIndex = -1
    private var savedInput = ""
    private var pendingResizeRedrawTask: Task<Void, Never>?
    private var renderedInputRevision: UInt64 = 0
    /// Rows of the rendered prompt+input block that have scrolled above the
    /// top of the screen, where no cursor movement reaches.
    private var renderedHiddenLineCount = 0
    private var renderedInputState = TerminalRenderedInputState(totalLineCount: 1, cursorLineOffset: 0, cursorColumn: 1)
    private var terminalSize = InMemoryTerminalViewport(columns: 80, rows: 20)

    init(shell: ShellDefinition, session: InMemoryTerminalSession) {
        self.shell = shell
        self.session = session
    }

    /// Consumes the session's events one at a time so writes are parsed in
    /// arrival order; the parser keeps state across writes (`pendingText`, a
    /// CSI with parameters), and one Task per write would race for the actor.
    func run(_ events: AsyncStream<ShellSessionEvent>) async {
        for await event in events {
            switch event {
            case .start: start()
            case let .write(data): handleOutbound(data)
            case let .resize(size): updateSize(size)
            }
        }
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        startedAt = Date()
        send(Self.clearScreen)
        send(shell.welcomeMessage)
        sendPrompt()
    }

    func updateSize(_ size: InMemoryTerminalViewport) {
        let previous = terminalSize
        terminalSize = size

        shellDebugLog(.metrics, "shell resize cols=\(previous.columns)x\(previous.rows) -> \(size.columns)x\(size.rows) pixels=\(size.widthPixels)x\(size.heightPixels)")

        guard hasStarted, !isTerminated, previous != size else { return }

        shellDebugLog(.actions, "shell redraw after resize input=\(shellDebugDescribe(currentInput)) cursorPosition=\(cursorPosition)")
        // Ghostty reflows the soft-wrapped prompt+input block to the new width
        // before reporting the resize, so the cursor's row offset is already at the new width.
        renderedInputState = layoutState()
        renderedHiddenLineCount = hiddenLineCount(of: renderedInputState, printedFrom: 0)
        redrawInputLine()

        pendingResizeRedrawTask?.cancel()
        let expectedRevision = renderedInputRevision
        pendingResizeRedrawTask = Task { [self] in
            try? await Task.sleep(nanoseconds: 75_000_000)
            guard !Task.isCancelled else { return }
            redrawInputLineIfViewportStable(size, expectedRevision: expectedRevision)
        }
    }

    func handleOutbound(_ data: Data) {
        guard !isTerminated else { return }
        for byte in data {
            handle(byte)
        }
        endKeyPrefixAtWriteBoundary()
        flushPendingText()
    }

    private func handle(_ byte: UInt8) {
        switch escapeState {
        case .escape:
            if byte == 0x5B || byte == 0x4F {
                escapeState = .csi(Data())
            } else {
                escapeState = .none
                handleMeta(byte)
            }
            return

        case var .csi(buffer):
            if (0x40 ... 0x7E).contains(byte) {
                escapeState = .none
                handleCSI(buffer, finalByte: byte)
            } else if buffer.count >= 64 {
                // Cap CSI parameter bytes to guard against an unbounded peer stream.
                escapeState = .none
            } else {
                buffer.append(byte)
                escapeState = .csi(buffer)
            }
            return

        case .none:
            break
        }

        if byte != 0x0A {
            ignoreNextLineFeed = false
        }

        if byte >= 0x20, byte != 0x7F {
            pendingText.append(byte)
            return
        }

        flushPendingText()
        switch byte {
        case 0x1B:
            escapeState = .escape
        case 0x01:
            moveCursor(to: 0)
        case 0x02:
            moveCursor(to: cursorPosition - 1)
        case 0x03:
            moveCursor(from: renderedInputState, to: layoutState(cursor: currentInput.count))
            resetInputLine()
            send("^C\r\n")
            sendPrompt()
        case 0x05:
            moveCursor(to: currentInput.count)
        case 0x06:
            moveCursor(to: cursorPosition + 1)
        case 0x0C:
            resetInputLine()
            send(Self.clearScreen)
            sendPrompt()
        case 0x0B:
            killToEndOfLine()
        case 0x15:
            killLine()
        case 0x17:
            applyEdit(terminalDeleteBackwardShellWord(input: currentInput, cursorPosition: cursorPosition))
        case 0x08, 0x7F:
            deleteBackward()
        case 0x0D:
            ignoreNextLineFeed = true
            submitCurrentInput()
        case 0x0A:
            if ignoreNextLineFeed {
                ignoreNextLineFeed = false
                return
            }
            submitCurrentInput()
        case 0x09:
            // Expand HT to spaces so redraw/cursor math stays on visible cell widths.
            insertText(terminalExpandedTabText(
                promptDisplayWidth: shell.promptDisplayWidth,
                input: currentInput,
                cursorPosition: cursorPosition,
                terminalColumns: Int(terminalSize.columns),
            ))
        default:
            break
        }
    }

    /// The terminal sends each key's sequence in one write, so a write ending on
    /// bare `ESC`, `ESC [` or `ESC O` carried its own key and must not swallow the next one.
    private func endKeyPrefixAtWriteBoundary() {
        switch escapeState {
        case .escape:
            escapeState = .none
        case let .csi(buffer) where buffer.isEmpty:
            escapeState = .none
        case .csi, .none:
            break
        }
    }

    private func handleCSI(_ params: Data, finalByte: UInt8) {
        switch terminalCSIEditingAction(params: params, finalByte: finalByte) {
        case .historyUp: navigateHistory(up: true)
        case .historyDown: navigateHistory(up: false)
        case .moveCursorRight: moveCursor(to: cursorPosition + 1)
        case .moveCursorLeft: moveCursor(to: cursorPosition - 1)
        case .moveCursorBackwardWord: moveCursor(to: terminalPreviousWordBoundary(in: currentInput, from: cursorPosition))
        case .moveCursorForwardWord: moveCursor(to: terminalNextWordBoundary(in: currentInput, from: cursorPosition))
        case .moveCursorToStart: moveCursor(to: 0)
        case .moveCursorToEnd: moveCursor(to: currentInput.count)
        case .deleteForward: deleteForward()
        case .deleteForwardWord: applyEdit(terminalDeleteForwardWord(input: currentInput, cursorPosition: cursorPosition))
        case nil: break
        }
    }

    private func handleMeta(_ byte: UInt8) {
        switch terminalMetaEditingAction(for: byte) {
        case .moveBackwardWord: moveCursor(to: terminalPreviousWordBoundary(in: currentInput, from: cursorPosition))
        case .moveForwardWord: moveCursor(to: terminalNextWordBoundary(in: currentInput, from: cursorPosition))
        case .deleteBackwardWord: applyEdit(terminalDeleteBackwardWord(input: currentInput, cursorPosition: cursorPosition))
        case .deleteForwardWord: applyEdit(terminalDeleteForwardWord(input: currentInput, cursorPosition: cursorPosition))
        case nil: break
        }
    }

    private func moveCursor(to target: Int) {
        let clamped = min(max(target, 0), currentInput.count)
        guard clamped != cursorPosition else { return }
        cursorPosition = clamped
        redrawInputLine()
    }

    private func applyEdit(_ result: (input: String, cursorPosition: Int)) {
        guard result.input != currentInput || result.cursorPosition != cursorPosition else { return }
        currentInput = result.input
        cursorPosition = result.cursorPosition
        redrawInputLine()
    }

    private func insertText(_ text: String) {
        let previousInput = currentInput
        let previousCursorPosition = cursorPosition
        let idx = currentInput.index(currentInput.startIndex, offsetBy: cursorPosition)
        currentInput.insert(contentsOf: text, at: idx)
        // A combining scalar typed on its own merges into the previous Character,
        // so count graphemes before the cursor instead of adding `text.count`.
        cursorPosition = (String(previousInput.prefix(previousCursorPosition)) + text).count

        if canIncrementallyAppendInput(
            previousInput: previousInput,
            previousCursorPosition: previousCursorPosition,
            insertedText: text,
        ) {
            let nextState = layoutState()
            shellDebugLog(.actions, "shell incremental append text=\(shellDebugDescribe(text)) input=\(shellDebugDescribe(currentInput)) cursorPosition=\(cursorPosition)")
            send(text)
            commitRenderedState(nextState, printedFrom: renderedHiddenLineCount)
            return
        }

        redrawInputLine()
    }

    private func deleteBackward() {
        guard cursorPosition > 0 else { return }
        currentInput.remove(at: currentInput.index(currentInput.startIndex, offsetBy: cursorPosition - 1))
        cursorPosition -= 1
        redrawInputLine()
    }

    private func deleteForward() {
        guard cursorPosition < currentInput.count else { return }
        currentInput.remove(at: currentInput.index(currentInput.startIndex, offsetBy: cursorPosition))
        redrawInputLine()
    }

    private func killLine() {
        guard !currentInput.isEmpty else { return }
        currentInput.removeAll(keepingCapacity: true)
        cursorPosition = 0
        redrawInputLine()
    }

    private func killToEndOfLine() {
        guard cursorPosition < currentInput.count else { return }
        currentInput.removeSubrange(currentInput.index(currentInput.startIndex, offsetBy: cursorPosition)...)
        redrawInputLine()
    }

    private func navigateHistory(up: Bool) {
        guard !commandHistory.isEmpty else { return }

        if up {
            if historyIndex < 0 {
                savedInput = currentInput
                historyIndex = commandHistory.count - 1
            } else if historyIndex > 0 {
                historyIndex -= 1
            } else {
                return
            }
        } else {
            guard historyIndex >= 0 else { return }
            historyIndex = historyIndex < commandHistory.count - 1 ? historyIndex + 1 : -1
        }

        currentInput = historyIndex >= 0 ? commandHistory[historyIndex] : savedInput
        cursorPosition = currentInput.count
        redrawInputLine()
    }

    private func resetInputLine() {
        currentInput.removeAll(keepingCapacity: true)
        cursorPosition = 0
        historyIndex = -1
        savedInput = ""
    }

    private func flushPendingText() {
        guard !pendingText.isEmpty else { return }
        let (text, leftover) = decodeUTF8Incrementally(pendingText)
        pendingText = leftover
        if !text.isEmpty {
            insertText(text)
        }
    }

    private func submitCurrentInput() {
        moveCursor(from: renderedInputState, to: layoutState(cursor: currentInput.count))
        send("\r\n")

        let command = currentInput.trimmingCharacters(in: .whitespacesAndNewlines)
        resetInputLine()
        if !command.isEmpty {
            commandHistory.append(command)
        }

        switch shell.processCommand(command, username: NSUserName(), terminalSize: terminalSize) {
        case let .output(output):
            if !output.isEmpty {
                send(output)
            }
            sendPrompt()
        case .clear:
            send(Self.clearScreen)
            sendPrompt()
        case .exit:
            isTerminated = true
            send("logout\r\n")
            session?.finish(exitCode: 0, runtimeMilliseconds: elapsedMilliseconds)
        }
    }

    private func sendPrompt() {
        send(shell.prompt)
        commitRenderedState(layoutState(), printedFrom: 0)
    }

    private func redrawInputLine() {
        let nextState = layoutState()
        let renderedEndState = layoutState(cursor: currentInput.count)

        shellDebugLog(.actions, "shell redraw promptWidth=\(shell.promptDisplayWidth) input=\(shellDebugDescribe(currentInput)) cursorPosition=\(cursorPosition) previousLines=\(renderedInputState.totalLineCount) nextLines=\(nextState.totalLineCount)")

        send("\r")
        let rowsAbove = renderedInputState.cursorLineOffset - renderedHiddenLineCount
        if rowsAbove > 0 {
            send("\u{1B}[\(rowsAbove)A\r")
        }
        send("\u{1B}[J")

        let firstLine = redrawFirstLine(for: nextState)
        if firstLine == 0 {
            send(shell.promptLastLine)
            send(currentInput)
        } else {
            let offset = currentInput.terminalCharacterOffset(
                startingLine: firstLine,
                after: shell.promptDisplayWidth,
                terminalColumns: Int(terminalSize.columns),
            )
            send(String(currentInput.dropFirst(offset)))
        }
        moveCursor(from: renderedEndState, to: nextState)
        commitRenderedState(nextState, printedFrom: firstLine)
    }

    private func layoutState(cursor: Int? = nil) -> TerminalRenderedInputState {
        terminalRenderedInputState(
            promptDisplayWidth: shell.promptDisplayWidth,
            input: currentInput,
            cursorPosition: cursor ?? cursorPosition,
            terminalColumns: Int(terminalSize.columns),
        )
    }

    private func commitRenderedState(_ state: TerminalRenderedInputState, printedFrom firstLine: Int) {
        renderedInputState = state
        renderedHiddenLineCount = hiddenLineCount(of: state, printedFrom: firstLine)
        renderedInputRevision &+= 1
    }

    /// The block row a redraw starts printing from at the top of the screen.
    /// Rows already in scrollback stay there, so the redraw resumes at the
    /// first one still on screen, unless the cursor would land above it or it
    /// starts inside the prompt; then the whole block is printed again.
    private func redrawFirstLine(for nextState: TerminalRenderedInputState) -> Int {
        let hidden = renderedHiddenLineCount
        guard hidden > 0, hidden <= nextState.cursorLineOffset else { return 0 }
        guard shell.promptDisplayWidth <= hidden * max(Int(terminalSize.columns), 1) else { return 0 }
        return hidden
    }

    /// A block printed from row `firstLine` at the top of the screen, or
    /// from row 0 wherever the cursor was, keeps those rows hidden; once it
    /// outgrows the screen it scrolls until its last row is the bottom one.
    private func hiddenLineCount(of state: TerminalRenderedInputState, printedFrom firstLine: Int) -> Int {
        max(firstLine, state.totalLineCount - max(Int(terminalSize.rows), 1))
    }

    private func redrawInputLineIfViewportStable(
        _ expectedViewport: InMemoryTerminalViewport,
        expectedRevision: UInt64,
    ) {
        guard hasStarted, !isTerminated, terminalSize == expectedViewport else { return }
        guard renderedInputRevision == expectedRevision else {
            shellDebugLog(.actions, "shell redraw settle skipped: revision changed expected=\(expectedRevision) actual=\(renderedInputRevision)")
            return
        }
        shellDebugLog(.actions, "shell redraw settle viewport=\(expectedViewport.columns)x\(expectedViewport.rows) pixels=\(expectedViewport.widthPixels)x\(expectedViewport.heightPixels)")
        redrawInputLine()
    }

    private func moveCursor(from current: TerminalRenderedInputState, to target: TerminalRenderedInputState) {
        let rowDelta = current.cursorLineOffset - target.cursorLineOffset
        if rowDelta > 0 {
            send("\u{1B}[\(rowDelta)A")
        } else if rowDelta < 0 {
            send("\u{1B}[\(-rowDelta)B")
        }
        send("\u{1B}[\(target.cursorColumn)G")
    }

    private func send(_ string: String) {
        session?.receive(string)
    }

    private var elapsedMilliseconds: UInt64 {
        UInt64(max(0, Date().timeIntervalSince(startedAt) * 1000))
    }
}

private func shellDebugLog(_ category: TerminalDebugCategory, _ message: @autoclosure () -> String) {
    guard TerminalDebugLog.isEnabled, TerminalDebugLog.categories.contains(category) else { return }
    TerminalDebugLog.sink("[ShellCraftKit] \(message())")
}

private func shellDebugDescribe(_ string: String) -> String {
    let prefix = string.prefix(96)
    let quoted = String(prefix).debugDescription
    return prefix.endIndex < string.endIndex ? "\(quoted)..." : quoted
}
