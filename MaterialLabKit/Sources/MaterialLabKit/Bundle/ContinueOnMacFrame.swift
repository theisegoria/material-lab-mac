import Foundation

/// Reads the single MLCAP1 frame sent by Material Capture over a continuation stream.
public enum ContinueOnMacFrame {
    public enum Failure: Error, Equatable {
        case wrongMagic, invalidLength, truncated, timedOut, streamFailed
    }

    private static let magic = Data("MLCAP1".utf8)
    private static let headerSize = 14
    private static let chunkSize = 64 * 1024

    public static func payloadLength(header: Data) throws -> Int {
        guard header.count == headerSize else { throw Failure.truncated }
        guard header.starts(with: magic) else { throw Failure.wrongMagic }
        let length = header.dropFirst(magic.count).reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
        guard length > 0, length <= UInt64(MaterialBundle.maximumCaptureBytes) else {
            throw Failure.invalidLength
        }
        return Int(length)
    }

    /// Owns opening, scheduling, and closing the input on the calling worker thread.
    public static func read(from input: InputStream, timeout: Duration = .seconds(30)) throws -> Data {
        let runLoop = RunLoop.current
        input.schedule(in: runLoop, forMode: .default)
        input.open()
        defer {
            input.close()
            input.remove(from: runLoop, forMode: .default)
        }
        let clock = ContinuousClock()
        var deadline = clock.now.advanced(by: timeout)

        func readExactly(_ count: Int) throws -> Data {
            var data = Data(count: count)
            try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else { return }
                var offset = 0
                while offset < count {
                    guard clock.now < deadline else { throw Failure.timedOut }
                    switch input.streamStatus {
                    case .atEnd, .closed: throw Failure.truncated
                    case .error: throw Failure.streamFailed
                    default: break
                    }
                    if input.hasBytesAvailable {
                        let read = input.read(base + offset, maxLength: min(chunkSize, count - offset))
                        guard read >= 0 else { throw Failure.streamFailed }
                        guard read > 0 else { throw Failure.truncated }
                        offset += read
                        deadline = clock.now.advanced(by: timeout)
                    } else if !runLoop.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) {
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                }
            }
            return data
        }

        let length = try payloadLength(header: readExactly(headerSize))
        return try readExactly(length)
    }
}
