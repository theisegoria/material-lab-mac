// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import Foundation
import Testing
@testable import MaterialLabKit

struct PresetSuggestionTests {
    private func suggested(_ names: String...) -> String? { PresetSuggestion.suggest(names: names)?.preset.id }

    @Test func mapsCommonMaterialWordsToLibraryPresets() {
        #expect(suggested("brick") == "red-brick")
        #expect(suggested("Old_Bricks_04") == "red-brick")
        #expect(suggested("teak-floor") == "wood-planks")
        #expect(suggested("wood") == "wood-planks")
        #expect(suggested("oak planks 2k") == "wood-planks")
        #expect(suggested("tile") == "ceramic-tile")
        #expect(suggested("bathroom_tiles") == "ceramic-tile")
        #expect(suggested("floor tile") == "floor-tile")
        #expect(suggested("tiles_floor_grey") == "floor-tile")
        #expect(suggested("steel") == "brushed-steel")
        #expect(suggested("steel_sheet") == "bare-sheet-metal")
        #expect(suggested("stainless") == "brushed-steel")
        #expect(suggested("brushed_aluminium") == "brushed-steel")
        #expect(suggested("concrete") == "concrete")
        #expect(suggested("marble") == "polished-marble")
        #expect(suggested("RustyMetalPlate") == "rusted-steel")
        #expect(suggested("canvas") == "canvas")
    }

    @Test func fullIdentifiersBeatSingleWords() {
        #expect(suggested("polished_concrete_floor") == "polished-concrete")
        #expect(suggested("painted brick wall") == "painted-brick")
        #expect(suggested("diamond-plate") == "diamond-plate")
        #expect(suggested("RedBrick") == "red-brick")
        #expect(suggested("concrete block") == "cinder-block")
    }

    @Test func specificWordsBeatGenericOnes() {
        #expect(suggested("wall_brick") == "red-brick")
        #expect(suggested("metal_copper") == "copper")
        #expect(suggested("stone wall") == "rubble-wall")
        #expect(suggested("painted_wall") == "plaster")
    }

    @Test func earlierNamesWin() {
        // The label is passed before the file name.
        #expect(suggested("walnut", "IMG_brick") == "wood-planks")
        #expect(suggested("IMG_2041", "concrete_wall.jpg", "uncategorized") == "concrete")
    }

    @Test func returnsNothingWithoutAMaterialWord() {
        #expect(suggested("IMG_2041") == nil)
        #expect(suggested("photo", "uncategorized") == nil)
        #expect(suggested("") == nil)
    }

    @Test func reportsTheMatchedWord() {
        #expect(PresetSuggestion.suggest(names: ["Bricks_02"])?.matchedWord == "brick")
        #expect(PresetSuggestion.suggest(names: ["teak"])?.matchedWord == "teak")
        #expect(PresetSuggestion.suggest(names: ["floor_tiles"])?.matchedWord == "floor tile")
    }

    @Test func everySuggestedIdentifierExistsInTheLibrary() {
        // Every table entry must name a real preset, or the suggestion silently disappears.
        for word in ["brick", "cinder", "rubble", "cobble", "slate", "sandstone", "marble", "terracotta", "shingle",
                     "concrete", "plaster", "stucco", "asphalt", "tile", "wood", "varnished", "timber", "bark", "soil",
                     "sand", "gravel", "grass", "moss", "canvas", "denim", "carpet", "leather", "steel", "galvanized",
                     "diamond", "copper", "rust", "enamel", "plastic", "rubber", "cardboard", "rivet", "perforated",
                     "grating", "insulation", "moulded"] {
            #expect(suggested(word) != nil, "\(word)")
        }
    }

    @Test func wordSplittingFoldsPluralsAndCamelCase() {
        #expect(PresetSuggestion.words("RustyMetal_Plates-04") == ["rusty", "metal", "plate"])
        #expect(PresetSuggestion.fold("glass") == "glass")
        #expect(PresetSuggestion.fold("canvas") == "canvas")
        #expect(PresetSuggestion.fold("pebbles") == "pebble")
    }
}

struct NativeDetailRecipeTests {
    @Test func automaticNativeDetailIsOnlyForLargeExports() {
        let recipe = MaterialRecipe()
        #expect(recipe.nativeDetail == nil)
        #expect(recipe.nativeDetail(atSize: 1024) == 0)
        #expect(recipe.nativeDetail(atSize: 2048) == 0)
        #expect(recipe.nativeDetail(atSize: 4096) == 0.6)
        #expect(recipe.nativeDetail(atSize: 8192) == 0.6)
        var manual = recipe
        manual.nativeDetail = 0.3
        #expect(manual.nativeDetail(atSize: 2048) == 0.3)
        manual.nativeDetail = 0
        #expect(manual.nativeDetail(atSize: 8192) == 0)
        manual.nativeDetail = 4
        #expect(manual.nativeDetail(atSize: 4096) == 1)
    }

    @Test func savedRecipesKeepNativeDetail() throws {
        var recipe = MaterialEngine.defaultRecipe(for: .stone)
        recipe.nativeDetail = 0.35
        let saved = SavedRecipe(name: "Detail", recipe: recipe)
        let decoded = try JSONDecoder().decode(SavedRecipe.self, from: JSONEncoder().encode(saved))
        #expect(decoded.recipe.nativeDetail == 0.35)
        // Automatic is not written, and an older recipe without the key decodes as automatic.
        let automatic = try JSONEncoder().encode(MaterialEngine.defaultRecipe(for: .stone))
        #expect(!String(decoding: automatic, as: UTF8.self).contains("nativeDetail"))
        #expect(try JSONDecoder().decode(MaterialRecipe.self, from: automatic).nativeDetail == nil)
    }

    @Test func manifestsRecordNativeDetailOnlyWhenApplied() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = MaterialSource(imageURL: try makeTestImage(size: 128, in: folder))
        func manifestRecipe(_ recipe: MaterialRecipe) async throws -> [String: Any] {
            let material = try await MaterialEngine.derive(source: source, recipe: recipe, size: 128)
            let bundle = try MaterialBundle.export(material, into: folder)
            let data = try Data(contentsOf: bundle.appendingPathComponent("manifest.json"))
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require(object["recipe"] as? [String: Any])
        }
        // Automatic at a small size: nothing applied, nothing written (1.6.0 manifests unchanged).
        #expect(try await manifestRecipe(MaterialEngine.defaultRecipe(for: .stone))["native_detail"] == nil)
        var explicit = MaterialEngine.defaultRecipe(for: .stone)
        explicit.nativeDetail = 0.5
        let written = try await manifestRecipe(explicit)["native_detail"] as? Double
        #expect(written == 0.5)
    }
}
