#pragma once
#include "../TabClose/TabCloseShaderCommon.h"

// Lengths are in points unless a name says px. Colors are sRGB-encoded.
namespace pane_focus {
using tab_close::ScreenVertex;
using tab_close::fbm;
using tab_close::hash;
using tab_close::noise;
using tab_close::rotate;
constexpr constant float pi = M_PI_F;

// Matches PaneFocusPictureUniforms.
struct PictureUniforms {
    float2 size;        // px
    float time, seed;
    float2 origin;      // Where focus arrives in a gaining pane, or leaves a losing one.
    float2 direction;   // Unit vector from the old pane to the new one.
    float scale;        // px per point
    float strength;
    float gaining;
    float touched;      // The origin is a finger, not the edge between the panes.
    float4 tint;
    float4 paper;       // The pane's background, luma in w.
    float extended;     // The source is extended linear light.
};

// Matches PaneFocusLightUniforms. Rects are x, y, width, height.
struct LightUniforms {
    float2 size;        // px
    float time, seed;
    float4 from, to;
    float2 direction, exit;
    float2 entry;
    float2 radius;      // Corner radius of `from` and `to`.
    float2 plays;       // Whether `from` and `to` animate.
    float2 standIn;     // Whether each needs a sheen in place of its picture.
    float4 tint;
    float4 paper;
    float scale, strength, touched, iridescent;
};

// A sweep leans so it reads as light on a sheet, but less in a tall, narrow
// pane, where a full lean would creep in from one corner.
static inline float2 leaning(float2 direction, float2 pane) {
    float2 across = float2(-direction.y, direction.x);
    float length_ = dot(pane, abs(direction)), breadth = max(dot(pane, abs(across)), 1.0);
    return normalize(rotate(direction, min(.30, atan(.45*length_/breadth))));
}

static inline float bump(float t, float a, float b) {
    float x = saturate((t - a)/(b - a));
    float s = sin(pi*x);
    return s*s;
}

static inline float fadeOut(float t, float a, float b) { return 1.0 - smoothstep(a, b, t); }

// Shrinks every length in a pane too small for it, such as the settings preview.
static inline float unitFor(float2 pane) { return clamp(min(pane.x, pane.y)/340.0, .34, 1.0); }

static inline float luma(float3 c) { return dot(c, float3(.2126, .7152, .0722)); }
static inline float night(float4 paper) { return 1.0 - smoothstep(.35, .65, paper.w); }

// A foil's diffraction orders: saturated, evenly bright, and free of muddy hues.
static inline float3 spectrum(float x) {
    float3 c = .5 + .5*cos(2.0*pi*(x + float3(.0, .33, .67)));
    return mix(c, float3(luma(c)), .12);
}

// Value noise and its gradient.
static inline float3 slopedNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f*f*f*(f*(f*6.0 - 15.0) + 10.0), du = 30.0*f*f*(f*(f - 2.0) + 1.0);
    float a = hash(i), b = hash(i + float2(1,0)), c = hash(i + float2(0,1)), d = hash(i + 1);
    float k = a - b - c + d;
    return float3(a + (b - a)*u.x + (c - a)*u.y + k*u.x*u.y,
                  du*float2(b - a + k*u.y, c - a + k*u.x));
}

static inline float roundedBox(float2 p, float4 rect, float r) {
    float2 half_ = rect.zw*.5;
    r = min(r, min(half_.x, half_.y));
    float2 q = abs(p - rect.xy - half_) - half_ + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// Clockwise distance along a rectangle's outline from its top left corner to
// the outline point nearest p.
static inline float outlinePosition(float2 p, float4 rect) {
    float2 q = clamp(p - rect.xy, 0.0, rect.zw);
    float w = rect.z, h = rect.w;
    float top = q.y, right = w - q.x, bottom = h - q.y, left = q.x;
    float nearest = min(min(top, bottom), min(left, right));
    if (nearest == top) return q.x;
    if (nearest == right) return w + q.y;
    if (nearest == bottom) return w + h + (w - q.x);
    return 2.0*w + h + (h - q.y);
}

struct OutlinePoint { float2 at, outward; };

static inline OutlinePoint outlinePoint(float s, float4 rect) {
    float w = rect.z, h = rect.w, around = 2.0*(w + h);
    s = fmod(fmod(s, around) + around, around);
    if (s < w) return { rect.xy + float2(s, 0), float2(0,-1) };
    s -= w;
    if (s < h) return { rect.xy + float2(w, s), float2(1,0) };
    s -= h;
    if (s < w) return { rect.xy + float2(w - s, h), float2(0,1) };
    s -= w;
    return { rect.xy + float2(0, h - s), float2(-1,0) };
}

// How far around the outline p lies from the entry point: 0 there, 1 at the far side.
static inline float outlineReach(float2 p, float4 rect, float2 entry) {
    float around = 2.0*(rect.z + rect.w);
    float d = abs(outlinePosition(p, rect) - outlinePosition(entry, rect));
    return min(d, around - d)/(.5*around);
}

// Light over a dark pane adds up; on a light pane the same amount has to be ink.
static inline float4 glow(float3 color, float amount, float dark) {
    amount = max(amount, 0.0);
    float3 ink = color*mix(.72, 1.0, dark);
    return float4(ink*amount, saturate(amount)*mix(1.0, .30, dark));
}

static inline float4 over(float4 top, float4 bottom) { return top + bottom*(1.0 - saturate(top.a)); }
}
