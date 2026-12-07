import SwiftUI
import CoreGraphics
import SonyCameraKit

/// Aspect crop applied to the live view. Cropping to a cinema ratio lets the frame fill an
/// ultrawide (21:9) monitor edge to edge instead of letterboxing a 3:2 or 16:9 feed.
public enum CropRatio: String, CaseIterable, Identifiable {
    case native, r16x9, r185, r200, r235, r239, r1x1, r4x5, r9x16
    public var id: String { rawValue }
    public var value: Double? {
        switch self {
        case .native: return nil
        case .r16x9: return 16.0 / 9.0
        case .r185: return 1.85
        case .r200: return 2.0
        case .r235: return 2.35
        case .r239: return 2.39
        case .r1x1: return 1.0
        case .r4x5: return 0.8
        case .r9x16: return 9.0 / 16.0
        }
    }
    public var label: String {
        switch self {
        case .native: return "NATIVE"
        case .r16x9: return "16:9"
        case .r185: return "1.85"
        case .r200: return "2.00"
        case .r235: return "2.35"
        case .r239: return "2.39"
        case .r1x1: return "1:1"
        case .r4x5: return "4:5"
        case .r9x16: return "9:16"
        }
    }
    public var menuTitle: String {
        switch self {
        case .native: return "Native (no crop)"
        case .r16x9: return "16:9"
        case .r185: return "1.85:1 Flat"
        case .r200: return "2.00:1 Univisium"
        case .r235: return "2.35:1 Scope"
        case .r239: return "2.39:1 Scope"
        case .r1x1: return "1:1 Square (feed)"
        case .r4x5: return "4:5 Portrait (feed)"
        case .r9x16: return "9:16 Vertical (Reels / Stories / TikTok)"
        }
    }
    public var next: CropRatio { let all = Self.allCases; return all[(all.firstIndex(of: self)! + 1) % all.count] }
}

@Observable
public final class OverlaySettings {
    public init() {}
    public var grid = true
    public var frameGuides = false
    public var centerMarker = true
    public var peaking = false
    public var zebra = false
    public var hideHUD = false
    public var zebraLevel: Double = 0.95
    public var crop: CropRatio = .native
    /// MetalFX spatial upscaling of the live view to the display resolution.
    public var enhanced = false
    /// Optional detail-recovery sharpening after upscaling (off = faithful).
    public var detail = false
    /// How the camera's feed is interpreted before macOS converts it to the display's own profile.
    public var feedColorSpace: FeedColorSpace = .sRGB
    public var falseColor = false
    public var waveform = false
    /// Project frame rate, used for shutter angle and the timecode frame counter.
    public var projectFPS = 24
    /// Picture profile set on the camera body (declared here so LOG/709 can apply the right conversion).
    public var profile: PictureProfile = .standard
    /// Apply the display LUT (709 view) instead of showing the log feed.
    public var lutOn = true
    public var customLUT: (data: Data, dimension: Int)?
    public var customLUTName: String?
    public var scope: ScopeKind = .none
    /// 2× centre magnification for focus checks.
    public var magnify = false
    public var showMenu = false
    public var cameraIndex = "A"
    public var reel = 1
    /// Display rotation in degrees for a camera mounted sideways (vertical shooting).
    public var rotation = 0
    public var modeResolver = ShootingModeResolver()
    public var shootingMode: ShootingMode { modeResolver.mode }
    public var reviewShowsRAW = false
    /// Guides (mobile guides sheet; the Mac keeps its own defaults).
    public var guideRatio: FrameGuideRatio = .r239
    public var safeAreas = false
    public var diagonals = false
    public var peakingColor: PeakingColor = .red
    public var showSharpnessMeter = true
    /// This device's camera: exposure readouts drawn over the bottom of the picture.
    public var phoneReadouts: Bool = UserDefaults.standard.object(forKey: "phoneReadouts") as? Bool ?? true {
        didSet { UserDefaults.standard.set(phoneReadouts, forKey: "phoneReadouts") }
    }
    /// This device's camera: the row of looks over the top of the picture.
    /// Reviewing a photo from this device's camera: the name, exposure, 100 % crop and focus marks. Off = the picture alone.
    public var phoneReviewDetails: Bool = UserDefaults.standard.object(forKey: "phoneReviewDetails") as? Bool ?? false {
        didSet { UserDefaults.standard.set(phoneReviewDetails, forKey: "phoneReviewDetails") }
    }
    /// This device's camera: a RAW beside each photo, and the photo developed from it. On unless turned off.
    public var phoneRAW: Bool = PhoneRAW.isOn {
        didSet { UserDefaults.standard.set(phoneRAW, forKey: PhoneRAW.key) }
    }
    public var phoneLooks: Bool = UserDefaults.standard.object(forKey: "phoneLooks") as? Bool ?? true {
        didSet { UserDefaults.standard.set(phoneLooks, forKey: "phoneLooks") }
    }
    /// Display-only mist look (0 off, 0.5 MIST1, 1 MIST2): highlights halo and skin softens on the
    /// monitor; the camera records clean. Remembered across launches.
    public var mist: Double = UserDefaults.standard.double(forKey: "mist") {
        didSet { UserDefaults.standard.set(mist, forKey: "mist") }
    }
    /// Shot assist advisories over the picture (Mac video monitor). Remembered across launches.
    public var assist: Bool = UserDefaults.standard.object(forKey: "assist") as? Bool ?? true {
        didSet { UserDefaults.standard.set(assist, forKey: "assist") }
    }

    /// Blur / exposure / grain strip on captured photos. Remembered across launches.
    public var qualityCheck: Bool = UserDefaults.standard.object(forKey: "qualityCheck") as? Bool ?? true {
        didSet { UserDefaults.standard.set(qualityCheck, forKey: "qualityCheck") }
    }

    /// The chosen look (nil = None). Remembered across launches.
    public var recipeID: String? = UserDefaults.standard.string(forKey: "recipe") {
        didSet { UserDefaults.standard.set(recipeID, forKey: "recipe") }
    }
    public var recipe: Recipe? { RecipeLibrary.recipe(id: recipeID) }

    /// The log conversion or loaded LUT, when that switch is on.
    private var displayLUT: (data: Data, dimension: Int)? {
        guard lutOn else { return nil }
        if let customLUT { return customLUT }
        if let d = LUTBuilder.cube(for: profile) { return (d, LUTBuilder.dimension) }
        return nil
    }

    /// The cube that should be applied to the feed right now, if any: the display LUT, with the chosen look laid over it.
    public var activeLUT: (data: Data, dimension: Int)? {
        guard let recipe else { return displayLUT }
        return (RecipeCube.build(recipe, over: displayLUT), RecipeCube.dimension)
    }
}

/// Colour interpretation of the live view. The pixel values never change; the tag tells macOS which
/// transfer curve and primaries they are in, and macOS converts to the connected display's ICC profile.
public enum FeedColorSpace: String, CaseIterable, Identifiable {
    case sRGB = "sRGB (camera JPEG, matches the camera's screen)"
    case rec709 = "Rec.709 video (BT.1886 gamma, grading-monitor look)"
    public var id: String { rawValue }
    public var short: String { self == .sRGB ? "sRGB" : "709" }
    public var cgColorSpace: CGColorSpace {
        self == .sRGB ? CGColorSpace(name: CGColorSpace.sRGB)! : CGColorSpace(name: CGColorSpace.itur_709)!
    }
}

public enum ScopeKind: String, CaseIterable, Identifiable {
    case none = "OFF", waveform = "WFM", parade = "RGB", histogram = "HIST", vector = "VEC"
    public var id: String { rawValue }
    public var next: ScopeKind { let a = Self.allCases; return a[(a.firstIndex(of: self)! + 1) % a.count] }
    public var title: String {
        switch self { case .none: return "Off"; case .waveform: return "Luma waveform"; case .parade: return "RGB parade"; case .histogram: return "RGB histogram"; case .vector: return "Vectorscope" }
    }
}

extension OverlaySettings {
    /// Dev hook for scripted screenshots: applies a comma-separated list of overlay tokens
    /// (`CINEMAHUD_OVERLAYS=peaking,waveform,crop=2.39`). The Mac and iOS apps both read it.
    public func applyDevFlags(_ spec: String) {
        for tok in spec.lowercased().split(separator: ",") {
            switch tok {
            case "peaking": peaking = true
            case "zebra": zebra = true
            case "grid": grid = true
            case "nogrid": grid = false
            case "guides": frameGuides = true
            case "hidehud": hideHUD = true
            case "enhanced": enhanced = true
            case "detail": detail = true
            case "rec709": feedColorSpace = .rec709
            case "false": falseColor = true
            case "waveform": scope = .waveform
            case "parade": scope = .parade
            case "hist": scope = .histogram
            case "vector": scope = .vector
            case "photo": modeResolver.toggle()
            case "menu": showMenu = true
            case "magnify": magnify = true
            case "rot90": rotation = 90
            case "slog3": profile = .pp8
            case "log": lutOn = false
            case "motion": NotificationCenter.default.post(name: .init("CinemaHUD.devMotion"), object: nil)
            default:
                if tok.hasPrefix("crop=") {
                    let v = tok.dropFirst(5)
                    crop = CropRatio.allCases.first { $0.label.lowercased() == v } ?? .native
                }
            }
        }
    }
}
