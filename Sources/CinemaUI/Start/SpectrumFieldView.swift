import SwiftUI
import MetalKit
import simd

/// The start screen's colour field: a clean spectrum that drifts slowly on black and ripples like
/// water from each touch. `still` (Reduce Motion) draws one frame and ignores touches.
struct SpectrumFieldView: PlatformViewRepresentable {
    var ripples: SpectrumRipples
    var still: Bool
    /// Seconds on the same clock the ripples were stamped with.
    var clock: SpectrumClock

    func makeCoordinator() -> SpectrumRenderer { SpectrumRenderer(clock: clock) }

    private func makeView(_ renderer: SpectrumRenderer) -> MTKView {
        let v = MTKView(frame: .zero, device: renderer.device)
        v.colorPixelFormat = .bgra8Unorm
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        v.preferredFramesPerSecond = 60
        v.delegate = renderer
        apply(to: v, renderer)
        return v
    }

    private func apply(to v: MTKView, _ renderer: SpectrumRenderer) {
        renderer.ripples = ripples
        renderer.still = still
        v.enableSetNeedsDisplay = still
        v.isPaused = still
        if still {
            #if os(macOS)
            v.needsDisplay = true
            #else
            v.setNeedsDisplay()
            #endif
        }
    }

    #if os(macOS)
    func makeNSView(context: Context) -> MTKView { makeView(context.coordinator) }
    func updateNSView(_ v: MTKView, context: Context) { apply(to: v, context.coordinator) }
    static func dismantleNSView(_ v: MTKView, coordinator: SpectrumRenderer) { v.isPaused = true; v.delegate = nil }
    #else
    func makeUIView(context: Context) -> MTKView { makeView(context.coordinator) }
    func updateUIView(_ v: MTKView, context: Context) { apply(to: v, context.coordinator) }
    static func dismantleUIView(_ v: MTKView, coordinator: SpectrumRenderer) { v.isPaused = true; v.delegate = nil }
    #endif
}

/// One clock for the field and the touches that ripple it.
final class SpectrumClock: @unchecked Sendable {
    private let start = CACurrentMediaTime()
    var now: Double { CACurrentMediaTime() - start }
}

final class SpectrumRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private let clock: SpectrumClock
    var ripples = SpectrumRipples()
    var still = false

    private struct Uniforms {
        var resolution: SIMD2<Float> = .zero
        var time: Float = 0
        var scale: Float = 1
        var touches: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>,
                      SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
            = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    }

    init(clock: SpectrumClock) {
        self.clock = clock
        device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        super.init()
        guard let device, let lib = try? device.makeLibrary(source: Self.source, options: nil) else { return }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "spectrum_vertex")
        d.fragmentFunction = lib.makeFunction(name: "spectrum_fragment")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try? device.makeRenderPipelineState(descriptor: d)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        #if os(iOS)
        if view.window == nil { return }      // off screen: draw nothing
        #endif
        guard let pipeline, let queue, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue.makeCommandBuffer(), let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        var u = Uniforms()
        u.resolution = SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height))
        u.time = still ? 3.0 : Float(clock.now)
        let points = view.bounds.width
        u.scale = points > 0 ? Float(view.drawableSize.width / points) : 1
        let t = still ? SpectrumRipples().uniforms(now: 0) : ripples.uniforms(now: clock.now)
        u.touches = (t[0], t[1], t[2], t[3], t[4], t[5], t[6], t[7], t[8], t[9])
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    /// Ported from the approved prototype (`spectrum-live.html`); every constant is the prototype's.
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms { float2 resolution; float time; float scale; float3 touches[10]; };
    struct VOut { float4 position [[position]]; };

    vertex VOut spectrum_vertex(uint vid [[vertex_id]]) {
        float2 p[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
        VOut o; o.position = float4(p[vid], 0, 1); return o;
    }

    static float3 blob(float3 base, float3 c, float2 uv, float2 p, float r) {
        float w = exp(-dot(uv - p, uv - p) / (r * r));
        return mix(base, c, w);
    }

    fragment float4 spectrum_fragment(VOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float2 frag = in.position.xy;                  // origin top-left, as the touches are
        float2 uv = frag / u.resolution;
        float asp = u.resolution.x / u.resolution.y;
        float2 q = float2(uv.x * asp, uv.y);

        // water: each touch sends out a damped ring that bends the picture and catches light
        float2 bend = float2(0.0); float glint = 0.0;
        for (int i = 0; i < 10; i++) {
            float age = u.time - u.touches[i].z;
            if (age < 0.0 || age > 4.5) continue;
            float2 d = q - float2(u.touches[i].x * asp, u.touches[i].y);
            float r = length(d) + 1e-4;
            float front = age * 0.42;
            float env = exp(-age * 0.95) * (1.0 - smoothstep(front - 0.02, front + 0.10, r)) * smoothstep(0.0, 0.05, r + 0.03);
            float w = sin(34.0 * (r - front)) * env;
            bend += (d / r) * w * 0.022;
            glint += w * 0.5;
        }
        uv += bend;

        // slow flow: two layers of gentle warping so the colours drift and fold
        float t = u.time * 0.16;
        float2 f = uv;
        f += 0.07 * float2(sin(f.y * 3.1 + t * 1.3), cos(f.x * 2.7 - t));
        f += 0.045 * float2(cos(f.y * 5.3 - t * 0.8 + 1.7), sin(f.x * 4.9 + t * 1.1));
        float3 col = mix(float3(1.0, 0.35, 0.12), float3(1.0, 0.85, 0.66), smoothstep(0.0, 0.30, f.x));
        col = mix(col, float3(0.93, 0.96, 1.0), smoothstep(0.26, 0.52, f.x));
        col = mix(col, float3(0.29, 0.66, 1.0), smoothstep(0.50, 0.76, f.x));
        col = mix(col, float3(0.23, 0.25, 0.78), smoothstep(0.74, 1.02, f.x));
        col = blob(col, float3(0.74, 0.97, 0.82), f, float2(0.30 + 0.05 * sin(t * 1.7), 0.28 + 0.04 * cos(t * 1.3)), 0.30);
        col = blob(col, float3(0.13, 0.75, 1.0),  f, float2(0.78 + 0.04 * cos(t * 1.1), 0.34 + 0.05 * sin(t * 1.5)), 0.30);
        col = blob(col, float3(1.0, 0.54, 0.12),  f, float2(0.24 + 0.05 * cos(t * 1.4), 0.84 + 0.04 * sin(t * 0.9)), 0.30);
        col = blob(col, float3(0.49, 0.36, 0.94), f, float2(0.80 + 0.04 * sin(t * 1.2), 0.84 + 0.05 * cos(t * 1.6)), 0.30);
        col += glint * 0.16;

        // rounded field with a soft glowing edge on black
        float m = 22.0 * u.scale; float rad = 36.0 * u.scale;
        float2 hs = u.resolution * 0.5 - m;
        float2 dd = abs(frag - u.resolution * 0.5 - bend * u.resolution * 0.6) - hs + rad;
        float sd = length(max(dd, 0.0)) + min(max(dd.x, dd.y), 0.0) - rad;
        float inside = 1.0 - smoothstep(-1.5 * u.scale, 1.5 * u.scale, sd);
        float glow = exp(-max(sd, 0.0) / (9.0 * u.scale)) * 0.38;
        float3 outc = col * inside + col * glow * (1.0 - inside);
        return float4(clamp(outc, 0.0, 1.0), 1.0);
    }
    """
}
