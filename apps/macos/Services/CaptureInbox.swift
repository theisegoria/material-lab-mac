import Foundation
import MaterialLabKit

/// Captures from the iPhone land in the app's inbox (Application Support/Material Lab/Inbox).
extension MaterialBundle {
    /// Validates and imports a capture file (Files/AirDrop path).
    static func importCapture(_ data: Data) throws -> MaterialSource {
        let inspection = try inspectCapture(data)
        guard !MaterialLibrary.inboxContains(inspection.captureID) else {
            throw MaterialBundleError.duplicateCapture
        }
        return try importInspected(inspection)
    }

    /// Writes an already-inspected capture to the inbox. The envelope and source image are
    /// staged in one hidden directory which is renamed into place in a single move, so an
    /// interrupted import never leaves a partially written inbox entry.
    static func importInspected(_ inspection: CaptureInspection) throws -> MaterialSource {
        try MaterialLibrary.prepareDirectories()
        let fm = FileManager.default
        let id = inspection.captureID.uuidString.lowercased()
        guard !MaterialLibrary.inboxContains(inspection.captureID) else {
            throw MaterialBundleError.duplicateCapture
        }
        let final = MaterialLibrary.inbox.appendingPathComponent(id, isDirectory: true)
        let temp = MaterialLibrary.inbox.appendingPathComponent(
            "\(MaterialLibrary.stagingPrefix)\(UUID().uuidString.lowercased())", isDirectory: true
        )
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        try inspection.sanitizedEnvelope.write(
            to: temp.appendingPathComponent(MaterialLibrary.inboxEnvelopeName), options: .atomic
        )
        try inspection.sourcePNG.write(
            to: temp.appendingPathComponent(MaterialLibrary.inboxImageName), options: .atomic
        )
        do {
            try fm.moveItem(at: temp, to: final)
        } catch {
            if fm.fileExists(atPath: final.path) { throw MaterialBundleError.duplicateCapture }
            throw error
        }
        return MaterialSource(
            id: "capture:\(id)",
            url: final.appendingPathComponent(MaterialLibrary.inboxImageName),
            semanticLabel: inspection.semanticLabel,
            category: inspection.category, origin: .cameraInbox,
            reviewStatus: "capture estimate",
            originalEnvelopeURL: final.appendingPathComponent(MaterialLibrary.inboxEnvelopeName)
        )
    }
}
