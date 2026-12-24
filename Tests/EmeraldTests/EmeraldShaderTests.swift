import Foundation
import Metal
import SwiftUI
import Testing
@testable import EmeraldUI

@Suite("EmeraldUI Metal Shader Tests")
struct EmeraldShaderTests {

    @Test("Live GPU compilation of embedded MSL library and all 4 render pipelines")
    func liveGPUCompilationAndPipelines() throws {
        let requireGPU = ProcessInfo.processInfo.environment["EMERALD_REQUIRE_METAL_GPU"] == "1"
        let maybeDevice = MTLCreateSystemDefaultDevice()

        if requireGPU {
            _ = try #require(
                maybeDevice,
                "EMERALD_REQUIRE_METAL_GPU=1 set, but MTLCreateSystemDefaultDevice() returned nil"
            )
        }

        guard let device = maybeDevice else {
            // Headless VM or seatbelt-sandboxed test host without IOKit GPU access:
            // verify graceful fallback detection and embedded MSL entry points.
            #expect(!EmeraldMetalPipelineCache.shared.isMetalAvailable)
            #expect(EmeraldMetalShaderSource.mslSource.contains(EmeraldMetalShaderSource.vertexFunctionName))
            for fn in EmeraldMetalShaderSource.fragmentFunctionNames {
                #expect(EmeraldMetalShaderSource.mslSource.contains(fn))
            }
            return
        }

        // Direct live compilation against the host GPU
        let options = MTLCompileOptions()
        options.mathMode = .fast
        let directLibrary = try device.makeLibrary(source: EmeraldMetalShaderSource.mslSource, options: options)

        let vertexFn = directLibrary.makeFunction(name: EmeraldMetalShaderSource.vertexFunctionName)
        #expect(vertexFn != nil, "Vertex function \(EmeraldMetalShaderSource.vertexFunctionName) must exist")

        let expectedFragments = [
            "emeraldAmbientAuraFragment",
            "emeraldGemFacetFragment",
            "emeraldIridescentRimFragment",
            "emeraldLiquidSheenFragment"
        ]
        #expect(EmeraldMetalShaderSource.fragmentFunctionNames == expectedFragments)

        for name in expectedFragments {
            let fn = directLibrary.makeFunction(name: name)
            #expect(fn != nil, "Fragment function \(name) must compile and exist in MTLLibrary")
        }

        // Cached pipeline creation via EmeraldMetalPipelineCache
        let cache = EmeraldMetalPipelineCache.shared
        #expect(cache.isMetalAvailable)
        _ = try cache.compiledLibrary()

        for kind in EmeraldMetalEffectKind.allCases {
            let pipeline = try cache.pipelineState(for: kind, pixelFormat: .bgra8Unorm)
            #expect(pipeline.label == "EmeraldUI.\(kind.rawValue)")

            // Confirm cache returns the same pipeline instance on subsequent requests
            let cachedAgain = try cache.pipelineState(for: kind, pixelFormat: .bgra8Unorm)
            #expect(cachedAgain === pipeline)
        }
    }

    @Test("EmeraldShaders.metal exists and defines all 4 [[ stitchable ]] SwiftUI shaders")
    func stitchableMetalFileVerification() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent() // EmeraldTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let metalURL = repoRoot
            .appendingPathComponent("Sources/EmeraldUI/Shaders/EmeraldShaders.metal")

        #expect(FileManager.default.fileExists(atPath: metalURL.path), "EmeraldShaders.metal must exist")
        let source = try String(contentsOf: metalURL, encoding: .utf8)

        #expect(source.contains("#include <SwiftUI/SwiftUI_Metal.h>"))
        #expect(source.contains("[[ stitchable ]] half4 emeraldAurora("))
        #expect(source.contains("[[ stitchable ]] half4 emeraldGemFacet("))
        #expect(source.contains("[[ stitchable ]] half4 emeraldIridescentRim("))
        #expect(source.contains("[[ stitchable ]] half4 emeraldLiquidSheen("))
    }

    @Test("Uniform buffer layout matches MSL 16-byte alignment")
    func uniformBufferLayout() {
        #expect(MemoryLayout<EmeraldMetalUniforms>.stride == 32)
        #expect(MemoryLayout<EmeraldMetalUniforms>.size == 32)
    }

    @Test("Visual mode pacing and intensity profiles remain battery-friendly")
    func visualModePacingProfiles() {
        #expect(EmeraldShaderVisualMode.idle.preferredFPS == 24)
        #expect(EmeraldShaderVisualMode.streaming.preferredFPS == 60)
        #expect(EmeraldShaderVisualMode.relaying.preferredFPS == 60)
        #expect(!EmeraldShaderVisualMode.idle.isActiveMotion)
        #expect(EmeraldShaderVisualMode.streaming.isActiveMotion)
        #expect(EmeraldShaderVisualMode.relaying.isActiveMotion)
        #expect(EmeraldShaderVisualMode.idle.intensity < EmeraldShaderVisualMode.streaming.intensity)
        #expect(EmeraldShaderVisualMode.streaming.intensity <= EmeraldShaderVisualMode.relaying.intensity)
    }

    @Test("Public SwiftUI shader views and modifiers instantiate cleanly enabled and disabled")
    @MainActor
    func swiftUIViewInstantiation() {
        for enabled in [true, false] {
            for mode in EmeraldShaderVisualMode.allCases {
                let aura = EmeraldAmbientAuraView(mode: mode, enabled: enabled)
                _ = aura.body
            }

            let gemIdle = EmeraldGemEmblemView(systemImage: "sparkles", size: 56, isActive: false, enabled: enabled)
            let gemActive = EmeraldGemEmblemView(systemImage: "sterlingsign.circle", size: 62, isActive: true, enabled: enabled)
            _ = gemIdle.body
            _ = gemActive.body

            let borderOn = EmeraldIridescentBorderOverlay(cornerRadius: 14, lineWidth: 1.75, isActive: true, enabled: enabled)
            let borderOff = EmeraldIridescentBorderOverlay(cornerRadius: 22, lineWidth: 1.75, isActive: false, enabled: enabled)
            _ = borderOn.body
            _ = borderOff.body

            let sheen = EmeraldLiquidSheenOverlay(cornerRadius: 12, intensity: 0.35, enabled: enabled)
            _ = sheen.body

            let decorated = Text("Emerald")
                .emeraldIridescentBorder(cornerRadius: 14, lineWidth: 1.75, isActive: true, enabled: enabled)
                .emeraldLiquidSheen(cornerRadius: 12, intensity: 0.30, enabled: enabled)
                .environment(\.emeraldMetalShadersEnabled, enabled)
            _ = decorated
        }
    }
}
