//
//  ThemeGradient.metal
//  rootshell
//
//  Theme-colored gradient: a primary base under four soft glows, darkened (or
//  lightened) toward the bottom. ThemeGradientSurfaceView draws the moving one
//  and ThemeGradientMotion places its glows; the style tiles draw it still.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Matches ThemeGradientUniforms in ThemeGradientSurfaceView.swift
struct ThemeGradientUniforms {
    float2 size;        // points the glows are arranged in
    float pixelScale;   // drawable pixels per point
    float lightMode;
    float4 offsetsA;    // uv offsets of glows 0 and 1
    float4 offsetsB;    // and of 2 and 3
    float4 radii;
    float4 warpPhases;
    float4 primary;
    float4 accent;
    float4 mid;
    float4 look;        // intensity, backdrop, warp amount
};

// ThemeGradientPalette.backdropShade mirrors the shading below; keep in sync.

/// A glow's (accent, mid, primary) shares along its radius: w0 at the center, clear at 1
static float3 themeGradientRamp(float t, float3 w0, float l1, float3 w1, float l2, float3 w2) {
    t = smoothstep(0.0, 1.0, t);
    if (t < l1) return mix(w0, w1, t / l1);
    if (t < l2) return mix(w1, w2, (t - l1) / (l2 - l1));
    return mix(w2, float3(0.0), (t - l2) / (1.0 - l2));
}

/// `dst` holds the accent and mid shares; the rest is primary.
static float2 themeGradientOver(float2 dst, float3 glow) {
    return glow.xy + dst * (1.0 - glow.x - glow.y - glow.z);
}

static float2 themeGradientWarp(float2 position, thread const ThemeGradientUniforms &u) {
    float s = min(u.size.x, u.size.y);
    float2 q = position / s;
    float2 bend = float2(sin(q.y * 3.1 + u.warpPhases.x) + 0.5 * sin(q.x * 2.3 + q.y * 4.7 + u.warpPhases.y),
                         sin(q.x * 2.7 + u.warpPhases.z) + 0.5 * sin(q.y * 2.1 - q.x * 4.3 + u.warpPhases.w));
    return position + bend * (0.085 * u.look.z * s);
}

static half4 themeGradientShade(float2 position, thread const ThemeGradientUniforms &u) {
    float2 size = u.size;
    // Width-based radii use the short side so landscape keeps the portrait look
    float s = min(size.x, size.y);
    float h = size.y;
    float2 p = themeGradientWarp(position, u);

    // Top-left: large and soft
    float2 c = (float2(0.10, 0.10) + u.offsetsA.xy) * size;
    float2 w = themeGradientOver(float2(0.0), themeGradientRamp(distance(p, c) / (1.05 * s * u.radii.x),
        float3(0.6, 0.0, 0.0), 0.3, float3(0.3, 0.0, 0.0), 0.7, float3(0.0, 0.15, 0.0)));

    // Bottom: below the edge, diffuse, starting at 0.2h
    c = (float2(0.70, 1.10) + u.offsetsA.zw) * size;
    w = themeGradientOver(w, themeGradientRamp((distance(p, c) - 0.2 * h) / (0.6 * h * u.radii.y),
        float3(0.0, 0.0, 0.4), 0.3, float3(0.0, 0.0, 0.2), 0.6, float3(0.0, 0.1, 0.0)));

    // Mid-right: softens the bottom corner
    c = (float2(1.00, 0.50) + u.offsetsB.xy) * size;
    w = themeGradientOver(w, themeGradientRamp(distance(p, c) / (0.65 * s * u.radii.z),
        float3(0.0, 0.4, 0.0), 0.5, float3(0.1, 0.0, 0.0), 0.75, float3(0.05, 0.0, 0.0)));

    // Center: smaller and focused
    c = (float2(0.35, 0.45) + u.offsetsB.zw) * size;
    w = themeGradientOver(w, themeGradientRamp(distance(p, c) / (0.35 * s * u.radii.w),
        float3(0.25, 0.0, 0.0), 0.4, float3(0.0, 0.15, 0.0), 0.7, float3(0.0, 0.075, 0.0)));

    // Overlapping glows stop short of the 65% accent the palette keeps text readable on.
    float glow = w.x + 0.5 * w.y;
    if (glow > 0.58) {
        float capped = 0.58 + 0.07 * (1.0 - exp((0.58 - glow) / 0.07));
        w *= capped / glow;
        glow = capped;
    }
    float3 col = u.primary.rgb + (u.accent.rgb - u.primary.rgb) * w.x + (u.mid.rgb - u.primary.rgb) * w.y;

    // Fade toward the theme's pole so light panes don't sit on a gray band.
    // Light themes keep the base pale and print the glows, or their drift wouldn't show.
    float shade = 0.42 * smoothstep(0.0, 1.0, position.y / size.y);
    float ink = mix(0.45, 0.75, glow / 0.65);
    float3 rgb = u.lightMode > 0.5 ? 1.0 - (1.0 - col) * (ink * (1.0 - shade)) : col * (1.0 - shade);

    // Interleaved gradient noise per drawn pixel: breaks up 8-bit banding
    float2 pixel = floor(position * u.pixelScale);
    float dither = 1.5 * (fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715)))) - 0.5) / 255.0;

    float intensity = u.look.x;
    if (u.look.y > 0.5) return half4(half3(rgb + dither), 1.0h);
    if (u.lightMode < 0.5) {
        // Additive (plusLighter) tint over the terminal
        float a = saturate(intensity);
        return half4(half3(max(rgb * a + dither, 0.0)), half(a));
    }
    // Multiply: white is identity
    return half4(half3(mix(float3(1.0), rgb, saturate(intensity * 1.5)) + dither), 1.0h);
}

// MARK: - Style tiles

[[ stitchable ]] half4 themeGradient(
    float2 position,
    half4 color,
    float2 size,
    half4 cPrimary,
    half4 cAccent,
    half4 cMid,
    float intensity,
    float backdrop,
    float lightMode
) {
    ThemeGradientUniforms u = {};
    u.size = size;
    u.pixelScale = 1.0;
    u.lightMode = lightMode;
    u.radii = float4(1.0);
    u.primary = float4(cPrimary);
    u.accent = float4(cAccent);
    u.mid = float4(cMid);
    u.look = float4(intensity, backdrop, 0.0, 0.0);
    return themeGradientShade(position, u);
}

// MARK: - Terminal effect and window backdrop

struct ThemeGradientVarying {
    float4 position [[position]];
};

vertex ThemeGradientVarying themeGradientVertex(uint vid [[vertex_id]]) {
    // One triangle covering the viewport
    float2 p = float2((vid << 1) & 2, vid & 2);
    ThemeGradientVarying out;
    out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

fragment half4 themeGradientFragment(
    ThemeGradientVarying in [[stage_in]],
    constant ThemeGradientUniforms &u [[buffer(0)]]
) {
    ThemeGradientUniforms local = u;
    return themeGradientShade(in.position.xy / u.pixelScale, local);
}
