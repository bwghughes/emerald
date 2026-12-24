import SwiftUI
import Metal
import MetalKit
import QuartzCore
import simd
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

// MARK: - Shader Kind & Uniform Layout

public enum EmeraldMetalEffectKind: String, CaseIterable, Sendable {
    case ambientAura
    case gemFacet
    case iridescentRim
    case liquidSheen

    public var fragmentFunctionName: String {
        switch self {
        case .ambientAura: return "emeraldAmbientAuraFragment"
        case .gemFacet: return "emeraldGemFacetFragment"
        case .iridescentRim: return "emeraldIridescentRimFragment"
        case .liquidSheen: return "emeraldLiquidSheenFragment"
        }
    }
}

struct EmeraldMetalUniforms {
    var resolution: SIMD2<Float>
    var time: Float
    var intensity: Float
    var darkMode: Float
    var cornerRadius: Float
    var lineWidth: Float
    var active: Float
}

public struct EmeraldMetalSurfaceConfig: Equatable, Sendable {
    public var kind: EmeraldMetalEffectKind
    public var intensity: Float
    public var isActive: Bool
    public var isDarkMode: Bool
    public var cornerRadius: Float
    public var lineWidth: Float
    public var isAnimated: Bool
    public var targetFPS: Int
    public var staticPhase: Float

    public init(
        kind: EmeraldMetalEffectKind,
        intensity: Float = 0.5,
        isActive: Bool = false,
        isDarkMode: Bool = false,
        cornerRadius: Float = 12,
        lineWidth: Float = 1.75,
        isAnimated: Bool = true,
        targetFPS: Int = 24,
        staticPhase: Float = 0.85
    ) {
        self.kind = kind
        self.intensity = intensity
        self.isActive = isActive
        self.isDarkMode = isDarkMode
        self.cornerRadius = cornerRadius
        self.lineWidth = lineWidth
        self.isAnimated = isAnimated
        self.targetFPS = targetFPS
        self.staticPhase = staticPhase
    }
}

// MARK: - Embedded MSL 2.4+ Runtime Shader Library Source

public enum EmeraldMetalShaderSource {
    public static let vertexFunctionName = "emeraldFullscreenVertex"

    public static let fragmentFunctionNames: [String] = EmeraldMetalEffectKind.allCases.map(\.fragmentFunctionName)

    public static let mslSource: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct EmeraldUniforms {
        float2 resolution;
        float time;
        float intensity;
        float darkMode;
        float cornerRadius;
        float lineWidth;
        float active;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex VertexOut emeraldFullscreenVertex(uint vertexID [[vertex_id]]) {
        // Full-screen oversized triangle (zero vertex buffer allocations)
        constexpr float2 positions[3] = {
            float2(-1.0, -1.0),
            float2( 3.0, -1.0),
            float2(-1.0,  3.0)
        };
        float2 pos = positions[vertexID];
        VertexOut out;
        out.position = float4(pos, 0.0, 1.0);
        // Top-left origin UV matching SwiftUI logical coordinates
        out.uv = float2((pos.x + 1.0) * 0.5, (1.0 - pos.y) * 0.5);
        return out;
    }

    inline float emeraldHash21(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    inline float emeraldSmoothNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);

        float a = emeraldHash21(i);
        float b = emeraldHash21(i + float2(1.0, 0.0));
        float c = emeraldHash21(i + float2(0.0, 1.0));
        float d = emeraldHash21(i + float2(1.0, 1.0));

        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    inline float emeraldSdRoundedBox(float2 p, float2 b, float r) {
        float2 q = abs(p) - b + r;
        return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
    }

    inline float emeraldMicroDither(float2 fragCoord) {
        float n1 = emeraldHash21(fragCoord);
        float n2 = emeraldHash21(fragCoord + float2(17.13, 31.71));
        return (n1 - n2) / 255.0;
    }

    // 1. Ambient Aura: silky emerald-jade caustic light field
    fragment half4 emeraldAmbientAuraFragment(
        VertexOut in [[stage_in]],
        constant EmeraldUniforms &u [[buffer(0)]]
    ) {
        float2 safeSize = max(u.resolution, float2(1.0));
        float2 uv = in.uv;
        float aspect = safeSize.x / safeSize.y;
        float2 p = (uv - 0.5) * float2(aspect, 1.0);

        float t = u.time * 0.24;
        float act = clamp(u.intensity, 0.0, 1.0);

        float2 warp = float2(
            sin(p.y * 2.1 + t * 0.9) * 0.22 + cos(p.x * 1.7 - t * 0.7) * 0.16,
            cos(p.x * 2.3 - t * 0.8) * 0.20 + sin(p.y * 1.6 + t * 0.6) * 0.14
        );
        float2 q = p + warp;

        float waveA = 0.5 + 0.5 * sin(q.x * 2.8 + q.y * 1.9 + t);
        float waveB = 0.5 + 0.5 * cos(q.x * 1.6 - q.y * 3.1 - t * 0.85);
        float detail = emeraldSmoothNoise(q * 2.6 + float2(t * 0.35, -t * 0.25));
        float caustic = pow(clamp(waveA * 0.55 + waveB * 0.30 + detail * 0.25, 0.0, 1.0), 1.65);

        float2 focus = (uv - float2(0.5, 0.38)) * float2(1.15, 1.35);
        float radial = exp(-dot(focus, focus) * 2.4);

        float3 lightBase = float3(0.06, 0.66, 0.49);
        float3 lightMist = float3(0.24, 0.84, 0.68);
        float3 lightCol = mix(lightBase, lightMist, caustic);

        float3 darkDeep = float3(0.018, 0.15, 0.11);
        float3 darkJade = float3(0.055, 0.50, 0.36);
        float3 darkSeafoam = float3(0.14, 0.76, 0.58);
        float3 darkCol = mix(darkDeep, darkJade, smoothstep(0.15, 0.72, caustic));
        darkCol = mix(darkCol, darkSeafoam, smoothstep(0.68, 1.0, caustic) * (0.45 + 0.35 * act));

        float dark = clamp(u.darkMode, 0.0, 1.0);
        float3 rgb = mix(lightCol, darkCol, dark);
        float baseAlpha = mix(0.075 + 0.065 * act, 0.22 + 0.16 * act, dark);
        float alpha = clamp(radial * (0.55 + 0.45 * caustic) * baseAlpha, 0.0, 0.48);

        rgb = clamp(rgb + emeraldMicroDither(in.position.xy), 0.0, 1.0);
        return half4(half3(rgb * alpha), half(alpha));
    }

    // 2. Gem Facet: faceted crystalline emerald gemstone with internal refraction & Fresnel rim
    fragment half4 emeraldGemFacetFragment(
        VertexOut in [[stage_in]],
        constant EmeraldUniforms &u [[buffer(0)]]
    ) {
        float2 safeSize = max(u.resolution, float2(1.0));
        float2 pos = in.uv * safeSize;
        float minDim = min(safeSize.x, safeSize.y);
        float2 p = (pos - 0.5 * safeSize) / (0.5 * minDim);

        float dBox = emeraldSdRoundedBox(p, float2(0.96, 0.96), 0.52);
        float aa = max(2.0 / minDim, 0.004);
        float mask = 1.0 - smoothstep(-aa, aa, dBox);
        if (mask <= 0.001) {
            return half4(0.0);
        }

        float r = length(p);
        float angle = atan2(p.y, p.x);
        float act = clamp(max(u.intensity, u.active), 0.0, 1.0);

        float sectorCount = 8.0;
        float sectorIdx = floor((angle + M_PI_F) / (2.0 * M_PI_F) * sectorCount);
        float sectorCenter = ((sectorIdx + 0.5) / sectorCount) * (2.0 * M_PI_F) - M_PI_F;

        float2 ap = abs(p);
        float octDist = max(max(ap.x, ap.y), (ap.x + ap.y) * 0.70710678);
        float isCrown = smoothstep(0.46, 0.54, octDist);

        float localSector = fract((angle + M_PI_F) / (2.0 * M_PI_F) * sectorCount) - 0.5;
        float ridge = 1.0 - smoothstep(0.0, 0.06, abs(localSector));
        float tableEdge = exp(-pow((octDist - 0.50) * 18.0, 2.0));

        float2 crownDir = float2(cos(sectorCenter), sin(sectorCenter));
        float3 tableNormal = normalize(float3(p.x * 0.14, p.y * 0.14, 1.0));
        float3 crownNormal = normalize(float3(crownDir * 0.58 + p * 0.16, 0.78));
        float3 N = normalize(mix(tableNormal, crownNormal, isCrown));

        float sweep = u.time * (0.45 + 0.35 * act);
        float3 L1 = normalize(float3(cos(sweep) * 0.55 - 0.25, -0.65 + sin(sweep * 0.7) * 0.2, 0.85));
        float3 L2 = normalize(float3(0.65, 0.55, 0.65));
        float3 V = float3(0.0, 0.0, 1.0);

        float diff1 = max(dot(N, L1), 0.0);
        float diff2 = max(dot(N, L2), 0.0);
        float3 H1 = normalize(L1 + V);
        float spec1 = pow(max(dot(N, H1), 0.0), 28.0);
        float fresnel = pow(1.0 - max(dot(N, V), 0.0), 2.4);

        float internalWave = 0.5 + 0.5 * sin(dot(p, float2(4.2, -3.6)) + sectorIdx * 1.15 - u.time * 0.8);
        float heartGlow = exp(-r * r * 3.8) * (0.34 + 0.24 * act + 0.08 * sin(u.time * 1.6));

        float3 deepEmerald = float3(0.015, 0.24, 0.18);
        float3 richEmerald = float3(0.04, 0.58, 0.41);
        float3 brightJade  = float3(0.14, 0.82, 0.60);
        float3 specMint    = float3(0.76, 0.99, 0.91);

        float3 col = mix(deepEmerald, richEmerald, clamp(0.28 + diff1 * 0.72 + internalWave * 0.16, 0.0, 1.0));
        col += brightJade * (heartGlow * 0.62 + diff2 * 0.18);
        col += specMint * (spec1 * (0.52 + 0.22 * act) + tableEdge * 0.18 + ridge * isCrown * 0.10);

        float rimBand = smoothstep(-0.18, 0.0, dBox);
        col += mix(brightJade, specMint, 0.65) * (fresnel * 0.40 + rimBand * (0.28 + 0.16 * clamp(u.darkMode, 0.0, 1.0)));

        float centerDamp = mix(0.88, 1.0, smoothstep(0.0, 0.55, r));
        col *= centerDamp;
        col = clamp(col + emeraldMicroDither(in.position.xy), 0.0, 1.0);

        return half4(half3(col * mask), half(mask));
    }

    // 3. Iridescent Rim: animated specular ribbon tracing a rounded-rectangle perimeter
    fragment half4 emeraldIridescentRimFragment(
        VertexOut in [[stage_in]],
        constant EmeraldUniforms &u [[buffer(0)]]
    ) {
        float2 safeSize = max(u.resolution, float2(1.0));
        float2 halfSize = safeSize * 0.5;
        float2 pos = in.uv * safeSize;
        float2 p = pos - halfSize;

        float clampedRadius = clamp(u.cornerRadius, 0.0, min(halfSize.x, halfSize.y));
        float lw = max(u.lineWidth, 1.0);

        float d = emeraldSdRoundedBox(p, halfSize - 0.5, max(clampedRadius - 0.5, 0.0));

        float outerEdge = 1.0 - smoothstep(-0.6, 0.6, d);
        float innerEdge = smoothstep(-(lw + 0.75), -(lw - 0.45), d);
        float strokeMask = outerEdge * innerEdge;

        float innerGlow = outerEdge * exp(d * (0.42 / max(lw * 0.6, 0.6))) * 0.22;

        float act = clamp(max(u.intensity, u.active), 0.0, 1.0);
        float dark = clamp(u.darkMode, 0.0, 1.0);
        float angle = atan2(p.y, p.x);

        float sweep1 = 0.5 + 0.5 * cos(angle - u.time * 1.85);
        float sweep2 = 0.5 + 0.5 * cos(angle * 2.0 + u.time * 1.15);
        float ribbon = pow(sweep1, 3.2) * 0.85 + pow(sweep2, 4.0) * 0.35;

        float3 emeraldBase = float3(0.06, 0.72, 0.51);
        float3 seafoamCyan = float3(0.26, 0.90, 0.76);
        float3 silverSpec  = float3(0.86, 1.00, 0.96);

        float3 col = mix(emeraldBase, seafoamCyan, clamp(sweep2 * 0.7 + 0.2, 0.0, 1.0));
        col = mix(col, silverSpec, clamp(pow(sweep1, 5.5) * (0.65 + 0.25 * dark), 0.0, 0.92));

        float strokeAlpha = strokeMask * (0.36 + 0.62 * ribbon) * (0.55 + 0.45 * act);
        float glowAlpha = innerGlow * (0.25 + 0.75 * ribbon) * act * mix(0.55, 0.95, dark);
        float alpha = clamp(strokeAlpha + glowAlpha, 0.0, 1.0);

        col = clamp(col, 0.0, 1.0);
        return half4(half3(col * alpha), half(alpha));
    }

    // 4. Liquid Sheen: ultra-subtle diagonal glass specular sheen + micro-dither
    fragment half4 emeraldLiquidSheenFragment(
        VertexOut in [[stage_in]],
        constant EmeraldUniforms &u [[buffer(0)]]
    ) {
        float2 safeSize = max(u.resolution, float2(1.0));
        float2 halfSize = safeSize * 0.5;
        float2 pos = in.uv * safeSize;
        float2 p = pos - halfSize;
        float2 uv = in.uv;

        float clampedRadius = clamp(u.cornerRadius, 0.0, min(halfSize.x, halfSize.y));
        float d = emeraldSdRoundedBox(p, halfSize, clampedRadius);
        float mask = 1.0 - smoothstep(-0.75, 0.75, d);
        if (mask <= 0.001) {
            return half4(0.0);
        }

        float act = clamp(u.intensity, 0.0, 1.0);
        float dark = clamp(u.darkMode, 0.0, 1.0);

        float diag = uv.x * 0.72 + uv.y * 0.48 - 0.42 - sin(u.time * 0.25) * 0.06;
        float sheenBand = exp(-diag * diag * 18.0);

        float topCatch = (1.0 - smoothstep(0.0, 1.8, pos.y)) * (1.0 - abs(uv.x - 0.5) * 0.9);
        float softTopWash = exp(-uv.y * 4.5) * 0.45;

        float3 lightTint = float3(0.86, 0.98, 0.94);
        float3 darkTint  = float3(0.45, 0.94, 0.78);
        float3 sheenCol  = mix(lightTint, darkTint, dark);

        float sheenStrength = (sheenBand * 0.55 + softTopWash * 0.35 + topCatch * 0.65)
            * act
            * mix(0.22, 0.16, dark);

        float alpha = clamp(sheenStrength * mask, 0.0, 0.28);
        float3 rgb = clamp(sheenCol + emeraldMicroDither(in.position.xy), 0.0, 1.0);
        return half4(half3(rgb * alpha), half(alpha));
    }
    """
}

// MARK: - Thread-Safe Pipeline Cache

public enum EmeraldMetalError: Error, LocalizedError, Sendable {
    case deviceUnavailable
    case missingShaderFunction(String)

    public var errorDescription: String? {
        switch self {
        case .deviceUnavailable:
            return "Metal GPU device is unavailable on this host."
        case .missingShaderFunction(let name):
            return "Missing compiled Metal shader function: \(name)"
        }
    }
}

public final class EmeraldMetalPipelineCache: @unchecked Sendable {
    public static let shared = EmeraldMetalPipelineCache()

    private struct PipelineKey: Hashable {
        let kind: EmeraldMetalEffectKind
        let pixelFormatRawValue: UInt
    }

    private let lock = NSLock()
    private var cachedDevice: MTLDevice?
    private var didProbeDevice = false
    private var cachedQueue: MTLCommandQueue?
    private var cachedLibrary: MTLLibrary?
    private var pipelines: [PipelineKey: MTLRenderPipelineState] = [:]

    private init() {}

    public var device: MTLDevice? {
        lock.lock()
        defer { lock.unlock() }
        if !didProbeDevice {
            cachedDevice = MTLCreateSystemDefaultDevice()
            didProbeDevice = true
        }
        return cachedDevice
    }

    public var isMetalAvailable: Bool {
        device != nil
    }

    public var commandQueue: MTLCommandQueue? {
        guard let dev = device else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if cachedQueue == nil {
            cachedQueue = dev.makeCommandQueue()
        }
        return cachedQueue
    }

    public func compiledLibrary() throws -> MTLLibrary {
        guard let dev = device else {
            throw EmeraldMetalError.deviceUnavailable
        }
        lock.lock()
        if let lib = cachedLibrary {
            lock.unlock()
            return lib
        }
        lock.unlock()

        let options = MTLCompileOptions()
        options.mathMode = .fast
        let lib = try dev.makeLibrary(source: EmeraldMetalShaderSource.mslSource, options: options)

        lock.lock()
        if cachedLibrary == nil {
            cachedLibrary = lib
        }
        let resolved = cachedLibrary ?? lib
        lock.unlock()
        return resolved
    }

    public func pipelineState(
        for kind: EmeraldMetalEffectKind,
        pixelFormat: MTLPixelFormat = .bgra8Unorm
    ) throws -> MTLRenderPipelineState {
        guard let dev = device else {
            throw EmeraldMetalError.deviceUnavailable
        }

        let key = PipelineKey(kind: kind, pixelFormatRawValue: pixelFormat.rawValue)
        lock.lock()
        if let existing = pipelines[key] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let library = try compiledLibrary()
        guard let vertexFn = library.makeFunction(name: EmeraldMetalShaderSource.vertexFunctionName) else {
            throw EmeraldMetalError.missingShaderFunction(EmeraldMetalShaderSource.vertexFunctionName)
        }
        guard let fragmentFn = library.makeFunction(name: kind.fragmentFunctionName) else {
            throw EmeraldMetalError.missingShaderFunction(kind.fragmentFunctionName)
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "EmeraldUI.\(kind.rawValue)"
        descriptor.vertexFunction = vertexFn
        descriptor.fragmentFunction = fragmentFn
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].rgbBlendOperation = .add
        descriptor.colorAttachments[0].alphaBlendOperation = .add
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        let state = try dev.makeRenderPipelineState(descriptor: descriptor)

        lock.lock()
        pipelines[key] = state
        lock.unlock()
        return state
    }
}

// MARK: - MTKView Renderer Coordinator

@MainActor
final class EmeraldMetalCoordinator: NSObject, MTKViewDelegate {
    var config: EmeraldMetalSurfaceConfig
    private var elapsedTime: Double = 0
    private var lastFrameTimestamp: CFTimeInterval?
    private var cachedPipeline: MTLRenderPipelineState?
    private var cachedPipelineKind: EmeraldMetalEffectKind?
    private var cachedPixelFormat: MTLPixelFormat?

    init(config: EmeraldMetalSurfaceConfig) {
        self.config = config
        self.elapsedTime = Double(config.staticPhase)
        super.init()
    }

    func apply(config newConfig: EmeraldMetalSurfaceConfig, to view: MTKView) {
        let changed = (newConfig != self.config)
        self.config = newConfig

        if newConfig.isAnimated && newConfig.targetFPS > 0 {
            view.enableSetNeedsDisplay = false
            let fps = max(1, min(newConfig.targetFPS, 120))
            if view.preferredFramesPerSecond != fps {
                view.preferredFramesPerSecond = fps
            }
            if view.isPaused {
                lastFrameTimestamp = nil
                view.isPaused = false
            }
        } else {
            view.isPaused = true
            view.enableSetNeedsDisplay = true
            lastFrameTimestamp = nil
            if changed {
                #if os(macOS)
                view.needsDisplay = true
                #elseif os(iOS)
                view.setNeedsDisplay()
                #endif
            }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if view.isPaused {
            #if os(macOS)
            view.needsDisplay = true
            #elseif os(iOS)
            view.setNeedsDisplay()
            #endif
        }
    }

    func draw(in view: MTKView) {
        guard view.drawableSize.width >= 1, view.drawableSize.height >= 1 else { return }
        guard let queue = EmeraldMetalPipelineCache.shared.commandQueue,
              let renderPassDescriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable else {
            return
        }

        let pixelFormat = view.colorPixelFormat
        if cachedPipeline == nil || cachedPipelineKind != config.kind || cachedPixelFormat != pixelFormat {
            cachedPipeline = try? EmeraldMetalPipelineCache.shared.pipelineState(
                for: config.kind,
                pixelFormat: pixelFormat
            )
            cachedPipelineKind = config.kind
            cachedPixelFormat = pixelFormat
        }
        guard let pipeline = cachedPipeline else { return }

        let renderTime: Float
        if config.isAnimated && config.targetFPS > 0 {
            let now = CACurrentMediaTime()
            if let last = lastFrameTimestamp {
                let dt = min(max(now - last, 0.0), 0.05)
                let speedMultiplier = config.isActive ? 1.0 : 0.55
                elapsedTime += dt * speedMultiplier
            }
            lastFrameTimestamp = now
            renderTime = Float(elapsedTime)
        } else {
            renderTime = config.staticPhase
        }

        let logicalBounds = view.bounds.size
        let resX = max(Float(logicalBounds.width), 1.0)
        let resY = max(Float(logicalBounds.height), 1.0)

        var uniforms = EmeraldMetalUniforms(
            resolution: SIMD2<Float>(resX, resY),
            time: renderTime,
            intensity: config.intensity,
            darkMode: config.isDarkMode ? 1.0 : 0.0,
            cornerRadius: config.cornerRadius,
            lineWidth: config.lineWidth,
            active: config.isActive ? 1.0 : 0.0
        )

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            return
        }

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<EmeraldMetalUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

// MARK: - Cross-Platform MTKView Representable

#if os(macOS)
private final class EmeraldPassthroughMTKView: MTKView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override var acceptsFirstResponder: Bool {
        false
    }
}

struct EmeraldMetalSurfaceView: NSViewRepresentable {
    let config: EmeraldMetalSurfaceConfig

    func makeCoordinator() -> EmeraldMetalCoordinator {
        EmeraldMetalCoordinator(config: config)
    }

    func makeNSView(context: Context) -> MTKView {
        let view = EmeraldPassthroughMTKView(frame: .zero, device: EmeraldMetalPipelineCache.shared.device)
        view.delegate = context.coordinator
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.framebufferOnly = true
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.presentsWithTransaction = false
        context.coordinator.apply(config: config, to: view)
        if view.isPaused {
            view.needsDisplay = true
        }
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        context.coordinator.apply(config: config, to: nsView)
    }

    static func dismantleNSView(_ nsView: MTKView, coordinator: EmeraldMetalCoordinator) {
        nsView.isPaused = true
        nsView.delegate = nil
    }
}
#elseif os(iOS)
struct EmeraldMetalSurfaceView: UIViewRepresentable {
    let config: EmeraldMetalSurfaceConfig

    func makeCoordinator() -> EmeraldMetalCoordinator {
        EmeraldMetalCoordinator(config: config)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: EmeraldMetalPipelineCache.shared.device)
        view.delegate = context.coordinator
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.framebufferOnly = true
        view.isOpaque = false
        view.backgroundColor = .clear
        view.layer.isOpaque = false
        view.isUserInteractionEnabled = false
        context.coordinator.apply(config: config, to: view)
        if view.isPaused {
            view.setNeedsDisplay()
        }
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.apply(config: config, to: uiView)
    }

    static func dismantleUIView(_ uiView: MTKView, coordinator: EmeraldMetalCoordinator) {
        uiView.isPaused = true
        uiView.delegate = nil
    }
}
#endif
