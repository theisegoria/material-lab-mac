import Foundation

/// A material-library preset suggested for a source from its file name and label ("red_brick_wall.jpg" → Red brick).
/// Only a suggestion: hosts show it and let the user apply or dismiss it, never apply it silently.
public struct PresetSuggestion: Hashable, Sendable {
    /// The suggested preset.
    public let preset: LibraryPreset
    /// The word in the name that led to it, lowercased ("brick", "teak").
    public let matchedWord: String

    /// Suggests the best library preset for a source, or nil when nothing in the names points to one.
    ///
    /// Matching works on words (split on punctuation, digits and camelCase; simple plurals folded):
    /// 1. a preset whose identifier words all appear ("polished_concrete" → polished-concrete), the most words winning;
    /// 2. word pairs that name a preset ("floor tile", "roof tile", "sheet metal");
    /// 3. single words for common materials and species ("brick", "teak", "stainless", "rust").
    /// Earlier names win ties, so pass the most specific first (label, then file name, then category).
    public static func suggest(names: [String]) -> PresetSuggestion? {
        let words = names.map(Self.words)
        let all = Set(words.joined())
        guard !all.isEmpty else { return nil }

        // 1. Every word of a preset identifier present.
        var best: (preset: LibraryPreset, parts: Int)?
        for preset in LibraryPreset.all {
            let parts = preset.id.split(separator: "-").map { fold(String($0)) }
            guard parts.allSatisfy(all.contains) else { continue }
            if parts.count > (best?.parts ?? 0) { best = (preset, parts.count) }
        }
        if let best, best.parts > 1 {
            return suggestion(best.preset.id, word: best.preset.id.replacingOccurrences(of: "-", with: " "))
        }

        // 2. Word pairs.
        for (pair, id) in pairs where all.contains(pair.0) && all.contains(pair.1) {
            return suggestion(id, word: "\(pair.0) \(pair.1)")
        }

        // A single-word identifier ("concrete", "slate", "copper") is as specific as a pair.
        if let best { return suggestion(best.preset.id, word: best.preset.id) }

        // 3. Single words, in name order, so the label's first material word decides; generic words ("wall",
        // "metal", "stone") only when no specific one is present ("wall_brick" is brick, not plaster).
        for pass in [false, true] {
            for name in words {
                for word in name where weak.contains(word) == pass {
                    if let id = synonyms[word] { return suggestion(id, word: word) }
                }
            }
        }
        return nil
    }

    /// Lowercased words of a name, camelCase split, digits dropped, simple plurals folded.
    static func words(_ name: String) -> [String] {
        var spaced = ""
        var previous: Character?
        for character in name {
            if character.isUppercase, let previous, previous.isLowercase { spaced.append(" ") }
            spaced.append(character)
            previous = character
        }
        return spaced.lowercased()
            .split { !$0.isLetter }
            .map { fold(String($0)) }
            .filter { $0.count > 1 }
    }

    /// "bricks" → "brick", "tiles" → "tile"; keeps "glass", "moss", "canvas" and short words.
    static func fold(_ word: String) -> String {
        guard word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("us"),
              !unfolded.contains(word) else { return word }
        if word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
        return String(word.dropLast())
    }

    private static let unfolded: Set<String> = ["canvas", "chassis", "atlas", "lens", "dies"]

    /// Words that name a family more than a material; used only when nothing more specific is in the names.
    private static let weak: Set<String> = ["wall", "paint", "painted", "metal", "metallic", "stone", "rock", "fabric",
                                            "cloth", "textile", "deck", "weathered", "render", "road", "earth", "beach",
                                            "silver", "gold", "hull", "masonry", "composite", "padding", "paper"]

    private static func suggestion(_ id: String, word: String) -> PresetSuggestion? {
        LibraryPreset.named(id).map { PresetSuggestion(preset: $0, matchedWord: word) }
    }

    /// Word pairs that name a preset whose identifier differs.
    private static let pairs: [((String, String), String)] = [
        (("floor", "tile"), "floor-tile"),
        (("matte", "tile"), "floor-tile"),
        (("roof", "tile"), "terracotta-roof"),
        (("painted", "brick"), "painted-brick"),
        (("painted", "sheet"), "painted-sheet-metal"),
        (("sheet", "metal"), "bare-sheet-metal"),
        (("sheet", "steel"), "bare-sheet-metal"),
        (("painted", "steel"), "painted-metal"),
        (("painted", "wall"), "plaster"),
        (("polished", "stone"), "polished-marble"),
        (("polished", "wood"), "varnished-wood"),
        (("concrete", "block"), "cinder-block"),
        (("stone", "wall"), "rubble-wall"),
        (("tree", "bark"), "bark"),
    ]

    /// Single words for common materials, species and finishes.
    private static let synonyms: [String: String] = {
        var table: [String: String] = [:]
        func add(_ id: String, _ words: [String]) { for word in words { table[fold(word)] = id } }
        add("red-brick", ["brick", "brickwork", "masonry"])
        add("cinder-block", ["cinder", "breeze", "cmu"])
        add("rubble-wall", ["rubble", "fieldstone", "flagstone"])
        add("cobblestone", ["cobble", "cobblestone", "sett", "paver", "paving"])
        add("slate", ["slate"])
        add("sandstone", ["sandstone", "limestone", "travertine"])
        add("polished-marble", ["marble", "granite", "quartz", "terrazzo"])
        add("terracotta-roof", ["terracotta"])
        add("roof-shingles", ["shingle", "roofing"])
        add("concrete", ["concrete", "cement", "beton"])
        add("plaster", ["plaster", "drywall", "wall", "paint", "painted"])
        add("stucco", ["stucco", "render", "roughcast"])
        add("asphalt", ["asphalt", "tarmac", "road", "bitumen"])
        add("ceramic-tile", ["tile", "tiling", "ceramic", "porcelain", "glazed", "mosaic", "subway"])
        add("wood-planks", ["wood", "wooden", "plank", "planking", "floorboard", "parquet", "hardwood", "teak", "oak",
                            "walnut", "maple", "pine", "ash", "birch", "cherry", "mahogany", "beech", "cedar", "spruce",
                            "larch", "elm", "bamboo", "deck", "decking", "laminate", "veneer"])
        add("varnished-wood", ["varnished", "lacquered", "varnish"])
        add("raw-wood", ["timber", "lumber", "plywood", "osb", "chipboard", "driftwood", "weathered"])
        add("bark", ["bark"])
        add("soil", ["soil", "dirt", "mud", "earth", "clay"])
        add("sand", ["sand", "beach", "dune"])
        add("gravel", ["gravel", "pebble", "rock", "rocks", "stone", "ballast"])
        add("grass", ["grass", "lawn", "turf"])
        add("moss", ["moss", "lichen"])
        add("canvas", ["canvas", "linen", "burlap", "hessian", "cotton", "fabric", "cloth", "textile"])
        add("denim", ["denim", "jean"])
        add("carpet", ["carpet", "rug", "felt", "wool"])
        add("leather", ["leather", "suede", "hide"])
        add("brushed-steel", ["steel", "stainless", "brushed", "aluminium", "aluminum", "chrome", "metal", "metallic",
                              "inox", "titanium", "silver", "nickel"])
        add("galvanized-steel", ["galvanized", "galvanised", "zinc"])
        add("diamond-plate", ["diamond", "treadplate", "checker", "checkerplate", "chequer"])
        add("copper", ["copper", "brass", "bronze", "gold"])
        add("rusted-steel", ["rust", "rusted", "rusty", "corroded", "corrosion", "oxidized", "oxidised", "patina"])
        add("painted-metal", ["enamel", "powdercoat", "powdercoated"])
        add("plastic", ["plastic", "acrylic", "pvc", "vinyl", "polymer", "abs"])
        add("rubber", ["rubber", "neoprene", "silicone"])
        add("cardboard", ["cardboard", "paper", "carton", "corrugated", "kraft"])
        add("riveted-plate", ["rivet", "riveted", "hull"])
        add("perforated-sheet", ["perforated", "perforation"])
        add("grating", ["grating", "grate", "grille", "mesh"])
        add("quilted-insulation", ["insulation", "quilted", "padding"])
        add("moulded-tile", ["moulded", "molded", "composite"])
        return table
    }()
}

public extension MaterialSource {
    /// The library preset this source's label, file name and category point to, if any.
    var presetSuggestion: PresetSuggestion? {
        PresetSuggestion.suggest(names: [semanticLabel, url.deletingPathExtension().lastPathComponent, category])
    }
}
