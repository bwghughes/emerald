import SwiftUI

// MARK: - Environment Support

private struct EmeraldMetalShadersEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

public extension EnvironmentValues {
    /// Global environment switch allowing apps to toggle EmeraldUI Metal shader overlays
    /// cleanly across nested markdown cards, tables, banners, and emblems.
    var emeraldMetalShadersEnabled: Bool {
        get { self[EmeraldMetalShadersEnabledKey.self] }
        set { self[EmeraldMetalShadersEnabledKey.self] = newValue }
    }
}

// MARK: - Visual Mode

public enum EmeraldShaderVisualMode: String, CaseIterable, Equatable, Sendable {
    case idle
    case streaming
    case relaying

    var intensity: Float {
        switch self {
        case .idle: return 0.36
        case .streaming: return 0.78
        case .relaying: return 0.90
        }
    }

    var isActiveMotion: Bool {
        switch self {
        case .idle: return false
        case .streaming, .relaying: return true
        }
    }

    var preferredFPS: Int {
        switch self {
        case .idle: return 24
        case .streaming, .relaying: return 60
        }
    }
}

// MARK: - 1. Ambient Aura Backdrop

public struct EmeraldAmbientAuraView: View {
    public let mode: EmeraldShaderVisualMode
    public let enabled: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.emeraldMetalShadersEnabled) private var envEnabled

    public init(mode: EmeraldShaderVisualMode = .idle, enabled: Bool = true) {
        self.mode = mode
        self.enabled = enabled
    }

    private var isEffectiveEnabled: Bool {
        enabled && envEnabled
    }

    public var body: some View {
        Group {
            if !isEffectiveEnabled {
                Color.clear
            } else if EmeraldMetalPipelineCache.shared.isMetalAvailable {
                EmeraldMetalSurfaceView(
                    config: EmeraldMetalSurfaceConfig(
                        kind: .ambientAura,
                        intensity: mode.intensity,
                        isActive: mode.isActiveMotion,
                        isDarkMode: colorScheme == .dark,
                        cornerRadius: 0,
                        lineWidth: 0,
                        isAnimated: !reduceMotion,
                        targetFPS: reduceMotion ? 0 : mode.preferredFPS,
                        staticPhase: 1.15
                    )
                )
            } else {
                fallbackAura
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var fallbackAura: some View {
        let dark = colorScheme == .dark
        let opacity = Double(mode.intensity) * (dark ? 0.24 : 0.11)
        return RadialGradient(
            colors: [
                Color.emeraldAccent.opacity(opacity),
                Color.emeraldAccent.opacity(opacity * 0.35),
                Color.clear
            ],
            center: UnitPoint(x: 0.5, y: 0.38),
            startRadius: 8,
            endRadius: 240
        )
    }
}

// MARK: - 2. Faceted Emerald Gem Emblem

public struct EmeraldGemEmblemView: View {
    public let systemImage: String
    public let size: CGFloat
    public let isActive: Bool
    public let enabled: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.emeraldMetalShadersEnabled) private var envEnabled

    public init(
        systemImage: String,
        size: CGFloat = 56,
        isActive: Bool = false,
        enabled: Bool = true
    ) {
        self.systemImage = systemImage
        self.size = size
        self.isActive = isActive
        self.enabled = enabled
    }

    private var isEffectiveEnabled: Bool {
        enabled && envEnabled
    }

    private var cornerRadius: CGFloat {
        size * 0.28
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            if isEffectiveEnabled && EmeraldMetalPipelineCache.shared.isMetalAvailable {
                EmeraldMetalSurfaceView(
                    config: EmeraldMetalSurfaceConfig(
                        kind: .gemFacet,
                        intensity: isActive ? 0.92 : 0.42,
                        isActive: isActive,
                        isDarkMode: colorScheme == .dark,
                        cornerRadius: Float(cornerRadius),
                        lineWidth: 0,
                        isAnimated: !reduceMotion,
                        targetFPS: reduceMotion ? 0 : (isActive ? 60 : 24),
                        staticPhase: 1.25
                    )
                )
                .clipShape(shape)
            } else {
                shape
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.08, green: 0.78, blue: 0.56),
                                Color(red: 0.03, green: 0.48, blue: 0.35)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }

            shape
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.34 : 0.48),
                            Color.emeraldAccent.opacity(0.22),
                            Color.black.opacity(colorScheme == .dark ? 0.25 : 0.12)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )

            Image(systemName: systemImage)
                .font(.system(size: size * 0.43, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: Color.black.opacity(0.24), radius: 2, y: 1)
        }
        .frame(width: size, height: size)
        .shadow(
            color: Color.emeraldAccent.opacity(colorScheme == .dark ? (isActive ? 0.36 : 0.20) : 0.22),
            radius: isActive ? 12 : 7,
            y: 3
        )
    }
}

// MARK: - 3. Iridescent Perimeter Border Overlay

public struct EmeraldIridescentBorderOverlay: View {
    public let cornerRadius: CGFloat
    public let lineWidth: CGFloat
    public let isActive: Bool
    public let enabled: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.emeraldMetalShadersEnabled) private var envEnabled

    public init(
        cornerRadius: CGFloat = 14,
        lineWidth: CGFloat = 1.75,
        isActive: Bool,
        enabled: Bool = true
    ) {
        self.cornerRadius = cornerRadius
        self.lineWidth = lineWidth
        self.isActive = isActive
        self.enabled = enabled
    }

    private var shouldRender: Bool {
        enabled && envEnabled && isActive
    }

    public var body: some View {
        Group {
            if shouldRender {
                if EmeraldMetalPipelineCache.shared.isMetalAvailable {
                    EmeraldMetalSurfaceView(
                        config: EmeraldMetalSurfaceConfig(
                            kind: .iridescentRim,
                            intensity: 0.92,
                            isActive: true,
                            isDarkMode: colorScheme == .dark,
                            cornerRadius: Float(cornerRadius),
                            lineWidth: Float(lineWidth),
                            isAnimated: !reduceMotion,
                            targetFPS: reduceMotion ? 0 : 60,
                            staticPhase: 0.95
                        )
                    )
                } else {
                    fallbackRim
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.22), value: shouldRender)
    }

    private var fallbackRim: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(
                LinearGradient(
                    colors: [
                        Color.emeraldAccent.opacity(0.85),
                        Color(red: 0.35, green: 0.92, blue: 0.78).opacity(0.75),
                        Color.emeraldAccent.opacity(0.55)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: lineWidth
            )
    }
}

// MARK: - 4. Liquid-Glass Specular Sheen Overlay

public struct EmeraldLiquidSheenOverlay: View {
    public let cornerRadius: CGFloat
    public let intensity: Double
    public let enabled: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.emeraldMetalShadersEnabled) private var envEnabled

    public init(
        cornerRadius: CGFloat = 12,
        intensity: Double = 0.35,
        enabled: Bool = true
    ) {
        self.cornerRadius = cornerRadius
        self.intensity = intensity
        self.enabled = enabled
    }

    private var shouldRender: Bool {
        enabled && envEnabled && intensity > 0.001
    }

    public var body: some View {
        Group {
            if shouldRender {
                if EmeraldMetalPipelineCache.shared.isMetalAvailable {
                    // Single crisp GPU frame with micro-dithering -> 0% ongoing GPU / battery impact
                    EmeraldMetalSurfaceView(
                        config: EmeraldMetalSurfaceConfig(
                            kind: .liquidSheen,
                            intensity: Float(min(max(intensity, 0.0), 1.0)),
                            isActive: false,
                            isDarkMode: colorScheme == .dark,
                            cornerRadius: Float(cornerRadius),
                            lineWidth: 0,
                            isAnimated: false,
                            targetFPS: 0,
                            staticPhase: 0.65
                        )
                    )
                } else {
                    fallbackSheen
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var fallbackSheen: some View {
        let alpha = min(max(intensity, 0.0), 1.0) * (colorScheme == .dark ? 0.08 : 0.12)
        return RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(alpha),
                        Color.emeraldAccent.opacity(alpha * 0.45),
                        Color.clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
    }
}

// MARK: - Ergonomic Public View Modifiers

public extension View {
    func emeraldIridescentBorder(
        cornerRadius: CGFloat = 14,
        lineWidth: CGFloat = 1.75,
        isActive: Bool,
        enabled: Bool = true
    ) -> some View {
        overlay(
            EmeraldIridescentBorderOverlay(
                cornerRadius: cornerRadius,
                lineWidth: lineWidth,
                isActive: isActive,
                enabled: enabled
            )
        )
    }

    func emeraldLiquidSheen(
        cornerRadius: CGFloat = 12,
        intensity: Double = 0.35,
        enabled: Bool = true
    ) -> some View {
        overlay(
            EmeraldLiquidSheenOverlay(
                cornerRadius: cornerRadius,
                intensity: intensity,
                enabled: enabled
            )
        )
    }
}
