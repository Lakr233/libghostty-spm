#if DEBUG
    import UIKit

    /// The window of a UI test run. It writes down each touch as it gets to
    /// the app, before the app does anything with it.
    final class UITestWindow: UIWindow {
        override func sendEvent(_ event: UIEvent) {
            UITestTouchLog.shared.record(event, in: self)
            super.sendEvent(event)
        }
    }

    /// The touches the app got, for UI tests (`terminal.touches`): when each
    /// came down, moved and lifted, and where in the window.
    ///
    /// The times are those of the delivery, not `UITouch.timestamp`. A loaded
    /// simulator has held a press of 1.2 s back and handed it over at once:
    /// the finger lifted 29 ms after it came down, a tap to the app.
    final class UITestTouchLog {
        static let shared = UITestTouchLog()
        private static let capacity = 4

        private struct Touch: Encodable {
            let number: Int
            /// `UITouch.TouchType`'s raw value: 0 is a finger, 3 a pointer.
            let type: Int
            let down: Date
            /// How long the main thread had been blocked when the touch came
            /// down. What the app itself kept waiting is not the simulator's
            /// fault.
            let blocked: Double
            /// The longest the main thread was blocked between down and the
            /// lift: from when, in seconds since down, and for how long.
            var longestBlock: [Double]?
            var end: String?
            /// Down, each move and the lift: seconds since down, x, y.
            var points: [[Double]] = []
        }

        private let mainThread = UITestMainThreadWatch()
        private var count = 0
        private var touches: [Touch] = []
        private var active: [ObjectIdentifier: (number: Int, down: TimeInterval)] = [:]

        var json: String {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            return (try? encoder.encode(touches)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }

        func start() {
            mainThread.start()
        }

        func record(_ event: UIEvent, in window: UIWindow) {
            guard event.type == .touches else { return }
            let now = ProcessInfo.processInfo.systemUptime
            for touch in event.touches(for: window) ?? [] {
                let id = ObjectIdentifier(touch)
                if touch.phase == .began {
                    count += 1
                    active[id] = (count, now)
                    let blocked = Self.rounded(mainThread.blockedUntil(now), to: 1000)
                    touches.append(Touch(number: count, type: touch.type.rawValue, down: Date(), blocked: blocked))
                    touches.removeFirst(max(0, touches.count - Self.capacity))
                }
                guard touch.phase != .stationary, let (number, down) = active[id] else { continue }
                let ended = touch.phase == .ended || touch.phase == .cancelled
                if ended {
                    active[id] = nil
                }
                guard let index = touches.firstIndex(where: { $0.number == number }) else { continue }
                let point = touch.location(in: window)
                touches[index].points.append([
                    Self.rounded(now - down, to: 1000), Self.rounded(point.x, to: 10), Self.rounded(point.y, to: 10),
                ])
                if ended {
                    touches[index].end = touch.phase == .ended ? "lifted" : "cancelled"
                    touches[index].longestBlock = mainThread.longestBlock(from: down, to: now).map {
                        [Self.rounded($0.start - down, to: 1000), Self.rounded($0.took, to: 1000)]
                    }
                }
            }
        }

        private static func rounded(_ value: Double, to parts: Double) -> Double {
            (value * parts).rounded() / parts
        }
    }

    /// How long the main thread is kept from its work. A thread of its own
    /// asks it for an answer every 50 ms, so a block is measured and not
    /// guessed from touches that are late.
    final nonisolated class UITestMainThreadWatch: @unchecked Sendable {
        private let queue = DispatchQueue(label: "ui-test.main-thread", qos: .userInteractive)
        private let lock = NSLock()
        private var timer: (any DispatchSourceTimer)?
        private var asked: TimeInterval?
        private var last = Block(start: 0, took: 0)
        /// The latest that lasted longer than a test cares to know.
        private var blocks: [Block] = []

        struct Block {
            let start: TimeInterval
            let took: TimeInterval

            var end: TimeInterval {
                start + took
            }
        }

        func start() {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.ask() }
            timer.resume()
            self.timer = timer
        }

        /// How long a block lasted that ends now, on the main thread. What
        /// waited for it gets its turn before or after the answer.
        func blockedUntil(_ now: TimeInterval) -> TimeInterval {
            lock.withLock {
                if let asked {
                    return now - asked
                }
                return now - last.end < 0.1 ? last.took : 0
            }
        }

        /// The longest block with a part in this time, on the main thread at
        /// the end of it. One can have begun 50 ms before it says so.
        func longestBlock(from start: TimeInterval, to end: TimeInterval) -> Block? {
            lock.withLock {
                let current = asked.map { Block(start: $0, took: end - $0) }
                return (blocks + [current].compactMap(\.self))
                    .filter { $0.end > start && $0.took >= Self.shortest }
                    .max { $0.took < $1.took }
            }
        }

        private static let shortest: TimeInterval = 0.05

        private func ask() {
            let isWaiting = lock.withLock {
                guard asked == nil else { return true }
                asked = ProcessInfo.processInfo.systemUptime
                return false
            }
            guard !isWaiting else { return }
            DispatchQueue.main.async { [self] in
                lock.withLock {
                    let now = ProcessInfo.processInfo.systemUptime
                    last = Block(start: asked ?? now, took: now - (asked ?? now))
                    asked = nil
                    if last.took >= Self.shortest {
                        blocks = blocks.suffix(31) + [last]
                    }
                }
            }
        }
    }

    final class UITestTouchLogAccessibilityView: UIView {
        init() {
            super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            isAccessibilityElement = true
            accessibilityTraits = .staticText
            accessibilityIdentifier = "terminal.touches"
            accessibilityLabel = "Terminal Touches"
            isUserInteractionEnabled = false
            alpha = 0.01
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var accessibilityValue: String? {
            get { UITestTouchLog.shared.json }
            set {}
        }
    }
#endif
