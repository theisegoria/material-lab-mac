import Foundation

/// "Continue on Mac": advertises the finished capture as a Handoff activity (`NSUserActivity`) that Material Lab on
/// the Mac can pick up from its Dock. The .pbrcapture is too large for `userInfo` (up to 64 MiB), so the activity
/// supports continuation streams: when the Mac continues it, it opens streams back to this app and the capture is
/// written to it as one frame (`Frame`). Handoff needs both apps signed by the same team and both devices on the same
/// Apple Account; without that, the share sheet, AirDrop and Send to Mac remain the ways across.
@MainActor
final class ContinueOnMac: NSObject {
    /// Declared in both apps' NSUserActivityTypes.
    static let activityType = "io.materiallab.capture.continue-on-mac"

    /// userInfo keys (small values only; the capture itself goes over the continuation stream).
    enum Key {
        static let captureID = "captureId"
        static let label = "label"
        static let byteCount = "byteCount"
        static let frameVersion = "frameVersion"
    }

    /// The stream framing: the magic "MLCAP1", the payload length as a big-endian UInt64, then the .pbrcapture bytes.
    /// The Mac reads until it has the whole payload, checks the length, and imports it as it imports a dropped file.
    enum Frame {
        static let magic = Data("MLCAP1".utf8)
        static let version = 1
        static let headerSize = magic.count + 8

        static func encode(_ payload: Data) -> Data {
            var frame = magic
            var length = UInt64(payload.count).bigEndian
            withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
            frame.append(payload)
            return frame
        }

        /// The payload of a complete frame; nil while incomplete or when the header is not a capture frame.
        static func decode(_ frame: Data) -> Data? {
            guard frame.count >= headerSize, frame.prefix(magic.count) == magic else { return nil }
            let length = frame.dropFirst(magic.count).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard length <= UInt64(MaterialBundle.maximumSize),
                  UInt64(frame.count - headerSize) == length else { return nil }
            return frame.dropFirst(headerSize)
        }
    }

    static let shared = ContinueOnMac()

    private var activity: NSUserActivity?
    private var payload: Data?
    /// The label of the capture currently offered, for the Export card's status line.
    private(set) var offeredLabel: String?
    /// Called on the main actor when the Mac picked the capture up.
    var onContinued: (() -> Void)?

    var isOffering: Bool { activity != nil }

    /// Offers `capture` (complete .pbrcapture bytes) to the Mac until `stop()` or another offer replaces it.
    func offer(capture: Data, captureID: UUID, label: String) {
        stop()
        let activity = NSUserActivity(activityType: Self.activityType)
        activity.title = String(localized: "Continue “\(label)” on Mac")
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        activity.isEligibleForPrediction = false
        activity.supportsContinuationStreams = true
        activity.userInfo = Self.userInfo(captureID: captureID, label: label, byteCount: capture.count)
        activity.delegate = self
        self.activity = activity
        payload = capture
        offeredLabel = label
        activity.becomeCurrent()
    }

    func stop() {
        activity?.invalidate()
        activity = nil
        payload = nil
        offeredLabel = nil
    }

    nonisolated static func userInfo(captureID: UUID, label: String, byteCount: Int) -> [String: Any] {
        [Key.captureID: captureID.uuidString, Key.label: label, Key.byteCount: byteCount, Key.frameVersion: Frame.version]
    }
}

extension ContinueOnMac: NSUserActivityDelegate {
    nonisolated func userActivityWasContinued(_ userActivity: NSUserActivity) {
        Task { @MainActor in self.onContinued?() }
    }

    nonisolated func userActivity(_ userActivity: NSUserActivity, didReceive inputStream: InputStream,
                                  outputStream: OutputStream) {
        let sendable = UncheckedStreams(input: inputStream, output: outputStream)
        Task { @MainActor in
            guard let payload = self.payload else {
                sendable.input.close(); sendable.output.close()
                return
            }
            let frame = Frame.encode(payload)
            // Blocking writes on a utility thread; the streams arrive unopened and unscheduled.
            DispatchQueue.global(qos: .utility).async {
                StreamWriter.write(frame, to: sendable.output)
                sendable.input.close()
            }
        }
    }
}

/// Streams handed across threads once; nothing else touches them meanwhile.
private struct UncheckedStreams: @unchecked Sendable {
    let input: InputStream
    let output: OutputStream
}

enum StreamWriter {
    /// Writes all of `data` with blocking writes, then closes the stream. Returns false if the stream failed.
    @discardableResult
    static func write(_ data: Data, to stream: OutputStream, chunk: Int = 64 * 1024) -> Bool {
        stream.open()
        defer { stream.close() }
        var offset = 0
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return data.isEmpty }
            while offset < data.count {
                let written = stream.write(base + offset, maxLength: min(chunk, data.count - offset))
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }
}
