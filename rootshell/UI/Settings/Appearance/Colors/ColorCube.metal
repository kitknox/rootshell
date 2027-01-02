//
//  ColorCube.metal
//  rootshell
//
//  Settings → Colors header: the terminal's 256 colors as a solid object. The
//  6×6×6 cube is six layers of glossy blocks, the 24 grays are steps in front
//  of it, and both stand before a screen that is using them. The layer behind
//  the effect is flat artwork: the terminal, and the theme's room, blurred.
//
//  World space is in blocks: x to the right, y up from the desk, z away from
//  the viewer. Blocks are solved by walking the grid, so cost does not grow
//  with their number.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

namespace colorcube {

constant int noHit = 0, block = 1, step_ = 2, glass = 3, frame_ = 4, stand = 5;
constant float gap = 0.045;          // half the space between blocks
constant float blockRadius = 0.085;
constant float deskBack = 9.5;
constant float3 keyDir = float3(-0.4650, 0.7440, -0.4805);

struct Scene {
    float3 origin[6];
    float3x3 axes[6];                // columns are the layer's own axes in the world
    device const float *colors;      // indices 16...255: linear rgb, size
    float3 cubeCenter;
    float cubeRadius;
    float4 panel;                    // bottom centre, tilt back
    float2 panelSize;
    float4 ramp;                     // left, front, step width, depth
    float2 size;
    float4 terminalArt, roomArt;
    float3 wood, keyColor;
    float light;                     // 0 for a dark theme, 1 for a light one
    float open;                      // the room goes dark behind the chart
};

struct Hit {
    float t;
    float3 n;
    int kind;
    int index;                       // into colors
    float3 local;                    // inside the block, or on the glass
    float open;                      // how much sky a block's face sees
    float3 normalLocal;
    float3 extent;                   // half its size
    float3 tilt;                     // how far its surface leans off true
    float3 rayLocal, keyLocal;       // the ray and the key light in the block's own axes
};

static float3 toLinear(float3 c) { return pow(max(c, 0.0), 2.2); }
static float3 toEncoded(float3 c) { return pow(max(c, 0.0), 1.0 / 2.2); }
static float hash2(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash2(i), hash2(i + float2(1, 0)), f.x), mix(hash2(i + float2(0, 1)), hash2(i + 1.0), f.x), f.y);
}

static float roundBox(float3 p, float3 b, float r) {
    float3 q = abs(p) - (b - r);
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0) - r;
}

static bool slab(float3 o, float3 inv, float3 b, thread float &tn, thread float &tf) {
    float3 a = (-b - o) * inv, c = (b - o) * inv;
    float3 lo = min(a, c), hi = max(a, c);
    tn = max(lo.x, max(lo.y, lo.z));
    tf = min(hi.x, min(hi.y, hi.z));
    return tf > max(tn, 0.0);
}

/// A rounded box, from where the ray enters its plain bounds.
static bool rounded(float3 o, float3 d, float3 inv, float3 b, float r, thread float &t, thread float3 &n) {
    float tn, tf;
    if (!slab(o, inv, b, tn, tf)) return false;
    float at = max(tn, 0.0);
    for (int i = 0; i < 14; i++) {
        float3 p = o + d * at;
        float s = roundBox(p, b, r);
        if (s < 0.0015) {
            t = at;
            n = normalize(sign(p) * max(abs(p) - (b - r), 1e-5));
            return true;
        }
        at += s;
        if (at > tf) return false;
    }
    return false;
}

static float3 safe(float3 d) { return select(d, float3(1e-5), abs(d) < 1e-5); }

static void hitLayers(float3 ro, float3 rd, thread const Scene &s, thread Hit &h) {
    float3 oc = ro - s.cubeCenter;
    float b = dot(oc, rd), c = dot(oc, oc) - s.cubeRadius * s.cubeRadius;
    if (b * b < c) return;
    for (int layer = 0; layer < 6; layer++) {
        float3 o = (ro - s.origin[layer]) * s.axes[layer];
        float3 d = safe(rd * s.axes[layer]);
        float3 inv = 1.0 / d;
        float tn, tf;
        if (!slab(o, inv, float3(3.0, 0.5, 3.0), tn, tf) || tn > h.t) continue;
        float3 p = o + d * (max(tn, 0.0) + 1e-4);
        int2 cell = clamp(int2(floor(p.xz + 3.0)), 0, 5);
        int2 stride = int2(sign(d.xz));
        float2 next = (float2(cell) + step(0.0, d.xz) - 3.0 - o.xz) * inv.xz;
        float2 delta = abs(inv.xz);
        for (int k = 0; k < 11; k++) {
            float3 middle = float3(float(cell.x) - 2.5, 0.0, float(cell.y) - 2.5);
            int index = layer * 36 + (5 - cell.y) * 6 + cell.x;
            float half_ = (0.5 - gap) * s.colors[index * 4 + 3];
            float t; float3 n;
            if (rounded(o - middle, d, inv, float3(half_), blockRadius, t, n)) {
                if (t < h.t) {
                    h.t = t;
                    h.n = s.axes[layer] * n;
                    h.kind = block;
                    h.index = index;
                    float3 q = o + d * t;
                    h.local = q - middle;
                    h.rayLocal = d;
                    h.keyLocal = keyDir * s.axes[layer];
                    h.normalLocal = n;
                    h.extent = half_;
                    h.tilt = s.axes[layer] * (h.local * (1.0 - abs(n))) * 0.34;
                    // A face in the gap between blocks sees little light.
                    float side = max(abs(q.x), abs(q.z));
                    h.open = clamp(1.0 - (2.955 - side) * 1.6 * (1.0 - smoothstep(0.38, 0.45, abs(q.y))), 0.1, 1.0);
                }
                break;
            }
            if (next.x < next.y) { cell.x += stride.x; next.x += delta.x; } else { cell.y += stride.y; next.y += delta.y; }
            if (any(cell < 0) || any(cell > 5)) break;
        }
    }
}

static float stepHeight(int i, thread const Scene &s) { return (0.40 + 0.036 * float(i)) * (1.0 - 0.45 * s.open); }

static void hitRamp(float3 ro, float3 rd, thread const Scene &s, thread Hit &h) {
    float w = s.ramp.z;
    float3 b = float3(w * 12.0, 0.8, s.ramp.w * 0.5);
    float3 middle = float3(s.ramp.x + b.x, 0.8, s.ramp.y + b.z);
    float3 d = safe(rd), inv = 1.0 / d;
    float tn, tf;
    if (!slab(ro - middle, inv, b, tn, tf) || tn > h.t) return;
    int cell = clamp(int(floor((ro.x + d.x * (max(tn, 0.0) + 1e-4) - s.ramp.x) / w)), 0, 23);
    for (int k = 0; k < 24; k++) {
        float tall = stepHeight(cell, s);
        float3 c = float3(s.ramp.x + (float(cell) + 0.5) * w, tall * 0.5, middle.z);
        float size = s.colors[(216 + cell) * 4 + 3];
        float t; float3 n;
        if (rounded(ro - c, d, inv, float3((w * 0.5 - 0.022) * size, tall * 0.5, b.z), 0.075, t, n)) {
            if (t < h.t) {
                h.t = t; h.n = n; h.kind = step_; h.index = 216 + cell;
                h.local = ro + d * t - c;
                h.rayLocal = d; h.keyLocal = keyDir; h.normalLocal = n;
                h.extent = float3((w * 0.5 - 0.022) * size, tall * 0.5, b.z);
                h.tilt = h.local * (1.0 - abs(n)) * 0.34;
                h.open = mix(0.35, 1.0, smoothstep(0.0, 0.3, ro.y + d.y * t));
            }
            return;
        }
        cell += d.x > 0.0 ? 1 : -1;
        if (cell < 0 || cell > 23) return;
    }
}

static void hitPanel(float3 ro, float3 rd, thread const Scene &s, thread Hit &h) {
    float c = cos(s.panel.w), n_ = sin(s.panel.w);
    float3 o = ro - s.panel.xyz;
    o = float3(o.x, c * o.y + n_ * o.z, -n_ * o.y + c * o.z);
    float3 d = safe(float3(rd.x, c * rd.y + n_ * rd.z, -n_ * rd.y + c * rd.z));
    float3 b = float3(s.panelSize * 0.5, 0.16);
    o.y -= b.y;
    float t; float3 n;
    if (rounded(o, d, 1.0 / d, b + float3(0.0, 0.0, 0.0), 0.15, t, n) && t < h.t) {
        float3 p = o + d * t;
        h.t = t;
        h.n = float3(n.x, c * n.y - n_ * n.z, n_ * n.y + c * n.z);
        h.local = float3(p.xy, 0.0);
        h.kind = n.z < -0.9 ? glass : frame_;
    }
    // The stand: a neck, and a foot on the desk.
    float3 foot = float3(s.panel.x, 0.06, s.panel.z + 1.0), sd = safe(rd);
    if (rounded(ro - foot, sd, 1.0 / sd, float3(2.1, 0.06, 1.0), 0.055, t, n) && t < h.t) {
        h.t = t; h.n = n; h.kind = stand;
    }
    float3 neck = float3(s.panel.x, 2.2, s.panel.z + 1.3);
    if (rounded(ro - neck, sd, 1.0 / sd, float3(0.55, 2.2, 0.14), 0.1, t, n) && t < h.t) {
        h.t = t; h.n = n; h.kind = stand;
    }
}

[[gnu::noinline]] static Hit trace(float3 ro, float3 rd, thread const Scene &s) {
    Hit h;
    h.t = 1e5; h.n = float3(0, 1, 0); h.kind = noHit; h.index = 0; h.local = 0.0; h.open = 1.0; h.tilt = 0.0; h.rayLocal = rd; h.keyLocal = keyDir; h.normalLocal = h.n; h.extent = 0.455;
    hitLayers(ro, rd, s, h);
    hitRamp(ro, rd, s, h);
    hitPanel(ro, rd, s, h);
    return h;
}

static float3 art(SwiftUI::Layer layer, float4 rect, float2 uv) {
    float2 at = rect.xy + clamp(uv, 0.0, 1.0) * rect.zw;
    return toLinear(float3(layer.sample(clamp(at, rect.xy + 1.0, rect.xy + rect.zw - 1.0)).rgb));
}

static float3 terminal(SwiftUI::Layer layer, float3 local, thread const Scene &s) {
    float2 inner = s.panelSize - 0.5;
    return art(layer, s.terminalArt, float2(local.x, -local.y) / inner + 0.5);
}

/// The room behind, in the direction of a ray.
static float3 surroundings(SwiftUI::Layer layer, float3 rd, thread const Scene &s) {
    float2 uv = float2(0.5 + 1.5 * rd.x / max(rd.z, 0.25), 0.10 - 2.7 * (rd.y / max(rd.z, 0.25) + 0.10));
    return art(layer, s.roomArt, uv);
}

static float backdrop(thread const Scene &s) { return 1.0 - 0.86 * s.open; }

/// What gloss mirrors: a tall window ahead and a softbox overhead.
static float3 reflected(SwiftUI::Layer layer, float3 rd, thread const Scene &s) {
    float3 c = surroundings(layer, float3(rd.x, abs(rd.y) * 0.5, max(rd.z, 0.3)), s) * 0.6;
    float2 w = rd.xy / max(rd.z, 0.05);
    float pane = rd.z > 0.05 ? smoothstep(0.62, 0.72, w.y) * (1.0 - smoothstep(1.7, 2.1, w.y)) * (1.0 - smoothstep(0.75, 1.0, abs(w.x + 0.25))) : 0.0;
    float2 v = rd.xz / max(rd.y, 0.05);
    float box = rd.y > 0.05 ? (1.0 - smoothstep(0.35, 0.6, abs(v.x + 0.7))) * (1.0 - smoothstep(0.3, 0.55, abs(v.y + 0.55))) : 0.0;
    return c + s.keyColor * (pane * 1.0 + box * 4.0);
}

static float cubeField(float3 p, thread const Scene &s) {
    float d = 1e5;
    for (int i = 0; i < 6; i++) {
        // While the cube builds itself, a layer counts for as much as its middle block has grown.
        float grown = min(s.colors[(i * 36 + 21) * 4 + 3], 1.0);
        if (grown > 0.1) d = min(d, roundBox((p - s.origin[i]) * s.axes[i], float3(2.95, 0.45, 2.95) * grown, 0.1));
    }
    return d;
}

static float field(float3 p, thread const Scene &s) {
    float d = cubeField(p, s);
    float3 middle = float3(s.ramp.x + s.ramp.z * 12.0, 0.0, s.ramp.y + s.ramp.w * 0.5);
    float tall = (0.40 + 0.036 * clamp((p.x - s.ramp.x) / s.ramp.z, 0.0, 23.0)) * (1.0 - 0.45 * s.open);
    d = min(d, roundBox(p - middle, float3(s.ramp.z * 12.0, tall, s.ramp.w * 0.5), 0.05));
    return min(d, roundBox(p - float3(s.panel.x, s.panel.y + s.panelSize.y * 0.5, s.panel.z + 0.6), float3(s.panelSize * 0.5, 0.2), 0.1));
}

[[gnu::noinline]] static float shadow(float3 p, thread const Scene &s) {
    float t = 0.15, lit = 1.0;
    for (int i = 0; i < 22; i++) {
        float d = field(p + keyDir * t, s);
        lit = min(lit, 0.5 + 4.2 * d / t);
        if (lit < 0.0 || t > 16.0) break;
        t += clamp(d * 0.8, 0.14, 1.4);
    }
    lit = clamp(lit, 0.0, 1.0);
    return lit * lit * (3.0 - 2.0 * lit);
}

/// Color the cube throws on what stands near it: the nearest blocks, blended.
static float3 spill(float3 p, thread const Scene &s) {
    float3 q = (p - s.origin[1]) * s.axes[1];
    float2 at = clamp(q.xz + 2.5, 0.0, 5.0);
    float away = length(max(abs(q.xz) - 2.95, 0.0)) + max(0.0, abs(q.y) - 3.0);
    int2 a = int2(floor(at)), b = min(a + 1, 5);
    float2 f = at - float2(a);
    float3 sum = 0.0;
    for (int i = 0; i < 4; i++) {
        int2 cell = int2(i & 1 ? b.x : a.x, i & 2 ? b.y : a.y);
        float w = (i & 1 ? f.x : 1.0 - f.x) * (i & 2 ? f.y : 1.0 - f.y);
        for (int layer = 1; layer < 5; layer++) {
            int index = (layer * 36 + (5 - cell.y) * 6 + cell.x) * 4;
            sum += w * 0.25 * min(s.colors[index + 3], 1.0) * float3(s.colors[index], s.colors[index + 1], s.colors[index + 2]);
        }
    }
    return sum * exp(-away * 0.55);
}

[[gnu::noinline]] static float3 blockColor(thread const Hit &h, float3 p, float3 rd, SwiftUI::Layer layer, thread const Scene &s) {
    float3 a = float3(s.colors[h.index * 4], s.colors[h.index * 4 + 1], s.colors[h.index * 4 + 2]);
    // Cast blocks are never quite flat, so each one catches the lights for itself.
    float3 n = normalize(h.n + h.tilt);
    float key = dot(h.n, keyDir);
    float wrap = clamp(key * 0.78 + 0.30, 0.0, 1.0);
    float sky = 0.5 + 0.5 * h.n.y;
    float3 light = s.keyColor * wrap * 1.02 + 0.13 + 0.13 * sky;
    float3 c = a * light;
    // Cast resin: light gets in at the rounded edges and comes back more saturated.
    float3 e = abs(h.local);
    float mid = e.x + e.y + e.z - max(e.x, max(e.y, e.z)) - min(e.x, min(e.y, e.z));
    float rim = h.kind == block ? smoothstep(0.30, 0.45, mid) : 0.25;
    c += a * (0.35 + 0.65 * a / max(max(a.r, max(a.g, a.b)), 0.02)) * rim * 0.34 * (0.4 + sky);
    {
        // Into the resin and out of its far side: the back edges show through, lit, and the
        // light that came in by the near corner gathers at the one opposite.
        float3 in = refract(h.rayLocal, h.normalLocal, 1.0 / 1.45);
        float3 away = (sign(in) * h.extent - h.local) / safe(in);
        float3 exit = h.local + in * min(away.x, min(away.y, away.z));
        exit /= h.extent;
        float3 x = abs(exit);
        float edge = x.x + x.y + x.z - max(x.x, max(x.y, x.z)) - min(x.x, min(x.y, x.z));
        float gather = clamp(dot(exit, -h.keyLocal) * 0.59 + 0.25, 0.0, 1.0);
        float3 deep = a * (0.35 + 0.65 * a / max(max(a.r, max(a.g, a.b)), 0.02));
        c = mix(c, deep * (0.30 + 1.05 * gather * gather + 0.75 * smoothstep(0.75, 0.99, edge)), 0.42);
    }
    c *= h.open;
    float glow = clamp((s.colors[h.index * 4 + 3] - 1.0) * 10.0, 0.0, 1.0);
    c = mix(c, a * (1.0 + 0.5 * rim) + 0.05 * rim, glow);
    // The key light itself, small and bright.
    float3 halfway = normalize(keyDir - rd);
    c += s.keyColor * pow(clamp(dot(n, halfway), 0.0, 1.0), 420.0) * 1.6 * h.open;
    float cosine = clamp(-dot(n, rd), 0.0, 1.0);
    float fresnel = 0.035 + 0.62 * pow(1.0 - cosine, 5.0);
    c += reflected(layer, reflect(rd, n), s) * fresnel * h.open;
    // The chosen one is outlined, in whichever of black and white shows on it.
    float3 in_ = h.extent - abs(h.local);
    float second = in_.x + in_.y + in_.z - max(in_.x, max(in_.y, in_.z)) - min(in_.x, min(in_.y, in_.z));
    // Wider on a face seen at a slant, so all four sides of it show.
    float wide = mix(0.17, 0.085, clamp(-dot(h.n, rd), 0.0, 1.0));
    float line = glow * (1.0 - smoothstep(wide, wide + 0.02, second));
    return mix(c, dot(a, float3(0.2126, 0.7152, 0.0722)) > 0.3 ? float3(0.005) : float3(0.95), line);
}

static float3 panelColor(thread const Hit &h, float3 p, float3 rd, SwiftUI::Layer layer, thread const Scene &s) {
    float2 q = abs(h.local.xy) - (s.panelSize * 0.5 - 0.25 - 0.18);
    float edge = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - 0.18;
    float3 bezel = float3(0.012) + 0.02 * h.n.y;
    if (h.kind == frame_) return float3(0.16, 0.165, 0.18) * (0.35 + 0.9 * clamp(dot(h.n, keyDir), 0.0, 1.0)) * backdrop(s);
    float3 screen = terminal(layer, h.local, s);
    float3 c = mix(screen, bezel, smoothstep(-0.02, 0.02, edge));
    // The cube's light across the glass.
    return (c + spill(p + float3(0.0, 0.0, -1.5), s) * 0.16) * backdrop(s);
}

static float3 shadeSolid(thread const Hit &h, float3 p, float3 rd, SwiftUI::Layer layer, thread const Scene &s) {
    if (h.kind == block || h.kind == step_) return blockColor(h, p, rd, layer, s);
    if (h.kind == glass || h.kind == frame_) return panelColor(h, p, rd, layer, s);
    return mix(float3(0.07, 0.072, 0.08), float3(0.42, 0.43, 0.45), s.light) * (0.25 + 0.75 * clamp(dot(h.n, keyDir), 0.0, 1.0)) * 1.4 * backdrop(s);
}

[[gnu::noinline]] static float3 deskColor(float3 p, float3 rd, SwiftUI::Layer layer, thread const Scene &s) {
    float plank = floor((p.z + 20.0) / 2.7);
    float2 g = float2(p.x * 0.16 + plank * 7.3, p.z * 2.3);
    float grain = noise(g * float2(1.0, 1.6)) * 0.55 + noise(g * float2(3.0, 6.0)) * 0.3 + noise(g * float2(8.0, 17.0)) * 0.15;
    float3 wood = s.wood * (0.72 + 0.5 * grain) * (0.93 + 0.14 * hash2(float2(plank, 3.0)));
    float seam = abs(fract((p.z + 20.0) / 2.7) - 0.5);
    wood *= 1.0 - 0.45 * smoothstep(0.488, 0.498, seam);

    float lit = shadow(p, s);
    float near = clamp(field(p + float3(0.0, 0.35, 0.0), s) / 0.9, 0.0, 1.0);
    float pool = exp(-dot((p.xz - float2(1.0, -1.0)) * float2(0.055, 0.085), (p.xz - float2(1.0, -1.0)) * float2(0.055, 0.085)));
    float3 c = wood * (s.keyColor * lit * mix(mix(0.03, 0.72, pool), mix(0.55, 0.95, pool), s.light) + mix(0.055, 0.42, s.light)) * mix(0.45, 1.0, near);
    c += (wood * 1.6 + 0.02) * spill(p, s) * 0.85;
    c *= mix(1.0, 0.2, s.open);

    // Varnish: one mirrored ray, softer the higher the thing it shows.
    float fresnel = 0.05 + 0.75 * pow(1.0 - clamp(-rd.y, 0.0, 1.0), 4.0);
    float3 mirror = 0.0;
    for (int i = 0; i < 2; i++) {
        float2 jitter = float2(hash2(p.xz * 91.0 + float(i) * 5.3), hash2(p.zx * 77.0 + float(i) * 9.1)) - 0.5;
        float3 r = normalize(reflect(rd, float3(0, 1, 0)) + float3(jitter.x * 0.05, 0.0, jitter.y * 0.16));
        Hit m = trace(p + float3(0.0, 0.002, 0.0), r, s);
        float height = m.kind == noHit ? 1.0 : clamp(r.y * m.t / 6.0, 0.0, 1.0);
        mirror += (m.kind == noHit ? surroundings(layer, r, s) * backdrop(s) : shadeSolid(m, p + r * m.t, r, layer, s)) * mix(1.0, 0.35, height);
    }
    return c + mirror * 0.5 * fresnel * mix(0.75, 1.0, s.light) * mix(1.0, 0.4, s.open);
}

} // namespace colorcube

[[ stitchable ]] half4 colorCube(
    float2 position, SwiftUI::Layer layer,
    float2 size, float4 eyeFocal, float4 view, float2 centre,
    float4 panel, float3 panelSize, float4 ramp, float4 bound,
    float4 terminalArt, float4 roomArt,
    half4 wood, half4 key,
    device const void *layerData, int layerCount,
    device const void *colorData, int colorCount
) {
    using namespace colorcube;
    Scene s;
    device const float *f = (device const float *)layerData;
    for (int i = 0; i < 6; i++, f += 12) {
        s.origin[i] = float3(f[0], f[1], f[2]);
        s.axes[i] = float3x3(float3(f[3], f[4], f[5]), float3(f[6], f[7], f[8]), float3(f[9], f[10], f[11]));
    }
    s.colors = (device const float *)colorData;
    s.cubeCenter = bound.xyz; s.cubeRadius = bound.w;
    s.panel = panel; s.panelSize = panelSize.xy; s.ramp = ramp;
    s.size = size; s.terminalArt = terminalArt; s.roomArt = roomArt;
    s.wood = toLinear(float3(wood.rgb));
    s.keyColor = float3(key.rgb);
    s.light = view.z;
    s.open = panelSize.z;

    float cp = cos(view.x), sp = sin(view.x);
    float3 fw = float3(0.0, -sp, cp), up = float3(0.0, cp, sp);
    float3 ro = eyeFocal.xyz;
    float3 sum = 0.0, desk = 0.0;
    bool hasDesk = false;
    int samples = int(view.w);
    for (int i = 0; i < samples; i++) {
        // Rotated grid, in points.
        float2 jitter = samples == 1 ? float2(0.0) : (float2(float(i & 1), float(i >> 1)) - 0.5) * 0.5;
        jitter = float2(jitter.x * 0.894 - jitter.y * 0.447, jitter.x * 0.447 + jitter.y * 0.894) * 1.1 / view.y;
        float2 at = (position + jitter - centre) / eyeFocal.w;
        float3 rd = normalize(fw + float3(1, 0, 0) * at.x - up * at.y);
        Hit h = trace(ro, rd, s);
        float floorT = rd.y < 0.0 ? -ro.y / rd.y : 1e5;
        float3 c;
        if (floorT < h.t && ro.z + rd.z * floorT < deskBack) {
            // The desk is smooth and costs the most, so one look serves the whole pixel.
            if (!hasDesk) { desk = deskColor(ro + rd * floorT, rd, layer, s); hasDesk = true; }
            c = desk;
        } else if (h.kind != noHit) {
            c = shadeSolid(h, ro + rd * h.t, rd, layer, s);
        } else {
            c = surroundings(layer, rd, s) * backdrop(s);
        }
        // Highlights roll off; everything a swatch needs stays exact.
        c = select(c, 0.8 + 0.2 * (1.0 - exp(-(c - 0.8) / 0.2)), c > 0.8);
        sum += toEncoded(c);
    }
    float3 c = sum / float(samples);
    c += (hash2(position) - 0.5) / 255.0;
    return half4(half3(c), 1.0h);
}
