import Darwin
import Foundation
import Testing
@testable import MaterialLabKit

struct ExportMemoryTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MATERIALLAB_4K"] == "1"))
    func fourKExportMemory() async throws {
        _ = try await measureExport(size: 4096)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MATERIALLAB_8K"] == "1"))
    func eightKExportStaysWithinBudget() async throws {
        let peak = try await measureExport(size: 8192)
        // Includes the process and all 11 exported maps (see docs/STATUS.md).
        let budget: Int64 = 5 * 1024 * 1024 * 1024
        #expect(peak <= budget, "8K export exceeded its 5 GiB physical footprint budget")
    }

    private func measureExport(size: Int) async throws -> Int64 {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = try makeTestImage(size: 512, in: folder)
        let preset = try #require(LibraryPreset.named("bare-sheet-metal"))
        var recipe = MaterialRecipe.library(preset)
        recipe.bentNormalEnabled = true
        let clock = ContinuousClock()
        let start = clock.now
        let material = try await MaterialEngine.derive(source: MaterialSource(imageURL: image), recipe: recipe, size: size)
        let bundle = try MaterialBundle.export(material, into: folder)
        let data = try Data(contentsOf: bundle.appending(path: "manifest.json"))
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let maps = try #require(manifest["maps"] as? [String: [String: Any]])
        let expected: Set<String> = ["albedo", "ao", "bent_normal", "cavity", "convexity", "edge",
                                     "height", "normal", "orm", "roughness", "slope"]
        try #require(Set(maps.keys) == expected)
        for (role, map) in maps {
            try #require(map["width"] as? Int == size && map["height"] as? Int == size, "Wrong size for \(role)")
            let name = try #require(map["file"] as? String)
            try #require(FileManager.default.fileExists(atPath: bundle.appending(path: name).path))
        }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        try #require(result == KERN_SUCCESS)
        try #require(info.ledger_phys_footprint_peak > 0)
        print("export \(size) resident_peak_bytes=\(info.resident_size_peak) footprint_peak_bytes=\(info.ledger_phys_footprint_peak) wall=\(start.duration(to: clock.now))")
        return info.ledger_phys_footprint_peak
    }
}
