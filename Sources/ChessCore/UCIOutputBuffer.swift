#if os(macOS)
import Foundation

package final class UCIOutputBuffer: @unchecked Sendable {
    private var remainingBytes: Int?

    package init(byteLimit: Int? = nil) {
        remainingBytes = byteLimit
    }

    private let condition = NSCondition()
    private var pending = ""
    private var lines: ArraySlice<String> = []
    private var closed = false

    package func append(_ data: Data) {
        condition.lock()
        guard !closed else { condition.unlock(); return }
        if let remaining = remainingBytes {
            guard data.count <= remaining else {
                closed = true
                condition.broadcast()
                condition.unlock()
                return
            }
            remainingBytes = remaining - data.count
        }
        pending += String(decoding: data, as: UTF8.self)
        while let newline = pending.firstIndex(where: { $0.isNewline }) {
            let line = String(pending[..<newline]).trimmingCharacters(in: .newlines)
            lines.append(line)
            pending.removeSubrange(...newline)
        }
        condition.broadcast()
        condition.unlock()
    }

    package func finish() {
        condition.lock()
        if !pending.isEmpty {
            lines.append(pending)
            pending = ""
        }
        closed = true
        condition.broadcast()
        condition.unlock()
    }

    package func nextLine(timeout: TimeInterval) -> String? {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while lines.isEmpty && !closed {
            if !condition.wait(until: deadline) { return nil }
        }
        return lines.isEmpty ? nil : lines.removeFirst()
    }
}

#endif
