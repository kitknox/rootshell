//
//  ThemeGradient.metal
//  rootshell
//
//  Theme-colored gradient: a primary base under four soft radial gradients
//  composited back to front, then softened toward the bottom. Gradient
//  centers drift slightly on the CPU. The window backdrop draws the same
//  shading through its own low-rate Metal view.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float4 themeGradientStop(half4 c, float alpha) {
    return float4(float3(c.rgb) * alpha, alpha);
}

/// Premultiplied ramp: c0 at 0, c1 at l1, c2 at l2, clear at 1
static float4 themeGradientRamp(float t, float4 c0, float l1, float4 c1, float l2, float4 c2) {
    t = smoothstep(0.0, 1.0, t);
    if (t < l1) return mix(c0, c1, t / l1);
    if (t < l2) return mix(c1, c2, (t - l1) / (l2 - l1));
    return mix(c2, float4(0.0), (t - l2) / (1.0 - l2));
}

static float4 themeGradientOver(float4 dst, float4 src) {
    return src + dst * (1.0 - src.a);
}

// ThemeGradientPalette.backdropShade mirrors the backdrop path; keep in sync.
static half4 themeGradientShade(
    float2 position,
    float2 size,
    float4 offsetsA,
    float4 offsetsB,
    half4 cPrimary,
    half4 cAccent,
    half4 cMid,
    float intensity,
    float backdrop,
    float lightMode
) {
    float2 uv = position / size;
    // Width-based radii use the short side so landscape keeps the portrait look
    float s = min(size.x, size.y);
    float h = size.y;

    float4 col = float4(float3(cPrimary.rgb), 1.0);

    // Top-left: large and soft
    float2 c = (float2(0.10, 0.10) + offsetsA.xy) * size;
    float t = distance(position, c) / (1.05 * s);
    col = themeGradientOver(col, themeGradientRamp(t,
        themeGradientStop(cAccent, 0.6), 0.3, themeGradientStop(cAccent, 0.3),
        0.7, themeGradientStop(cMid, 0.15)));

    // Bottom: below the edge, diffuse, starting at 0.2h
    c = (float2(0.70, 1.10) + offsetsA.zw) * size;
    t = (distance(position, c) - 0.2 * h) / (0.6 * h);
    col = themeGradientOver(col, themeGradientRamp(t,
        themeGradientStop(cPrimary, 0.4), 0.3, themeGradientStop(cPrimary, 0.2),
        0.6, themeGradientStop(cMid, 0.1)));

    // Mid-right: softens the bottom corner
    c = (float2(1.00, 0.50) + offsetsB.xy) * size;
    t = distance(position, c) / (0.65 * s);
    col = themeGradientOver(col, themeGradientRamp(t,
        themeGradientStop(cMid, 0.4), 0.5, themeGradientStop(cAccent, 0.1),
        0.75, themeGradientStop(cAccent, 0.05)));

    // Center: smaller and focused
    c = (float2(0.35, 0.45) + offsetsB.zw) * size;
    t = distance(position, c) / (0.35 * s);
    col = themeGradientOver(col, themeGradientRamp(t,
        themeGradientStop(cAccent, 0.25), 0.4, themeGradientStop(cMid, 0.15),
        0.7, themeGradientStop(cMid, 0.075)));

    // Fade toward the theme's pole so light panes don't sit on a gray band.
    float shade = 0.42 * smoothstep(0.0, 1.0, uv.y);
    float3 rgb = lightMode > 0.5
        ? 1.0 - (1.0 - col.rgb) * (0.45 * (1.0 - shade))
        : col.rgb * (1.0 - shade);

    // Interleaved gradient noise: breaks up 8-bit banding in slow gradients
    float dither = (fract(52.9829189 * fract(dot(position, float2(0.06711056, 0.00583715)))) - 0.5) / 255.0;

    if (backdrop > 0.5) {
        return half4(half3(rgb + dither), 1.0h);
    }
    if (lightMode < 0.5) {
        // Additive (plusLighter) tint over the terminal
        float a = saturate(intensity);
        return half4(half3(max(rgb * a + dither, 0.0)), half(a));
    }
    // Multiply: white is identity
    return half4(half3(mix(float3(1.0), rgb, saturate(intensity * 1.5)) + dither), 1.0h);
}

[[ stitchable ]] half4 themeGradient(
    float2 position,
    half4 color,
    float2 size,
    float4 offsetsA,
    float4 offsetsB,
    half4 cPrimary,
    half4 cAccent,
    half4 cMid,
    float intensity,
    float backdrop,
    float lightMode
) {
    return themeGradientShade(position, size, offsetsA, offsetsB, cPrimary, cAccent, cMid,
                              intensity, backdrop, lightMode);
}

// MARK: - Window backdrop (ThemeGradientBackdropView)

/// Matches ThemeGradientBackdropUniforms in ThemeGradientBackdropView.swift
struct ThemeGradientBackdropUniforms {
    float2 size;        // points
    float pixelScale;   // drawable pixels per point
    float lightMode;
    float4 offsetsA;
    float4 offsetsB;
    float4 primary;
    float4 accent;
    float4 mid;
};

struct ThemeGradientBackdropVarying {
    float4 position [[position]];
};

vertex ThemeGradientBackdropVarying themeGradientBackdropVertex(uint vid [[vertex_id]]) {
    // One triangle covering the viewport
    float2 p = float2((vid << 1) & 2, vid & 2);
    ThemeGradientBackdropVarying out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

fragment half4 themeGradientBackdropFragment(
    ThemeGradientBackdropVarying in [[stage_in]],
    constant ThemeGradientBackdropUniforms &u [[buffer(0)]]
) {
    return themeGradientShade(in.position.xy / u.pixelScale, u.size, u.offsetsA, u.offsetsB,
                              half4(u.primary), half4(u.accent), half4(u.mid),
                              1.0, 1.0, u.lightMode);
}
