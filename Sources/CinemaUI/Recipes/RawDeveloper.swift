import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Develops a RAW from this device's camera into the finished picture. The camera's own JPEG is
/// sharpened and tone-mapped hard; developing the RAW ourselves keeps the merged, low-noise data and
/// gives it a calmer rendering, closer to what a camera body produces: less sharpening, less local
/// tone mapping, wide colour. The chosen look is then laid over that.
public enum RawDeveloper {
    /// How the RAW is rendered before any look. 1 = what the file asks for.
    public struct Rendering: Sendable, Equatable {
        /// Share of the file's local tone mapping kept: lower holds more of the scene's own contrast.
        public var localToneMap: Float = 0.7
        /// Share of the file's sharpening kept.
        public var sharpness: Float = 0.55
        public init() {}
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])
    public static let dng = "com.adobe.raw-image"
    private static let p3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// The developed picture, upright, before any look. nil if the data is not a RAW Core Image reads.
    /// `type`: the file's type identifier; Core Image needs it to read RAW from memory. The phone's RAW is a DNG.
    public static func image(raw data: Data, type: String = dng, rendering: Rendering = Rendering()) -> CIImage? {
        guard let f = CIRAWFilter(imageData: data, identifierHint: type) else { return nil }
        f.isGamutMappingEnabled = true
        if f.isLocalToneMapSupported { f.localToneMapAmount *= rendering.localToneMap }
        if f.isSharpnessSupported { f.sharpnessAmount *= rendering.sharpness }
        return f.outputImage
    }

    /// DNG data in, a Display P3 JPEG out with the look applied and the shot's details kept.
    public static func render(raw data: Data, type: String = dng, recipe: Recipe?, rendering: Rendering = Rendering(), quality: Double = 0.94) -> Data? {
        guard var output = image(raw: data, type: type, rendering: rendering) else { return nil }
        let extent = output.extent
        guard !extent.isInfinite, !extent.isEmpty else { return nil }
        if let recipe { output = RecipeRenderer.image(output, recipe: recipe) }
        guard let cg = context.createCGImage(output, from: extent, format: .RGBA8, colorSpace: p3) else { return nil }

        // Date, exposure and lens from the RAW; the pixels are already upright.
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality, kCGImagePropertyOrientation: 1]
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            if let exif = all[kCGImagePropertyExifDictionary] { properties[kCGImagePropertyExifDictionary] = exif }
            if let gps = all[kCGImagePropertyGPSDictionary] { properties[kCGImagePropertyGPSDictionary] = gps }
            if var tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                properties[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, properties as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
