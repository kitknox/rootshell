// ButterflyFlower.metal
// rootshell
// The wildflower a butterfly lands on: a stem with leaves, one ring or more
// of petals, and a domed centre packed with florets in a sunflower spiral.

#include "ButterflyShared.h"

struct BFFlower {
    float4 foot;        // xy points, z bloom radius in points, w presence
    float4 bend;        // xy points, z stem half width, w how far up it is
    float4 bloom;       // xy points, z how open, w seconds
    float4 across, ahead, out; // the bloom's axes in view space
    float4 petals;      // count, length, half width, layers (in bloom radii)
    float4 carriage;    // resting angle, curl along the petal, cup across it, notch at the tip
    float4 disc;        // radius, dome height, floret size, seed
    float4 petal, petalTip, discLow, discHigh, stem, leaf;
};

constant float flEye = 6.0;

static float2 flScreen(float3 v, constant BFFlower &f) {
    return f.bloom.xy + float2(v.x, -v.y) * f.foot.z * flEye / (flEye - v.z);
}
static float3 flView(float3 m, constant BFFlower &f) { return f.across.xyz * m.x + f.ahead.xyz * m.y + f.out.xyz * m.z; }

struct FLVertex {
    float4 position [[position]];
    float3 normal;
    float3 view;
    float2 at;          // along and across
    float4 color;       // w: seed
    float shade;
};

static float2 flGrid(uint id, int columns, int rows) {
    uint quad = id / 6, corner = id % 6;
    float2 at = float2(quad % columns, quad / columns);
    return (at + float2(corner == 1 || corner == 2 || corner == 4, corner == 2 || corner == 4 || corner == 5)) / float2(columns, rows);
}

// MARK: - Petals

static float3 flPetal(float2 g, float turn, float layer, float seed, constant BFFlower &f) {
    float u = g.x, v = g.y * 2 - 1;
    float open = saturate(f.bloom.z * 1.25 - 0.25 * bfHash(float2(seed, 3)));
    float long1 = f.petals.y * (0.92 + 0.14 * bfHash(float2(seed, 1))) * (1 - 0.16 * layer) * mix(0.62, 1.0, open);
    float shape = pow(smoothstep(0.0, 0.42, u), 0.55) * sqrt(saturate(1 - pow(saturate((u - 0.50) / 0.54), 2.8)));
    float width = f.petals.z * mix(0.30, 1.0, shape) * step(0.0, u) * mix(0.55, 1.0, open);
    // Teeth at the tip.
    float tip = 1 - f.carriage.w * (0.5 + 0.5 * cos(v * 6.5 + bfHash(float2(seed, 6)) * 0.8)) * smoothstep(0.6, 1.0, u) * (1 - 0.6 * v * v);
    float start = mix(1.45, f.carriage.x + 0.16 * layer + 0.10 * (bfHash(float2(seed, 2)) - 0.5), open);
    float curl = mix(-0.35, f.carriage.y + 0.22 * (bfHash(float2(seed, 5)) - 0.5), open);
    float s = u * long1 * tip;
    float end = start + curl * u;
    float2 arc = abs(curl) < 1e-3 ? s * float2(cos(start), sin(start))
                                  : s * float2(sin(end) - sin(start), cos(start) - cos(end)) / (curl * max(u, 1e-3)) * 1.0;
    if (u < 1e-3) { arc = 0; }
    float side = v * width;
    float cup = f.carriage.z * width * (v * v) * open + 0.010 * sin(u * 9 + seed * 7) * v;
    float3 local = float3(side, f.disc.x * 0.80 + arc.x - sin(start) * 0.0, arc.y + cup - 0.02 * layer);
    float c = cos(turn), sn = sin(turn);
    return float3(c * local.x + sn * local.y, -sn * local.x + c * local.y, local.z);
}

vertex FLVertex butterflyPetalVertex(uint id [[vertex_id]], uint which [[instance_id]], constant BFTile &tile [[buffer(0)]], constant BFFlower &f [[buffer(1)]]) {
    float2 g = flGrid(id, 10, 6);
    // Lower layers first, so the upper ones lie on top.
    float layer = f.petals.w - 1 - floor(float(which) / f.petals.x), seed = float(which) + f.disc.w;
    float turn = 6.28319 * (float(which) + 0.5 * layer + 0.22 * (bfHash(float2(seed, 9)) - 0.5)) / f.petals.x;
    const float e = 0.03;
    float3 m = flPetal(g, turn, layer, seed, f);
    float3 du = flPetal(float2(min(g.x + e, 0.97), g.y), turn, layer, seed, f) - flPetal(float2(min(g.x + e, 0.97) - e, g.y), turn, layer, seed, f);
    float3 dv = flPetal(float2(max(g.x, 0.05), min(g.y + e, 1.0)), turn, layer, seed, f) - flPetal(float2(max(g.x, 0.05), min(g.y + e, 1.0) - e), turn, layer, seed, f);
    FLVertex out;
    out.view = flView(m, f);
    out.normal = flView(normalize(cross(dv, du)), f);
    out.at = float2(g.x, g.y * 2 - 1);
    out.color = float4(mix(f.petal.rgb, f.petalTip.rgb, smoothstep(0.05, 0.95, g.x)) * mix(0.88, 1.12, bfHash(float2(seed, 4))), seed);
    // Darker by the centre, and where it tucks under its neighbour.
    out.shade = mix(0.34, 1.0, smoothstep(0.0, 0.38, g.x)) * (1 - 0.18 * layer) * mix(0.80, 1.0, smoothstep(0.0, 0.45, g.y));
    out.position = bfClip(flScreen(out.view, f), out.view.z, tile);
    return out;
}

static float3 flLight(float3 color, float3 n, float3 v, float thin, constant BFTile &tile) {
    float3 ambient = mix(tile.ambientLow.rgb, tile.ambientHigh.rgb, n.y * 0.5 + 0.5);
    float lit = dot(n, tile.key.xyz), rim = dot(n, tile.back.xyz);
    float3 light = ambient + tile.keyColor.rgb * saturate(lit * 0.8 + 0.2) + tile.backColor.rgb * saturate(rim);
    float3 through = tile.keyColor.rgb * saturate(-lit) + tile.backColor.rgb * saturate(-rim);
    float ndv = saturate(dot(n, v));
    return color * light + color * mix(color, float3(1), 0.25) * through * thin + tile.ambientHigh.rgb * 0.12 * pow(1 - ndv, 3);
}

fragment float4 butterflyPetal(FLVertex in [[stage_in]], constant BFTile &tile [[buffer(0)]], constant BFFlower &f [[buffer(1)]]) {
    float3 n = normalize(in.normal), v = normalize(float3(-in.view.xy, flEye - in.view.z));
    if (dot(n, v) < 0) { n = -n; }
    float seed = in.color.w;
    // Fine lengthwise veins, strongest near the foot.
    float vein = bfNoise(float2(in.at.y * 13 + seed * 7, in.at.x * 2.2)) * 0.6 + bfNoise(float2(in.at.y * 31 + seed * 3, in.at.x * 3)) * 0.4;
    float ridge = 0.5 + 0.5 * cos(in.at.y * 15.7);
    float3 color = in.color.rgb * mix(0.78, 1.14, vein) * mix(0.94, 1.03, ridge);
    color = mix(color, color * color * 1.3, 0.55 * smoothstep(0.45, 0.0, in.at.x));
    n = normalize(n + f.across.xyz * (vein - 0.5) * 0.25);
    float3 lit = flLight(color, n, v, 0.85, tile) * in.shade;
    return bfInk(bfEncode(bfShoulder(lit)), f.foot.w, tile);
}

// MARK: - Centre

struct FLFloretVertex {
    float4 position [[position]];
    float2 at;
    float3 normal;
    float3 color;
    float shade;
};

/// The dome under the florets.
vertex FLFloretVertex butterflyDomeVertex(uint id [[vertex_id]], constant BFTile &tile [[buffer(0)]], constant BFFlower &f [[buffer(1)]]) {
    float2 g = flGrid(id, 18, 5);
    float a = g.x * 6.28319, r = g.y;
    float3 m = float3(cos(a) * r * f.disc.x, sin(a) * r * f.disc.x, f.disc.y * (1 - r * r));
    float3 v = flView(m, f);
    FLFloretVertex out;
    out.position = bfClip(flScreen(v, f), v.z, tile);
    out.at = 0;
    out.normal = flView(normalize(float3(m.xy * 2 * f.disc.y / max(f.disc.x, 0.01), f.disc.x)), f);
    out.color = f.discLow.rgb * 0.6;
    out.shade = 1;
    return out;
}

fragment float4 butterflyDome(FLFloretVertex in [[stage_in]], constant BFTile &tile [[buffer(0)]], constant BFFlower &f [[buffer(1)]]) {
    float3 lit = flLight(in.color, normalize(in.normal), float3(0, 0, 1), 0, tile);
    return bfInk(bfEncode(bfShoulder(lit)), f.foot.w, tile);
}

/// Each floret is a small spike standing out of the dome.
vertex FLFloretVertex butterflyFloretVertex(uint id [[vertex_id]], uint which [[instance_id]], constant BFTile &tile [[buffer(0)]], constant BFFlower &f [[buffer(1)]]) {
    const float count = 170;
    // From the rim inward, so nearer spikes cover those behind.
    float i = count - 1 - float(which), r = sqrt((i + 0.5) / count), a = i * 2.39996 + f.disc.w;
    float3 foot = float3(cos(a) * r * f.disc.x, sin(a) * r * f.disc.x, f.disc.y * (1 - r * r));
    float3 n = normalize(float3(foot.xy * 2 * f.disc.y / max(f.disc.x, 0.01), f.disc.x));
    float grown = f.bloom.z * mix(1.0, 0.72, smoothstep(0.55, 0.0, r));
    float tall = f.disc.z * mix(1.1, 0.8, r) * (0.85 + 0.3 * bfHash(float2(i, 5))) * grown;
    float3 v0 = flView(foot, f), v1 = flView(foot + n * tall, f);
    float2 p0 = flScreen(v0, f), p1 = flScreen(v1, f);
    float2 along = p1 - p0, across = float2(-along.y, along.x) / max(length(along), 1e-3);
    float wide = max(f.disc.x * 0.075 * f.foot.z, 0.5 / tile.look.y);
    if (length(along) < wide) { across = float2(1, 0); along = float2(0, -1) * wide; }
    float2 c = float2(id & 1 ? 1 : -1, id & 2 ? 1 : 0);
    FLFloretVertex out;
    float2 lift = normalize(along) * wide * 0.8;
    out.position = bfClip(p0 - lift + (along + 2 * lift) * c.y + across * wide * c.x, mix(v0.z, v1.z, c.y) + 0.02, tile);
    out.at = float2(c.x, c.y);
    out.normal = flView(n, f);
    out.color = mix(f.discLow.rgb, f.discHigh.rgb, smoothstep(0.15, 0.95, c.y) * mix(0.55, 1.0, r));
    out.shade = mix(0.35, 1.0, c.y);
    return out;
}

fragment float4 butterflyFloret(FLFloretVertex in [[stage_in]], constant BFTile &tile [[buffer(0)]], constant BFFlower &f [[buffer(1)]]) {
    float edge = mix(1.0, 0.45, in.at.y);
    if (abs(in.at.x) > edge) { discard_fragment(); }
    float3 n = normalize(in.normal + float3(in.at.x * 0.9, 0.2, 0.4));
    float3 lit = flLight(in.color, n, float3(0, 0, 1), 0.3, tile) * in.shade;
    lit += tile.keyColor.rgb * 0.10 * pow(saturate(n.y * 0.5 + n.z * 0.6), 6) * in.at.y;
    return bfInk(bfEncode(bfShoulder(lit)), f.foot.w, tile);
}

// MARK: - Stem and leaves

static float2 flStem(float t, constant BFFlower &f) {
    float u = 1 - t;
    return f.foot.xy * u * u + f.bend.xy * 2 * u * t + f.bloom.xy * t * t;
}
static float2 flStemWay(float t, constant BFFlower &f) {
    return normalize(2 * (1 - t) * (f.bend.xy - f.foot.xy) + 2 * t * (f.bloom.xy - f.bend.xy) + float2(0, -1e-3));
}

struct FLStemVertex {
    float4 position [[position]];
    float across;
    float along;
};

vertex FLStemVertex butterflyStemVertex(uint id [[vertex_id]], constant BFTile &tile [[buffer(0)]], constant BFFlower &f [[buffer(1)]]) {
    float t = float(id / 2) / 24.0, side = (id & 1) == 0 ? -1 : 1;
    float2 p = flStem(t, f), d = flStemWay(t, f);
    // Swells into the cup beneath the petals.
    float width = f.bend.z * mix(1.25, 0.85, t) * (1 + 1.9 * smoothstep(0.955, 1.0, t));
    FLStemVertex out;
    out.position = bfClip(p + float2(-d.y, d.x) * side * width, -2.0, tile);
    out.across = side;
    out.along = t * length(f.foot.xy - f.bloom.xy);
    return out;
}

fragment float4 butterflyStem(FLStemVertex in [[stage_in]], constant BFTile &tile [[buffer(0)]], constant BFFlower &f [[buffer(1)]]) {
    float3 n = float3(in.across, 0.1, sqrt(saturate(1 - in.across * in.across)));
    float rib = 0.5 + 0.5 * cos(in.across * 11 + in.along * 0.02);
    float3 color = f.stem.rgb * mix(0.82, 1.12, rib) * mix(0.9, 1.1, bfNoise(float2(in.across * 3, in.along * 0.35)));
    return bfInk(bfEncode(bfShoulder(flLight(color, normalize(n), float3(0, 0, 1), 0.2, tile))), f.foot.w, tile);
}

struct FLLeafVertex {
    float4 position [[position]];
    float2 at;
    float3 normal;
    float seed;
};

/// Leaves climb the stem in turn, each arching out and drooping at the tip.
static float3 flLeaf(float2 g, uint which, constant BFFlower &f) {
    float seed = float(which) * 3.7 + f.disc.w, side = (which & 1) == 0 ? 1 : -1;
    float t = 0.14 + 0.17 * float(which) + 0.05 * bfHash(float2(seed, 1));
    float grown = smoothstep(t * 0.75, t * 0.75 + 0.42, f.bend.w);
    float size = f.foot.z * mix(1.75, 0.70, t / 0.8) * (0.85 + 0.3 * bfHash(float2(seed, 2))) * grown;
    float2 p = flStem(t, f), d = flStemWay(t, f);
    float lift = 0.85 - 0.25 * bfHash(float2(seed, 3)) + 0.05 * sin(f.bloom.w * 1.1 + seed);
    float droop = -1.15 - 0.4 * bfHash(float2(seed, 4));
    float u = g.x, end = lift + droop * u;
    float2 arc = u < 1e-3 ? float2(0) : size * float2(sin(end) - sin(lift), cos(lift) - cos(end)) / droop;
    float wide = size * 0.115 * pow(saturate(sin(3.14159 * pow(u, 0.62))), 0.9) * (1 + 0.05 * sin(u * 34 + g.y * 5));
    float v = g.y * 2 - 1;
    // Seen partly edge-on, folded along the midrib.
    float2 spine = float2(side * arc.x, -arc.y);
    float2 way = normalize(float2(side * cos(end), -sin(end)));
    float2 across = float2(-way.y, way.x) * side;
    float2 q = p + spine + d * 0 + across * v * wide * (v > 0 ? 0.80 : 1.0);
    return float3(q, abs(v) * wide);
}

vertex FLLeafVertex butterflyLeafVertex(uint id [[vertex_id]], uint which [[instance_id]], constant BFTile &tile [[buffer(0)]], constant BFFlower &f [[buffer(1)]]) {
    float2 g = flGrid(id, 14, 4);
    float3 p = flLeaf(g, which, f);
    float v = g.y * 2 - 1;
    FLLeafVertex out;
    out.position = bfClip(p.xy, -2.4 + 0.02 * float(which), tile);
    out.at = float2(g.x, v);
    float side = (which & 1) == 0 ? 1 : -1;
    out.normal = normalize(float3(side * (0.25 + 0.5 * g.x), 0.55 - v * 0.75, 0.75 - 0.2 * g.x));
    out.seed = float(which);
    return out;
}

fragment float4 butterflyLeaf(FLLeafVertex in [[stage_in]], constant BFTile &tile [[buffer(0)]], constant BFFlower &f [[buffer(1)]]) {
    float u = in.at.x, v = in.at.y;
    float ribs = abs(fract((u * 7.5 - abs(v) * 1.1)) - 0.5) * 2;
    float mid = smoothstep(0.10, 0.02, abs(v));
    float3 color = f.leaf.rgb * mix(0.86, 1.06, smoothstep(0.0, 0.5, ribs)) * mix(0.82, 1.16, bfFbm(float2(u * 9, v * 3) + in.seed * 9));
    color = mix(color, f.stem.rgb * 1.15, mid * 0.55);
    // One half lies in the fold's shade, and the foot in the stem's.
    color *= (v > 0 ? 0.68 : 1.0) * mix(0.55, 1.0, smoothstep(0.0, 0.22, u));
    float3 n = normalize(in.normal + float3(0, (ribs - 0.5) * 0.20, 0));
    return bfInk(bfEncode(bfShoulder(flLight(color, n, float3(0, 0, 1), 0.7, tile))), f.foot.w, tile);
}
