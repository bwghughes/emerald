#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>

using namespace metal;

// MARK: - Shared Math & Artistic Utilities

namespace emerald_stitchable {

inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

inline float smoothNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);

    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));

    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

inline float sdRoundedBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

inline float microDither(float2 pixelCoord) {
    float n1 = hash21(pixelCoord);
    float n2 = hash21(pixelCoord + float2(17.13, 31.71));
    return (n1 - n2) / 255.0;
}

} // namespace emerald_stitchable

// MARK: - 1. Emerald Ambient Aura (Silky Caustic Light Field)

[[ stitchable ]] half4 emeraldAurora(
    float2 position,
    float2 size,
    float time,
    float intensity,
    float darkMode
) {
    float2 safeSize = max(size, float2(1.0));
    float2 uv = position / safeSize;
    float aspect = safeSize.x / safeSize.y;
    float2 p = (uv - 0.5) * float2(aspect, 1.0);

    float t = time * 0.24;
    float act = clamp(intensity, 0.0, 1.0);

    // Gentle domain-warped low-frequency caustic flow
    float2 warp = float2(
        sin(p.y * 2.1 + t * 0.9) * 0.22 + cos(p.x * 1.7 - t * 0.7) * 0.16,
        cos(p.x * 2.3 - t * 0.8) * 0.20 + sin(p.y * 1.6 + t * 0.6) * 0.14
    );
    float2 q = p + warp;

    float waveA = 0.5 + 0.5 * sin(q.x * 2.8 + q.y * 1.9 + t);
    float waveB = 0.5 + 0.5 * cos(q.x * 1.6 - q.y * 3.1 - t * 0.85);
    float detail = emerald_stitchable::smoothNoise(q * 2.6 + float2(t * 0.35, -t * 0.25));
    float caustic = pow(clamp(waveA * 0.55 + waveB * 0.30 + detail * 0.25, 0.0, 1.0), 1.65);

    // Soft radial feathering focused near top-center hero area
    float2 focus = (uv - float2(0.5, 0.38)) * float2(1.15, 1.35);
    float radial = exp(-dot(focus, focus) * 2.4);

    // Palette tuned for crisp typography in both Light & Dark Mode
    float3 lightBase = float3(0.06, 0.66, 0.49);
    float3 lightMist = float3(0.24, 0.84, 0.68);
    float3 lightCol = mix(lightBase, lightMist, caustic);

    float3 darkDeep = float3(0.018, 0.15, 0.11);
    float3 darkJade = float3(0.055, 0.50, 0.36);
    float3 darkSeafoam = float3(0.14, 0.76, 0.58);
    float3 darkCol = mix(darkDeep, darkJade, smoothstep(0.15, 0.72, caustic));
    darkCol = mix(darkCol, darkSeafoam, smoothstep(0.68, 1.0, caustic) * (0.45 + 0.35 * act));

    float3 rgb = mix(lightCol, darkCol, clamp(darkMode, 0.0, 1.0));
    float baseAlpha = mix(0.075 + 0.065 * act, 0.22 + 0.16 * act, clamp(darkMode, 0.0, 1.0));
    float alpha = clamp(radial * (0.55 + 0.45 * caustic) * baseAlpha, 0.0, 0.48);

    rgb += emerald_stitchable::microDither(position);
    rgb = clamp(rgb, 0.0, 1.0);
    return half4(half3(rgb * alpha), half(alpha));
}

// MARK: - 2. Emerald Gem Facet (Real-Time Faceted Crystalline Gemstone)

[[ stitchable ]] half4 emeraldGemFacet(
    float2 position,
    float2 size,
    float time,
    float intensity,
    float darkMode
) {
    float2 safeSize = max(size, float2(1.0));
    float minDim = min(safeSize.x, safeSize.y);
    float2 p = (position - 0.5 * safeSize) / (0.5 * minDim);

    // Continuous squircle / emerald-cut bezel SDF
    float dBox = emerald_stitchable::sdRoundedBox(p, float2(0.96, 0.96), 0.52);
    float aa = max(2.0 / minDim, 0.004);
    float mask = 1.0 - smoothstep(-aa, aa, dBox);
    if (mask <= 0.001) {
        return half4(0.0);
    }

    float r = length(p);
    float angle = atan2(p.y, p.x);
    float act = clamp(intensity, 0.0, 1.0);

    // Rotated octagonal crown facets + flat inner table facet
    float sectorCount = 8.0;
    float sectorIdx = floor((angle + M_PI_F) / (2.0 * M_PI_F) * sectorCount);
    float sectorCenter = ((sectorIdx + 0.5) / sectorCount) * (2.0 * M_PI_F) - M_PI_F;

    // Octagonal distance for emerald-cut step table
    float2 ap = abs(p);
    float octDist = max(max(ap.x, ap.y), (ap.x + ap.y) * 0.70710678);
    float isCrown = smoothstep(0.46, 0.54, octDist);

    // Subtle facet-ridge bevel creases
    float localSector = fract((angle + M_PI_F) / (2.0 * M_PI_F) * sectorCount) - 0.5;
    float ridge = 1.0 - smoothstep(0.0, 0.06, abs(localSector));
    float tableEdge = exp(-pow((octDist - 0.50) * 18.0, 2.0));

    // Per-facet normal tilt for crisp crystalline refraction
    float2 crownDir = float2(cos(sectorCenter), sin(sectorCenter));
    float3 tableNormal = normalize(float3(p.x * 0.14, p.y * 0.14, 1.0));
    float3 crownNormal = normalize(float3(crownDir * 0.58 + p * 0.16, 0.78));
    float3 N = normalize(mix(tableNormal, crownNormal, isCrown));

    // Gently orbiting studio key light + cool fill light
    float sweep = time * (0.45 + 0.35 * act);
    float3 L1 = normalize(float3(cos(sweep) * 0.55 - 0.25, -0.65 + sin(sweep * 0.7) * 0.2, 0.85));
    float3 L2 = normalize(float3(0.65, 0.55, 0.65));
    float3 V = float3(0.0, 0.0, 1.0);

    float diff1 = max(dot(N, L1), 0.0);
    float diff2 = max(dot(N, L2), 0.0);
    float3 H1 = normalize(L1 + V);
    float spec1 = pow(max(dot(N, H1), 0.0), 28.0);
    float fresnel = pow(1.0 - max(dot(N, V), 0.0), 2.4);

    // Internal refractive emerald dispersion & heart glow
    float internalWave = 0.5 + 0.5 * sin(dot(p, float2(4.2, -3.6)) + sectorIdx * 1.15 - time * 0.8);
    float heartGlow = exp(-r * r * 3.8) * (0.34 + 0.24 * act + 0.08 * sin(time * 1.6));

    float3 deepEmerald = float3(0.015, 0.24, 0.18);
    float3 richEmerald = float3(0.04, 0.58, 0.41);
    float3 brightJade  = float3(0.14, 0.82, 0.60);
    float3 specMint    = float3(0.76, 0.99, 0.91);

    float3 col = mix(deepEmerald, richEmerald, clamp(0.28 + diff1 * 0.72 + internalWave * 0.16, 0.0, 1.0));
    col += brightJade * (heartGlow * 0.62 + diff2 * 0.18);
    col += specMint * (spec1 * (0.52 + 0.22 * act) + tableEdge * 0.18 + ridge * isCrown * 0.10);

    // Crisp Fresnel specular rim around outer bevel
    float rimBand = smoothstep(-0.18, 0.0, dBox);
    col += mix(brightJade, specMint, 0.65) * (fresnel * 0.40 + rimBand * (0.28 + 0.16 * darkMode));

    // Keep center luminance balanced so white SF Symbol pops crisply
    float centerDamp = mix(0.88, 1.0, smoothstep(0.0, 0.55, r));
    col *= centerDamp;
    col += emerald_stitchable::microDither(position);
    col = clamp(col, 0.0, 1.0);

    return half4(half3(col * mask), half(mask));
}

// MARK: - 3. Emerald Iridescent Rim (Animated Specular Rounded-Rect Ribbon)

[[ stitchable ]] half4 emeraldIridescentRim(
    float2 position,
    float2 size,
    float time,
    float intensity,
    float darkMode,
    float cornerRadius,
    float lineWidth
) {
    float2 safeSize = max(size, float2(1.0));
    float2 halfSize = safeSize * 0.5;
    float2 p = position - halfSize;

    float clampedRadius = clamp(cornerRadius, 0.0, min(halfSize.x, halfSize.y));
    float lw = max(lineWidth, 1.0);

    // Signed distance: negative inside rounded rect, 0 on outer perimeter
    float d = emerald_stitchable::sdRoundedBox(p, halfSize - 0.5, max(clampedRadius - 0.5, 0.0));

    // Razor-sharp inner perimeter stroke with zero interior bleed
    float outerEdge = 1.0 - smoothstep(-0.6, 0.6, d);
    float innerEdge = smoothstep(-(lw + 0.75), -(lw - 0.45), d);
    float strokeMask = outerEdge * innerEdge;

    // Whisper-soft inner bloom tight to the rim only
    float innerGlow = outerEdge * exp(d * (0.42 / max(lw * 0.6, 0.6))) * 0.22;

    float act = clamp(intensity, 0.0, 1.0);
    float angle = atan2(p.y, p.x);

    // Dual counter-phased silky specular ribbons sweeping around the border
    float sweep1 = 0.5 + 0.5 * cos(angle - time * 1.85);
    float sweep2 = 0.5 + 0.5 * cos(angle * 2.0 + time * 1.15);
    float ribbon = pow(sweep1, 3.2) * 0.85 + pow(sweep2, 4.0) * 0.35;

    float3 emeraldBase = float3(0.06, 0.72, 0.51);
    float3 seafoamCyan = float3(0.26, 0.90, 0.76);
    float3 silverSpec  = float3(0.86, 1.00, 0.96);

    float3 col = mix(emeraldBase, seafoamCyan, clamp(sweep2 * 0.7 + 0.2, 0.0, 1.0));
    col = mix(col, silverSpec, clamp(pow(sweep1, 5.5) * (0.65 + 0.25 * darkMode), 0.0, 0.92));

    float strokeAlpha = strokeMask * (0.36 + 0.62 * ribbon) * (0.55 + 0.45 * act);
    float glowAlpha = innerGlow * (0.25 + 0.75 * ribbon) * act * mix(0.55, 0.95, clamp(darkMode, 0.0, 1.0));
    float alpha = clamp(strokeAlpha + glowAlpha, 0.0, 1.0);

    col = clamp(col, 0.0, 1.0);
    return half4(half3(col * alpha), half(alpha));
}

// MARK: - 4. Emerald Liquid Sheen (Subtle Specular Glass + Micro-Dither)

[[ stitchable ]] half4 emeraldLiquidSheen(
    float2 position,
    float2 size,
    float time,
    float intensity,
    float darkMode,
    float cornerRadius
) {
    float2 safeSize = max(size, float2(1.0));
    float2 halfSize = safeSize * 0.5;
    float2 p = position - halfSize;
    float2 uv = position / safeSize;

    float clampedRadius = clamp(cornerRadius, 0.0, min(halfSize.x, halfSize.y));
    float d = emerald_stitchable::sdRoundedBox(p, halfSize, clampedRadius);
    float mask = 1.0 - smoothstep(-0.75, 0.75, d);
    if (mask <= 0.001) {
        return half4(0.0);
    }

    float act = clamp(intensity, 0.0, 1.0);
    float dark = clamp(darkMode, 0.0, 1.0);

    // Subtle diagonal liquid-glass highlight band
    float diag = uv.x * 0.72 + uv.y * 0.48 - 0.42 - sin(time * 0.25) * 0.06;
    float sheenBand = exp(-diag * diag * 18.0);

    // Crisp top-edge specular hairline catchlight
    float topCatch = (1.0 - smoothstep(0.0, 1.8, position.y)) * (1.0 - abs(uv.x - 0.5) * 0.9);
    float softTopWash = exp(-uv.y * 4.5) * 0.45;

    float3 lightTint = float3(0.86, 0.98, 0.94);
    float3 darkTint  = float3(0.45, 0.94, 0.78);
    float3 sheenCol  = mix(lightTint, darkTint, dark);

    float sheenStrength = (sheenBand * 0.55 + softTopWash * 0.35 + topCatch * 0.65)
        * act
        * mix(0.22, 0.16, dark);

    float alpha = clamp(sheenStrength * mask, 0.0, 0.28);
    float3 rgb = clamp(sheenCol + emerald_stitchable::microDither(position), 0.0, 1.0);
    return half4(half3(rgb * alpha), half(alpha));
}
