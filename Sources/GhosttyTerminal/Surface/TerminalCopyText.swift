//
//  TerminalCopyText.swift
//  libghostty-spm
//

import Foundation

/// Normalizes copied terminal text across all copy paths so TUI background padding
/// and left gutters are stripped while preserving relative indentation.
public enum TerminalCopyText {
    /// Trims trailing spaces/tabs/CRs from every line and strips up to `startColumn`
    /// leading spaces from lines after the first.
    public static func clean(_ text: String, startColumn: Int) -> String {
        var lines = text.components(separatedBy: "\n")
        for index in lines.indices {
            var line = Substring(lines[index])
            while let last = line.last, last == " " || last == "\t" || last == "\r" {
                line = line.dropLast()
            }
            if index > 0, startColumn > 0 {
                let indent = line.prefix { $0 == " " }.count
                line = line.dropFirst(min(indent, startColumn))
            }
            lines[index] = String(line)
        }
        return lines.joined(separator: "\n")
    }
}
