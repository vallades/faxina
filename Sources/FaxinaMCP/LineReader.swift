import Foundation

/// Lines from a pipe, without keeping more than `longest` bytes of one.
public struct LineReader {
    public enum Line: Equatable { case whole(Data), tooLong }

    private let descriptor: Int32
    private let longest: Int
    private var buffer = Data()
    private var isSkipping = false
    private var hasEnded = false

    public init(_ descriptor: Int32, longest: Int = 1_000_000) {
        self.descriptor = descriptor
        self.longest = longest
    }

    /// `nil` at the end. Waits, so never call it from a Swift task.
    public mutating func next() -> Line? {
        while true {
            if let end = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                var line = Data(buffer[buffer.startIndex..<end])
                buffer = Data(buffer[(end + 1)...])
                if isSkipping || line.count > longest {
                    isSkipping = false
                    return .tooLong
                }
                if line.last == UInt8(ascii: "\r") { line.removeLast() }
                if line.isEmpty { continue }
                return .whole(line)
            }
            if buffer.count > longest {
                buffer.removeAll()
                isSkipping = true
            }
            // A line without an end was cut short.
            if hasEnded { return nil }
            var chunk = [UInt8](repeating: 0, count: 65_536)
            let count = read(descriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            if count <= 0 { hasEnded = true } else { buffer.append(contentsOf: chunk[..<count]) }
        }
    }
}
