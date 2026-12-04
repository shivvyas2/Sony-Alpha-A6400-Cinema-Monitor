import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Puts a recipe into a finished photo: the colour cube first, then the parts that need neighbouring
/// pixels (clarity, texture, glow, grain). The photo's own details (date, lens, orientation) are kept.
public enum RecipeRenderer {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// The picture with the recipe applied (no file handling), for previews and tests.
    public static func image(_ input: CIImage, recipe: Recipe) -> CIImage {
        let extent = input.extent
        let side = max(extent.width, extent.height)
        var image = input
        if let f = CIFilter(name: "CIColorCubeWithColorSpace") {
            f.setValue(RecipeCube.dimension, forKey: "inputCubeDimension")
            f.setValue(RecipeCube.build(recipe), forKey: "inputCubeData")
            f.setValue(sRGB, forKey: "inputColorSpace")
            f.setValue(image, forKey: kCIInputImageKey)
            image = f.outputImage ?? image
        }
        // Clarity: contrast between neighbourhoods. Texture: the same on fine detail. Negative softens.
        if recipe.clarity != 0 {
            image = image.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: side * 0.012, kCIInputIntensityKey: recipe.clarity / 100 * 0.55]).cropped(to: extent)
        }
        if recipe.texture != 0 {
            image = image.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: max(1.2, side * 0.0008), kCIInputIntensityKey: recipe.texture / 100 * 0.6]).cropped(to: extent)
        }
        if recipe.glow > 0 {
            // Only what is bright spreads: lights bloom, the rest stays crisp.
            let bright = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 2.2, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 2.2, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 2.2, w: 0), "inputBiasVector": CIVector(x: -1.3, y: -1.3, z: -1.3, w: 0)])
                .applyingFilter("CIColorClamp")
            let halo = bright.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: side * 0.014]).cropped(to: extent)
                .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: recipe.glow / 100 * 0.7)])
            image = halo.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: image]).cropped(to: extent)
        }
        if recipe.grainAmount > 0, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
            let amount = recipe.grainAmount / 100 * 0.55
            let scale = max(1, (0.6 + recipe.grainSize / 50) * side / 3000)
            // The three noise channels averaged to grey around mid-grey; overlaid, mid-grey changes nothing.
            // The generator's alpha is random too; laid over black first, or dividing by it throws white specks.
            let third = amount / 3
            let grey = noise.composited(over: CIImage(color: .black)).applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: third, y: third, z: third, w: 0), "inputGVector": CIVector(x: third, y: third, z: third, w: 0),
                "inputBVector": CIVector(x: third, y: third, z: third, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0.5 - amount / 2, y: 0.5 - amount / 2, z: 0.5 - amount / 2, w: 1)])
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .cropped(to: extent)
            image = grey.applyingFilter("CIOverlayBlendMode", parameters: [kCIInputBackgroundImageKey: image]).cropped(to: extent)
        }
        return image
    }

    /// A JPEG in, the same photo with the recipe out. nil if the data is not a picture.
    public static func render(jpeg data: Data, recipe: Recipe, quality: Double = 0.92) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let input = CIImage(data: data, options: [.applyOrientationProperty: false, .colorSpace: sRGB]) else { return nil }
        let output = image(input, recipe: recipe)
        guard let cg = context.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: sRGB) else { return nil }
        var properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        properties[kCGImageDestinationLossyCompressionQuality] = quality
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, properties as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
