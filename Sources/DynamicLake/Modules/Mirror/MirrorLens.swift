import AppKit
import CoreVideo
import Metal
import MetalKit
import SwiftUI

/// The camera picture drawn through a slab of glass: the middle is untouched,
/// and a band around the edge bends the picture inward, splits it into a
/// rainbow fringe, and catches light along a thin rim.
///
/// On opening, the whole picture starts as one thick, frosted lens (bulged,
/// split, a sheen sweeping across) and settles into that thin rim.
struct LensCameraView: NSViewRepresentable {
    let frames: FrameStore
    /// Picture corner radii, in points.
    let topRadius: CGFloat
    let bottomRadius: CGFloat

    func makeCoordinator() -> LensRenderer { LensRenderer(frames: frames) }

    func makeNSView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: LensRenderer.shared?.device)
        v.colorPixelFormat = .bgra8Unorm
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        v.framebufferOnly = true
        v.preferredFramesPerSecond = 30
        v.layer?.isOpaque = false
        v.delegate = context.coordinator
        context.coordinator.radii = (Float(topRadius), Float(bottomRadius))
        return v
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        context.coordinator.radii = (Float(topRadius), Float(bottomRadius))
    }

    static func dismantleNSView(_ nsView: MTKView, coordinator: LensRenderer) {
        nsView.isPaused = true
        nsView.delegate = nil
    }
}

/// Matches `Lens` in the shader (48 bytes).
private struct LensUniforms {
    var size: SIMD2<Float>
    var tex: SIMD2<Float>
    var rTop: Float
    var rBottom: Float
    var bezel: Float
    var warp: Float
    var dispersion: Float
    var scale: Float
    /// Each side of the view that hangs outside the island body (the top flares).
    var inset: Float
    /// 1 = the whole picture is glass (opening), 0 = just the rim.
    var glass: Float
}

private final class Keep: @unchecked Sendable {
    let value: Any
    init(_ value: Any) { self.value = value }
}

@MainActor
final class LensRenderer: NSObject, @preconcurrency MTKViewDelegate {
    /// Device, queue and pipeline, built once (the shader compiles at runtime).
    struct Shared {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pipeline: MTLRenderPipelineState
        let sampler: MTLSamplerState
    }

    static let shared: Shared? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        do {
            let lib = try device.makeLibrary(source: lensShader, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "lensVertex")
            d.fragmentFunction = lib.makeFunction(name: "lensFragment")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            let pipeline = try device.makeRenderPipelineState(descriptor: d)
            let sd = MTLSamplerDescriptor()
            sd.minFilter = .linear; sd.magFilter = .linear
            sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
            guard let sampler = device.makeSamplerState(descriptor: sd) else { return nil }
            return Shared(device: device, queue: queue, pipeline: pipeline, sampler: sampler)
        } catch {
            mirrorLog.error("lens shader: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }()

    private let frames: FrameStore
    private var cache: CVMetalTextureCache?
    private var lastSeq: UInt64 = 0
    private var lastSize: CGSize = .zero
    var radii: (Float, Float) = (12, 40) { didSet { lastSeq = 0 } }
    /// When the first camera frame was drawn: the glass settles from there,
    /// so it plays over the picture rather than over an empty slab.
    private var openedAt: CFTimeInterval?
    private static let settle: CFTimeInterval = 1.1

    /// Critically damped from 1 to 0 (no wobble), like the island's springs.
    private func glassAmount(now: CFTimeInterval) -> Float {
        guard let openedAt, !Motion.reduceMotion else { return 0 }
        let t = now - openedAt
        guard t < Self.settle else { return 0 }
        let w = 6.5
        return Float((1 + w * t) * exp(-w * t))
    }

    init(frames: FrameStore) {
        self.frames = frames
        super.init()
        if let device = Self.shared?.device {
            CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { lastSeq = 0 }

    func draw(in view: MTKView) {
        guard let shared = Self.shared, let cache,
              let (pb, seq) = frames.latest() else { return }
        let size = view.drawableSize
        let now = CACurrentMediaTime()
        let glass = glassAmount(now: now)
        // Nothing new to show: leave the last frame on screen (the opening
        // glass redraws every tick until it has settled).
        if seq == lastSeq, size == lastSize, glass == 0, openedAt != nil { return }
        guard size.width > 0, size.height > 0 else { return }

        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        var cvTex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .bgra8Unorm, w, h, 0, &cvTex)
        guard let cvTex, let tex = CVMetalTextureGetTexture(cvTex),
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmd = shared.queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        lastSeq = seq
        lastSize = size
        if openedAt == nil { openedAt = now }

        let scale = Float(size.width / max(1, view.bounds.width))
        var u = LensUniforms(
            size: SIMD2(Float(size.width), Float(size.height)),
            tex: SIMD2(Float(w), Float(h)),
            rTop: radii.0 * scale,
            rBottom: radii.1 * scale,
            bezel: 28 * scale,
            warp: 1.0,
            dispersion: 24 * scale,
            scale: scale,
            inset: radii.0 * scale,
            glass: openedAt == nil ? 1 : glass)
        enc.setRenderPipelineState(shared.pipeline)
        enc.setFragmentTexture(tex, index: 0)
        enc.setFragmentSamplerState(shared.sampler, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<LensUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        // The camera texture must outlive the GPU work that samples it.
        let keep = Keep(cvTex)
        cmd.addCompletedHandler { _ in _ = keep }
        cmd.present(drawable)
        cmd.commit()
    }
}

private let lensShader = """
#include <metal_stdlib>
using namespace metal;

struct Lens {
    float2 size;   // drawable, px
    float2 tex;    // camera frame, px
    float rTop;
    float rBottom;
    float bezel;   // width of the bent band, px
    float warp;    // how far the band pulls the picture in (fraction of bezel)
    float dispersion; // rainbow spread at the very edge, px
    float scale;
    float inset;   // view overhang on each side, under the top flares, px
    float glass;   // 1 = the whole picture is one thick lens, 0 = rim only
};

struct VOut { float4 pos [[position]]; };

vertex VOut lensVertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VOut o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return o;
}

// The island body: sides inset under the flares, rounded bottom corners,
// no top edge (it runs up under the menu bar). Negative inside.
static float sdShape(float2 p, constant Lens &L) {
    float2 hs = float2(L.size.x * 0.5 - L.inset, L.size.y);
    float2 q = p - float2(L.size.x * 0.5, 0.0);
    float r = L.rBottom;
    float2 d = abs(q) - hs + r;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r;
}

// Pixel -> camera uv: aspect-fill, mirrored.
static float2 camUV(float2 p, constant Lens &L) {
    float s = max(L.size.x / L.tex.x, L.size.y / L.tex.y);
    float2 t = (p - L.size * 0.5) / s + L.tex * 0.5;
    float2 uv = t / L.tex;
    uv.x = 1.0 - uv.x;
    return uv;
}

// Hue 0 (red) ... 1 (violet) as rgb.
static float3 spectrum(float w) {
    float h = w * 0.8;
    return saturate(float3(abs(h * 6.0 - 3.0) - 1.0,
                           2.0 - abs(h * 6.0 - 2.0),
                           2.0 - abs(h * 6.0 - 4.0)));
}

fragment float4 lensFragment(VOut in [[stage_in]],
                             constant Lens &L [[buffer(0)]],
                             texture2d<float> cam [[texture(0)]],
                             sampler smp [[sampler(0)]]) {
    float2 p = in.pos.xy;
    // Opaque right to the edge: the island's own clip rounds the corners,
    // so no half-transparent seam shows the dark backing through.
    float g = L.glass;
    float sd = sdShape(p, L);
    float d = max(-sd, 0.0);                     // px in from the edge
    // Opening: the bent band is much wider, so the whole face curves.
    float bezel = L.bezel * (1.0 + 2.5 * g);
    float t = saturate(1.0 - d / bezel);         // 1 at the edge, 0 inside
    if (t <= 0.0 && g <= 0.0) {
        return float4(cam.sample(smp, camUV(p, L)).rgb, 1.0);
    }

    // Outward normal from the distance field.
    float e = 1.0;
    float2 n = float2(sdShape(p + float2(e, 0), L) - sdShape(p - float2(e, 0), L),
                      sdShape(p + float2(0, e), L) - sdShape(p - float2(0, e), L));
    n = length(n) > 1e-4 ? normalize(n) : float2(0.0);

    // Lens profile: flat in the middle, curving hard at the rim.
    float bend = pow(t, 1.6);
    float2 base = p - n * (bezel * L.warp * (1.0 + 0.6 * g) * bend);

    // Opening: one big convex lens over the whole face, magnifying the
    // middle (a dome, so there is no seam down the centre).
    float2 c = L.size * 0.5;
    float2 hv = (p - c) / c;
    float dome = 0.24 * g * (1.0 - 0.45 * saturate(dot(hv, hv)));
    base -= (p - c) * dome;

    // Dispersion: each wavelength bends a little differently. While
    // opening, the samples also spread on a spiral, which frosts the glass.
    float3 col = float3(0.0), wsum = float3(0.0);
    const int N = 12;
    float frost = 9.0 * L.scale * g;
    for (int i = 0; i < N; i++) {
        float w = float(i) / float(N - 1);
        float3 k = spectrum(w);
        float2 q = base - n * (L.dispersion * bend * (w - 0.5) * 2.0);
        q -= (p - c) * (0.05 * g * (w - 0.5));
        float a = float(i) * 2.39996;
        q += float2(cos(a), sin(a)) * frost * sqrt((float(i) + 0.5) / float(N));
        col += cam.sample(smp, camUV(q, L)).rgb * k;
        wsum += k;
    }
    col /= max(wsum, float3(1e-3));

    // Light: key from the top-left, fill from the bottom-right
    // (y grows downward here).
    float2 key = normalize(float2(-0.6, -1.0));
    float2 fill = -key;
    float facing = 0.75 * max(dot(n, key), 0.0) + 0.4 * max(dot(n, fill), 0.0);
    float glow = pow(t, 3.0) * (0.10 + 0.35 * facing);
    // Thin bright rim right at the edge, tinted by its angle.
    float rimW = 1.6 * L.scale;
    float rim = exp(-d / rimW) * (0.35 + 0.65 * facing);
    float angle = atan2(n.y, n.x) / 6.2831853 + 0.5;
    float3 rimTint = mix(float3(1.0), spectrum(fract(angle * 2.0)), 0.7);
    // Iridescent bands just inside the rim, like light split by thick glass.
    float3 iris = spectrum(fract(d / (7.0 * L.scale) + angle * 2.0));
    float irisAmt = exp(-d / (6.0 * L.scale)) * (0.22 + 0.25 * facing);
    col += (1.0 - col) * glow;
    col += iris * irisAmt * 0.6;
    col += rimTint * rim * 0.55;

    if (g > 0.0) {
        // Milky body of the thick glass, lifting as it clears.
        col = mix(col, col * 0.86 + 0.1, 0.55 * g);
        // A sheen sweeping diagonally across as the glass settles.
        float2 uvn = p / L.size;
        float along = dot(uvn, normalize(float2(1.0, 0.55)));
        float pos = mix(1.45, -0.35, g);
        float sheen = exp(-pow((along - pos) / 0.13, 2.0)) * sin(3.14159 * g);
        col += (1.0 - col) * sheen * 0.32;
    }
    return float4(saturate(col), 1.0);
}
"""
