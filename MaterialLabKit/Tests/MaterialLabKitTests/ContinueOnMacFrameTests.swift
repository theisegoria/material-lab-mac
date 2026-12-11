import CryptoKit
import Foundation
import Testing
@testable import MaterialLabKit

struct ContinueOnMacFrameTests {
    private func header(_ length: UInt64, magic: String = "MLCAP1") -> Data {
        var bytes = Data(magic.utf8)
        var bigEndian = length.bigEndian
        withUnsafeBytes(of: &bigEndian) { bytes.append(contentsOf: $0) }
        return bytes
    }

    @Test func testFrameRejectsWrongMagic() {
        #expect(throws: ContinueOnMacFrame.Failure.wrongMagic) {
            try ContinueOnMacFrame.payloadLength(header: header(1, magic: "MLCAP0"))
        }
    }

    @Test func testFrameRejectsZeroAndOversizeLength() {
        for length in [0, UInt64(MaterialBundle.maximumCaptureBytes) + 1, UInt64.max] {
            #expect(throws: ContinueOnMacFrame.Failure.invalidLength) {
                try ContinueOnMacFrame.read(from: InputStream(data: header(length)))
            }
        }
    }

    @Test func testTruncatedPayloadThrows() {
        #expect(throws: ContinueOnMacFrame.Failure.truncated) {
            try ContinueOnMacFrame.read(from: InputStream(data: header(4) + Data([1, 2, 3])))
        }
    }

    @Test func stalledFrameTimesOut() throws {
        var input: InputStream?
        var output: OutputStream?
        Stream.getBoundStreams(withBufferSize: 64, inputStream: &input, outputStream: &output)
        let reader = try #require(input)
        let writer = try #require(output)
        writer.open()
        defer { writer.close() }
        #expect(throws: ContinueOnMacFrame.Failure.timedOut) {
            try ContinueOnMacFrame.read(from: reader, timeout: .milliseconds(50))
        }
    }

    @Test func testValidFrameYieldsInspectedCapture() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = 128
        let image = try makeTestImage(size: size, in: folder)
        let material = try await MaterialEngine.derive(source: MaterialSource(imageURL: image),
                                                       recipe: MaterialEngine.defaultRecipe(for: .flat), size: size)
        let bundle = try MaterialBundle.export(material, into: folder)
        let names = ["albedo", "height", "normal", "roughness", "ao", "cavity", "convexity", "slope", "edge"]
        func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        var maps: [String: Any] = [:]
        for name in names {
            let bytes = try Data(contentsOf: bundle.appending(path: "\(name).png"))
            let format = name == "height" ? "r16_unorm_png" : name == "albedo" ? "rgba8_srgb_png" : "rgba8_linear_png"
            maps[name] = ["mime": "image/png", "base64": bytes.base64EncodedString(), "sha256": digest(bytes),
                          "width": size, "height": size, "pixelFormat": format] as [String: Any]
        }
        let source = try Data(contentsOf: image)
        let id = UUID()
        let envelope: [String: Any] = [
            "schemaVersion": 1, "bundleKind": "pbr-capture", "runtimeAdmitted": false,
            "captureId": id.uuidString, "semanticLabel": "Test stone", "category": "Stone",
            "algorithmVersion": "1.0.0",
            "recipe": ["preset": "flat", "heightPolarity": 1, "tileWrap": true, "bentNormal": false,
                       "heightStrength": 0.2, "roughnessBase": 0.5, "roughnessVariation": 0.2, "aoRadiusPixels": 4],
            "capture": ["capturedAt": "2026-12-11T00:00:00Z", "orientation": "up",
                        "colorProfile": "sRGB", "captureMode": "file",
                        "crop": ["topLeft": ["x": 0, "y": 0], "topRight": ["x": 1, "y": 0],
                                 "bottomLeft": ["x": 0, "y": 1], "bottomRight": ["x": 1, "y": 1]]],
            "derived": maps, "seamMetrics": ["albedoValueDelta": 0, "heightValueDelta": 0, "heightGradientDelta": 0],
            "sourceMime": "image/png", "sourceBase64": source.base64EncodedString(), "sourceSHA256": digest(source)
        ]
        let payload = try JSONSerialization.data(withJSONObject: envelope)
        let data = try ContinueOnMacFrame.read(from: InputStream(data: header(UInt64(payload.count)) + payload))
        let inspection = try MaterialBundle.inspectCapture(data)
        #expect(inspection.captureID == id)
        #expect(inspection.pixelWidth == size)
        #expect(inspection.pixelHeight == size)
        #expect(inspection.sourcePNG == source)
    }
}
