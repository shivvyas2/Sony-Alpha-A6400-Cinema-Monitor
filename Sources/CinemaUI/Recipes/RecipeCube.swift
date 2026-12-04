import Foundation
import simd

/// Turns a recipe's colour and tone values into a colour cube for `CIColorCube`. Pure arithmetic on
/// display (sRGB-encoded) values, so it is the same on every device and can be tested without one.
/// It follows what each Lightroom slider does; Adobe's own maths is not public, so it is close, not identical.
public enum RecipeCube {
    public static let dimension = 33

    /// The recipe as a cube. With `base` (a log → Rec.709 cube, say) the recipe is applied after it.
    public static func build(_ recipe: Recipe, over base: (data: Data, dimension: Int)? = nil) -> Data {
        let n = dimension
        var start: [Float]?
        if let base, base.dimension == n, base.data.count == n * n * n * 16 {
            start = base.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        let p = Prepared(recipe)
        var out = [Float](repeating: 1, count: n * n * n * 4)
        var i = 0
        let step = 1 / Float(n - 1)
        for b in 0 ..< n { for g in 0 ..< n { for r in 0 ..< n {
            let input = start.map { SIMD3($0[i], $0[i + 1], $0[i + 2]) } ?? SIMD3(Float(r) * step, Float(g) * step, Float(b) * step)
            let o = p.apply(input)
            out[i] = o.x; out[i + 1] = o.y; out[i + 2] = o.z
            i += 4
        } } }
        return Data(bytes: out, count: out.count * MemoryLayout<Float>.size)
    }

    /// One colour through the recipe (display values 0…1).
    public static func apply(_ recipe: Recipe, to c: SIMD3<Float>) -> SIMD3<Float> { Prepared(recipe).apply(c) }

    // MARK: The maths

    private static let bandCentres: [Float] = [0, 30, 60, 120, 180, 240, 280, 320]

    private struct Prepared {
        let gain: SIMD3<Float>
        let contrastPower: Float
        let highlights, shadows, whites, blacks: Float
        let bands: [(hue: Float, sat: Float, lum: Float)]
        let anyBand: Bool
        let vibrance, saturation: Float
        let grades: [SIMD3<Float>]      // shadows, midtones, highlights: colour offsets

        init(_ r: Recipe) {
            let dehaze = Float(r.dehaze) / 100
            // White balance and exposure act on light, so they are gains in linear.
            let t = Float(r.temperature) / 100, m = Float(r.tint) / 100
            var g = SIMD3<Float>(1 + 0.30 * t, 1 - 0.18 * m, 1 - 0.30 * t)
            g /= (0.2126 * g.x + 0.7152 * g.y + 0.0722 * g.z)       // keep brightness where it was
            gain = g * powf(2, Float(r.exposure))
            // Dehaze is, to the eye, contrast with deeper blacks and a little colour.
            contrastPower = powf(2, (Float(r.contrast) / 100 + 0.4 * dehaze) * 0.55)
            highlights = Float(r.highlights) / 100; shadows = Float(r.shadows) / 100
            whites = Float(r.whites) / 100; blacks = Float(r.blacks) / 100 - 0.3 * dehaze
            bands = Recipe.bandNames.map { name in
                let b = r.hsl[name] ?? Recipe.Band()
                return (Float(b.hue) / 100 * 30, Float(b.saturation) / 100, Float(b.luminance) / 100)
            }
            anyBand = bands.contains { $0.hue != 0 || $0.sat != 0 || $0.lum != 0 }
            vibrance = Float(r.vibrance) / 100
            saturation = Float(r.saturation) / 100 + 0.15 * dehaze
            grades = [r.gradeShadows, r.gradeMidtones, r.gradeHighlights].map { tone in
                let c = RecipeCube.rgb(hue: Float(tone.hue), s: 1, l: 0.5)
                return (c - (c.x + c.y + c.z) / 3) * Float(tone.saturation) / 100 * 0.30
            }
        }

        func apply(_ input: SIMD3<Float>) -> SIMD3<Float> {
            var c = simd_clamp(input, SIMD3(repeating: 0), SIMD3(repeating: 1))
            // 1. light: exposure and white balance
            if gain != SIMD3(repeating: 1) {
                var lin = SIMD3(RecipeCube.toLinear(c.x), RecipeCube.toLinear(c.y), RecipeCube.toLinear(c.z)) * gain
                let top = max(lin.x, max(lin.y, lin.z))
                if top > 0.8 {                                         // roll off instead of clipping to flat colour
                    let rolled = 0.8 + 0.2 * (1 - expf(-(top - 0.8) / 0.2))
                    lin *= rolled / top
                }
                c = SIMD3(RecipeCube.toDisplay(lin.x), RecipeCube.toDisplay(lin.y), RecipeCube.toDisplay(lin.z))
            }
            // 2. tone
            c = SIMD3(tone(c.x), tone(c.y), tone(c.z))
            // 3. per-colour hue, saturation and luminance
            if anyBand { c = mix(c) }
            // 4. vibrance and saturation
            if vibrance != 0 || saturation != 0 {
                let luma = RecipeCube.luma(c)
                let sat = max(c.x, max(c.y, c.z)) - min(c.x, min(c.y, c.z))
                let k = max(0, (1 + saturation) * (1 + vibrance * (1 - sat)))
                c = SIMD3(repeating: luma) + (c - luma) * k
            }
            // 5. colour grading
            let l = RecipeCube.luma(c)
            let ws = 1 - RecipeCube.smoothstep(0.0, 0.5, l), wh = RecipeCube.smoothstep(0.5, 1.0, l)
            c += grades[0] * ws + grades[1] * (1 - ws - wh) + grades[2] * wh
            return simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1))
        }

        private func tone(_ v: Float) -> Float {
            var x = min(1, max(0, v))
            if contrastPower != 1 {
                x = x < 0.5 ? 0.5 * powf(2 * x, contrastPower) : 1 - 0.5 * powf(2 * (1 - x), contrastPower)
            }
            if highlights != 0 { x += highlights * 0.20 * RecipeCube.smoothstep(0.35, 0.85, x) * (1 - 0.5 * RecipeCube.smoothstep(0.92, 1, x)) }
            if shadows != 0 { x += shadows * 0.20 * (1 - RecipeCube.smoothstep(0.15, 0.6, x)) * RecipeCube.smoothstep(0, 0.08, x) }
            if whites != 0 { x += whites * 0.12 * RecipeCube.smoothstep(0.6, 1, x) }
            if blacks != 0 { x += blacks * 0.12 * (1 - RecipeCube.smoothstep(0, 0.4, x)) }
            return min(1, max(0, x))
        }

        /// The eight colour ranges. A colour between two ranges takes a share of each; greys are left alone.
        private func mix(_ c: SIMD3<Float>) -> SIMD3<Float> {
            var (h, s, l) = RecipeCube.hsl(c)
            let colourful = RecipeCube.smoothstep(0.02, 0.15, s)
            guard colourful > 0 else { return c }
            var dh: Float = 0, ds: Float = 0, dl: Float = 0
            let centres = RecipeCube.bandCentres
            for i in 0 ..< centres.count {
                let lower = centres[(i + centres.count - 1) % centres.count], upper = centres[(i + 1) % centres.count]
                let d = RecipeCube.signedDegrees(from: centres[i], to: h)
                let span = d >= 0 ? RecipeCube.signedDegrees(from: centres[i], to: upper) : -RecipeCube.signedDegrees(from: centres[i], to: lower)
                let w = max(0, 1 - abs(d) / max(1, span))
                guard w > 0 else { continue }
                dh += bands[i].hue * w; ds += bands[i].sat * w; dl += bands[i].lum * w
            }
            h = (h + dh * colourful).truncatingRemainder(dividingBy: 360); if h < 0 { h += 360 }
            s = min(1, max(0, s * (1 + ds * colourful)))
            l = min(1, max(0, l + dl * 0.25 * colourful * s))
            return RecipeCube.rgb(hue: h, s: s, l: l)
        }
    }

    // MARK: Helpers

    static func toLinear(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4) }
    static func toDisplay(_ v: Float) -> Float { let x = min(1, max(0, v)); return x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1 / 2.4) - 0.055 }
    static func luma(_ c: SIMD3<Float>) -> Float { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
    /// Shortest way round the colour wheel from one hue to another, −180…180.
    static func signedDegrees(from a: Float, to b: Float) -> Float { var d = (b - a).truncatingRemainder(dividingBy: 360); if d > 180 { d -= 360 }; if d < -180 { d += 360 }; return d }

    static func hsl(_ c: SIMD3<Float>) -> (h: Float, s: Float, l: Float) {
        let mx = max(c.x, max(c.y, c.z)), mn = min(c.x, min(c.y, c.z)), l = (mx + mn) / 2, d = mx - mn
        guard d > 1e-6 else { return (0, 0, l) }
        let s = d / (1 - abs(2 * l - 1) + 1e-6)
        var h: Float
        if mx == c.x { h = ((c.y - c.z) / d).truncatingRemainder(dividingBy: 6) } else if mx == c.y { h = (c.z - c.x) / d + 2 } else { h = (c.x - c.y) / d + 4 }
        h *= 60; if h < 0 { h += 360 }
        return (h, min(1, s), l)
    }

    static func rgb(hue h: Float, s: Float, l: Float) -> SIMD3<Float> {
        let c = (1 - abs(2 * l - 1)) * s, hp = h / 60, x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
        let base: SIMD3<Float>
        switch Int(hp) % 6 {
        case 0: base = SIMD3(c, x, 0)
        case 1: base = SIMD3(x, c, 0)
        case 2: base = SIMD3(0, c, x)
        case 3: base = SIMD3(0, x, c)
        case 4: base = SIMD3(x, 0, c)
        default: base = SIMD3(c, 0, x)
        }
        return base + (l - c / 2)
    }
}
