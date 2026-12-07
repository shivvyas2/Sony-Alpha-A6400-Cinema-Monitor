import Foundation

/// A look, as data: the same kind of values a Lightroom edit holds. Colour and tone values are baked
/// into a colour cube and shown live; clarity, texture, grain and glow need neighbouring pixels and are
/// applied to the saved photo only.
public struct Recipe: Codable, Sendable, Equatable, Identifiable {
    /// Hue shift, saturation and luminance for one colour range, each −100…100.
    public struct Band: Codable, Sendable, Equatable {
        public var hue: Double, saturation: Double, luminance: Double
        public init(hue: Double = 0, saturation: Double = 0, luminance: Double = 0) { self.hue = hue; self.saturation = saturation; self.luminance = luminance }
    }
    /// A colour pushed into one tonal range: hue 0…360, saturation 0…100.
    public struct Tone: Codable, Sendable, Equatable {
        public var hue: Double, saturation: Double
        public init(hue: Double = 0, saturation: Double = 0) { self.hue = hue; self.saturation = saturation }
    }

    public static let bandNames = ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"]

    public var id: String
    public var name: String
    /// Stops.
    public var exposure: Double = 0
    // −100…100, as in Lightroom.
    public var contrast: Double = 0, highlights: Double = 0, shadows: Double = 0, whites: Double = 0, blacks: Double = 0
    /// + warmer / − cooler, and + magenta / − green.
    public var temperature: Double = 0, tint: Double = 0
    public var vibrance: Double = 0, saturation: Double = 0, dehaze: Double = 0
    /// Keyed by `bandNames`.
    public var hsl: [String: Band] = [:]
    public var gradeShadows = Tone(), gradeMidtones = Tone(), gradeHighlights = Tone()
    // Saved photo only.
    public var clarity: Double = 0, texture: Double = 0, grainAmount: Double = 0, grainSize: Double = 25, glow: Double = 0

    public init(id: String, name: String) { self.id = id; self.name = name }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        func n(_ k: CodingKeys) throws -> Double { try c.decodeIfPresent(Double.self, forKey: k) ?? 0 }
        exposure = try n(.exposure); contrast = try n(.contrast); highlights = try n(.highlights); shadows = try n(.shadows)
        whites = try n(.whites); blacks = try n(.blacks); temperature = try n(.temperature); tint = try n(.tint)
        vibrance = try n(.vibrance); saturation = try n(.saturation); dehaze = try n(.dehaze)
        hsl = try c.decodeIfPresent([String: Band].self, forKey: .hsl) ?? [:]
        gradeShadows = try c.decodeIfPresent(Tone.self, forKey: .gradeShadows) ?? Tone()
        gradeMidtones = try c.decodeIfPresent(Tone.self, forKey: .gradeMidtones) ?? Tone()
        gradeHighlights = try c.decodeIfPresent(Tone.self, forKey: .gradeHighlights) ?? Tone()
        clarity = try n(.clarity); texture = try n(.texture); grainAmount = try n(.grainAmount); glow = try n(.glow)
        grainSize = try c.decodeIfPresent(Double.self, forKey: .grainSize) ?? 25
    }

    /// True when the saved photo needs more than the colour cube.
    public var hasSpatialWork: Bool { clarity != 0 || texture != 0 || grainAmount > 0 || glow > 0 }
}

/// The recipes that ship with the app. Values were set by hand from the owner's Lightroom edits,
/// grouped by look; each is subject to the owner's sign-off against their own edit of a similar scene.
public enum RecipeLibrary {
    public static let all: [Recipe] = {
        do { return try JSONDecoder().decode([Recipe].self, from: Data(json.utf8)) }
        catch { assertionFailure("Recipes do not decode: \(error)"); return [] }
    }()

    public static func recipe(id: String?) -> Recipe? { id.flatMap { id in all.first { $0.id == id } } }

    static let json = """
    [
      {"id": "night-amber", "name": "Night Amber",
       "exposure": 0, "contrast": 40, "highlights": -45, "shadows": 25, "whites": 10, "blacks": -18,
       "temperature": 8, "tint": 8, "vibrance": 10, "saturation": 5,
       "hsl": {"orange": {"hue": 0, "saturation": 25, "luminance": 8}, "yellow": {"hue": -25, "saturation": -20, "luminance": 0},
               "aqua": {"hue": -20, "saturation": -40, "luminance": 0}, "blue": {"hue": 0, "saturation": -25, "luminance": -12},
               "purple": {"hue": 0, "saturation": -60, "luminance": 0}, "magenta": {"hue": 0, "saturation": -70, "luminance": 0}},
       "gradeShadows": {"hue": 185, "saturation": 22}, "gradeHighlights": {"hue": 38, "saturation": 16},
       "clarity": 20, "texture": 12, "glow": 25, "grainAmount": 10},

      {"id": "blue-hour", "name": "Blue Hour",
       "exposure": 0.1, "contrast": 30, "highlights": -30, "shadows": 15, "whites": 15, "blacks": -8,
       "temperature": -22, "tint": 10, "vibrance": 15,
       "hsl": {"orange": {"hue": 0, "saturation": 25, "luminance": 5}, "yellow": {"hue": -15, "saturation": 10, "luminance": 0},
               "blue": {"hue": -8, "saturation": 30, "luminance": 0}, "purple": {"hue": 0, "saturation": -20, "luminance": 0}},
       "gradeShadows": {"hue": 235, "saturation": 18}, "gradeHighlights": {"hue": 40, "saturation": 8},
       "clarity": 10, "texture": 20, "glow": 15},

      {"id": "golden", "name": "Golden",
       "exposure": 0, "contrast": 35, "highlights": -35, "shadows": -8, "whites": 25, "blacks": -15,
       "temperature": 18, "tint": 8, "vibrance": 30, "saturation": 5,
       "hsl": {"orange": {"hue": -12, "saturation": 25, "luminance": 0}, "yellow": {"hue": -30, "saturation": 30, "luminance": 0},
               "green": {"hue": -40, "saturation": -10, "luminance": 0}, "blue": {"hue": 0, "saturation": -20, "luminance": 0}},
       "gradeShadows": {"hue": 25, "saturation": 10}, "gradeMidtones": {"hue": 50, "saturation": 10}, "gradeHighlights": {"hue": 45, "saturation": 20},
       "clarity": 20, "texture": 5, "glow": 20},

      {"id": "overcast", "name": "Overcast",
       "contrast": 15, "highlights": -45, "shadows": 0, "whites": 25, "blacks": -10,
       "temperature": -5, "tint": 5, "vibrance": 5,
       "hsl": {"red": {"hue": -20, "saturation": 30, "luminance": -15}, "orange": {"hue": 0, "saturation": 15, "luminance": 0},
               "yellow": {"hue": -10, "saturation": 38, "luminance": -15}, "green": {"hue": 0, "saturation": -20, "luminance": 0},
               "aqua": {"hue": -25, "saturation": -30, "luminance": 0}, "blue": {"hue": -15, "saturation": -35, "luminance": -8}},
       "gradeShadows": {"hue": 195, "saturation": 10},
       "clarity": 5, "texture": 18, "grainAmount": 12, "grainSize": 25},

      {"id": "daylight", "name": "Daylight",
       "exposure": 0, "contrast": 18, "highlights": -20, "shadows": -5, "whites": 5, "blacks": 0,
       "temperature": -3, "tint": 6, "vibrance": 18, "saturation": 8, "dehaze": 10,
       "hsl": {"red": {"hue": -30, "saturation": 30, "luminance": -15}, "orange": {"hue": -15, "saturation": 18, "luminance": 12},
               "yellow": {"hue": -8, "saturation": 15, "luminance": 10}, "green": {"hue": 0, "saturation": -5, "luminance": -8},
               "aqua": {"hue": -5, "saturation": -30, "luminance": -20}, "blue": {"hue": 5, "saturation": 20, "luminance": 0}},
       "clarity": 18, "texture": 22},

      {"id": "mono", "name": "Mono",
       "contrast": 30, "highlights": -15, "shadows": 10, "whites": 20, "blacks": -15, "saturation": -100,
       "hsl": {"orange": {"hue": 0, "saturation": 0, "luminance": 10}, "yellow": {"hue": 0, "saturation": 0, "luminance": 10},
               "blue": {"hue": 0, "saturation": 0, "luminance": -30}},
       "clarity": 25, "texture": 10, "grainAmount": 18, "grainSize": 30},

      {"id": "chrome", "name": "Chrome",
       "contrast": 22, "highlights": -30, "shadows": -6, "whites": 0, "blacks": -12,
       "temperature": 3, "tint": -2, "vibrance": -12, "saturation": -14,
       "hsl": {"red": {"hue": 4, "saturation": -8, "luminance": -6}, "orange": {"hue": 0, "saturation": -6, "luminance": 2},
               "yellow": {"hue": -6, "saturation": -18, "luminance": -4}, "green": {"hue": 10, "saturation": -28, "luminance": -10},
               "aqua": {"hue": 8, "saturation": -22, "luminance": -8}, "blue": {"hue": -10, "saturation": -24, "luminance": -14},
               "magenta": {"hue": 0, "saturation": -20, "luminance": 0}},
       "gradeShadows": {"hue": 190, "saturation": 9}, "gradeHighlights": {"hue": 48, "saturation": 7},
       "clarity": 8, "texture": -4, "grainAmount": 8, "grainSize": 22},

      {"id": "true", "name": "True",
       "contrast": 10, "highlights": -18, "shadows": 8, "whites": 4, "blacks": -4,
       "temperature": -2, "tint": 0, "vibrance": 6, "saturation": 0,
       "hsl": {"orange": {"hue": 0, "saturation": -4, "luminance": 3}, "green": {"hue": 4, "saturation": -6, "luminance": 0},
               "blue": {"hue": 0, "saturation": 6, "luminance": -4}},
       "texture": 4},

      {"id": "portrait", "name": "Portrait",
       "exposure": 0.08, "contrast": 12, "highlights": -28, "shadows": 12, "whites": 6, "blacks": -6,
       "temperature": 7, "tint": 5, "vibrance": 10, "saturation": 2,
       "hsl": {"red": {"hue": 6, "saturation": 10, "luminance": 2}, "orange": {"hue": -4, "saturation": 8, "luminance": 8},
               "yellow": {"hue": -8, "saturation": -6, "luminance": 4}, "green": {"hue": -6, "saturation": -10, "luminance": 0},
               "blue": {"hue": 0, "saturation": -6, "luminance": 0}},
       "gradeHighlights": {"hue": 40, "saturation": 6},
       "clarity": -6, "texture": -10, "glow": 6},

      {"id": "vivid", "name": "Vivid",
       "contrast": 30, "highlights": -22, "shadows": 4, "whites": 14, "blacks": -16,
       "temperature": 0, "tint": 3, "vibrance": 30, "saturation": 8, "dehaze": 8,
       "hsl": {"red": {"hue": 0, "saturation": 8, "luminance": -4}, "orange": {"hue": 0, "saturation": 4, "luminance": 2},
               "yellow": {"hue": 6, "saturation": 16, "luminance": 4}, "green": {"hue": 8, "saturation": 24, "luminance": -6},
               "aqua": {"hue": 0, "saturation": 12, "luminance": -6}, "blue": {"hue": 4, "saturation": 26, "luminance": -12}},
       "clarity": 16, "texture": 14}
    ]
    """
}
