import XCTest

extension XCTestCase {
    /// Reads until `accepted`: at once, then every 0.1 s. Gives up only on a
    /// read that began after the deadline, so a slow query costs time and
    /// never the verdict.
    ///
    /// Use this for every wait on a value. `XCTNSPredicateExpectation` first
    /// looks after about a second and drops the query its deadline
    /// interrupts: on a loaded runner a 4 s wait was one query, cut off, and
    /// a 0.5 s wait was none (`Script/check-conventions.sh` refuses it).
    ///
    /// `nil` from `read` is no answer, whatever is waited for: an element
    /// that is not there must not pass for one that lost its focus.
    @discardableResult
    func waitFor<Value>(
        _ description: String,
        timeout: TimeInterval,
        failing: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line,
        read: () throws -> Value?,
        until accepted: (Value) -> Bool,
    ) -> Value? {
        let start = Date()
        var checks = 0
        var lastError: (any Error)?
        while true {
            let isLast = Date().timeIntervalSince(start) >= timeout
            var value: Value?
            do {
                value = try read()
            } catch {
                lastError = error
            }
            checks += 1
            if let value, accepted(value) {
                return value
            }
            guard !isLast else {
                let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
                let last = value.map { "\($0)" } ?? "nothing"
                let thrown = lastError.map { ", last error \($0)" } ?? ""
                let report = "Never saw \(description): \(checks) checks in \(elapsed) s, last \(last)\(thrown)"
                // The log as well: a test that runs into its time limit loses
                // its attachments.
                print("wait-timeout: \(report)")
                let attachment = XCTAttachment(string: report)
                attachment.name = "wait-timeout"
                attachment.lifetime = .keepAlways
                add(attachment)
                if failing {
                    XCTFail(report, file: file, line: line)
                }
                return nil
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }
}
