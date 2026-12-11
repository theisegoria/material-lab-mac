import Foundation
import MaterialLabKit

@MainActor
final class ContinueOnMacReceiver {
    static let activityType = "io.materiallab.capture.continue-on-mac"

    private var receivedStreams = false

    func receive(_ activity: NSUserActivity,
                 completion: @escaping @MainActor @Sendable (Result<CaptureInspection, Error>) -> Void) {
        let timeout = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard !receivedStreams else { return }
            receivedStreams = true
            completion(.failure(ContinueOnMacFrame.Failure.timedOut))
        }
        activity.getContinuationStreams { input, output, error in
            let streams = Streams(input: input, output: output)
            Task { @MainActor in
                guard !self.receivedStreams else {
                    streams.input?.close()
                    streams.output?.close()
                    return
                }
                self.receivedStreams = true
                timeout.cancel()
                guard let input = streams.input else {
                    streams.output?.close()
                    completion(.failure(error ?? ContinueOnMacFrame.Failure.streamFailed))
                    return
                }
                let streams = OpenableStreams(input: input, output: streams.output)
                let result = await Task.detached(priority: .userInitiated) {
                    defer { streams.output?.close() }
                    return Result {
                        let data = try ContinueOnMacFrame.read(from: streams.input)
                        return try MaterialBundle.inspectCapture(data)
                    }
                }.value
                completion(result)
            }
        }
    }

    private struct Streams: @unchecked Sendable {
        let input: InputStream?
        let output: OutputStream?
    }

    private struct OpenableStreams: @unchecked Sendable {
        let input: InputStream
        let output: OutputStream?
    }
}
