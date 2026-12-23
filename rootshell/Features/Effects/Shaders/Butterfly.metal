// Butterfly.metal
// rootshell
// Draws one butterfly: four bending wing sheets, a furred body, and the
// strands that make its antennae, legs and tongue. View space is x right,
// y up, z toward the viewer, measured in forewing lengths.

#include "ButterflyShared.h"

constant float bfEye = 5.5;      // viewer's distance, in forewing lengths
constant int bfGrid = 14;        // wing sheet quads per side
constexpr sampler bfWingSampler(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));
constexpr sampler bfBlurSampler(filter::linear, mip_filter::linear, address::clamp_to_zero);

static float3 bfToView(float3 m, constant BFButterfly &b) {
    return b.right.xyz * m.x + b.forward.xyz * m.y + b.up.xyz * m.z;
}
static float2 bfToScreen(float3 v, constant BFButterfly &b) {
    float k = bfEye / (bfEye - v.z) * b.place.z;
    return b.place.xy + float2(v.x, -v.y) * k;
}

// MARK: - Wings

struct BFWingVertex {
    float4 position [[position]];
    float2 uv;
    float3 view;
    float3 normal;     // out of the upper side
    float3 across, ahead;
    float side [[flat]];
    int slice [[flat]];
};

/// Where a spot on the right wing's sheet sits in the body's space. The sheet
/// curls along its span as the tip trails the stroke, and twists as its rear
/// edge trails the front; both keep their length.
static float3 bfWingPoint(float2 q, float4 pose, bool hind, constant BFButterfly &b) {
    float cs = cos(pose.z), sn = sin(pose.z);
    float2 p = float2(cs * q.x - sn * q.y, sn * q.x + cs * q.y);
    float chord = max(0.0, (hind ? 0.10 : 0.78 * q.x) - q.y);
    float ripple = b.body.w * chord * sin(b.body.z - chord * 9 + q.x * 3 + (hind ? 1.7 : 0));
    float angle = pose.x - pose.w * chord + ripple;
    float bend = pose.y;
    float x = max(p.x, -0.05), end = angle + bend * x;
    float2 sheet = abs(bend) < 1e-3 ? x * float2(cos(angle + bend * x * 0.5), sin(angle + bend * x * 0.5))
                                    : float2(sin(end) - sin(angle), cos(angle) - cos(end)) / bend;
    float lift = (hind ? -0.010 : 0.010) * smoothstep(0.02, 0.2, x);
    return float3(sheet.x + 0.030 - lift * sin(angle), p.y + (hind ? -0.020 : 0.052), sheet.y + 0.022 + lift * cos(angle));
}

static float2 bfGridPoint(uint id) {
    uint quad = id / 6, corner = id % 6;
    float2 at = float2(quad % bfGrid, quad / bfGrid);
    float2 c = float2(corner == 1 || corner == 2 || corner == 4, corner == 2 || corner == 4 || corner == 5);
    return (at + c) / float(bfGrid);
}

vertex BFWingVertex butterflyWingVertex(uint id [[vertex_id]], constant BFTile &tile [[buffer(0)]],
                                        constant BFButterfly &b [[buffer(1)]], constant int2 &which [[buffer(2)]]) {
    int wing = which.x;
    bool hind = wing >= 2;
    float side = (wing & 1) == 0 ? -1 : 1;
    float4 rect = b.rects[hind ? 1 : 0], pose = b.wings[wing];
    float2 uv = bfGridPoint(id), q = rect.xy + uv * rect.zw;
    const float e = 0.012;
    float3 m = bfWingPoint(q, pose, hind, b);
    float3 dx = (bfWingPoint(q + float2(e, 0), pose, hind, b) - m) / e;
    float3 dy = (bfWingPoint(q + float2(0, e), pose, hind, b) - m) / e;
    float3 n = normalize(cross(dx, dy));
    float3 mirror = float3(side, 1, 1);
    BFWingVertex out;
    out.view = bfToView(m * mirror, b);
    out.normal = bfToView(n * mirror, b);
    out.across = bfToView(dx * mirror, b);
    out.ahead = bfToView(dy * mirror, b);
    out.uv = uv;
    out.side = side;
    out.slice = hind ? 2 : 0;
    out.position = bfClip(bfToScreen(out.view, b), out.view.z, tile);
    // The sheet on top of its pair wins wherever the two touch.
    out.position.z = saturate(out.position.z - 0.02 * float(which.y));
    return out;
}

fragment float4 butterflyWing(BFWingVertex in [[stage_in]], constant BFTile &tile [[buffer(0)]], constant BFButterfly &b [[buffer(1)]],
                              texture2d_array<float> pigment [[texture(0)]], texture2d_array<float> relief [[texture(1)]]) {
    float3 toEye = normalize(float3(-in.view.xy, bfEye - in.view.z));
    bool upper = dot(in.normal, toEye) > 0;
    int near = in.slice + (upper ? 0 : 1), far = in.slice + (upper ? 1 : 0);
    float4 front = pigment.sample(bfWingSampler, in.uv, near);
    float cover = saturate((front.a - 0.5) / max(fwidth(front.a), 1e-4) + 0.5);
    if (cover < 0.01) { discard_fragment(); }
    float4 form = relief.sample(bfWingSampler, in.uv, near);
    float3 behind = pigment.sample(bfWingSampler, in.uv, far).rgb;

    float2 slope = (form.xy * 2 - 1) / 1.6;
    float3 n = normalize(normalize(in.normal) - normalize(in.across) * slope.x - normalize(in.ahead) * slope.y);
    if (!upper) { n = -n; }
    float ndv = saturate(dot(n, toEye));
    float3 key = tile.key.xyz, half1 = normalize(key + toEye);
    float lit = dot(n, key), lit2 = dot(n, tile.back.xyz);

    // Light off the near face, and light that came through the sheet.
    float3 ambient = mix(tile.ambientLow.rgb, tile.ambientHigh.rgb, n.y * 0.5 + 0.5);
    float3 fall = ambient + tile.keyColor.rgb * saturate(lit * 0.86 + 0.14) + tile.backColor.rgb * saturate(lit2);
    float3 through = tile.keyColor.rgb * saturate(-lit) + tile.backColor.rgb * saturate(-lit2);
    float3 glassy = sqrt(front.rgb * behind) * mix(front.rgb, float3(1), 0.30);
    float3 color = front.rgb * fall + glassy * through * 1.15;

    // Scales are tiny shingles: a wide soft highlight, wider still at grazing angles.
    float ndh = saturate(dot(n, half1));
    float shine = b.body.y * (0.070 * pow(ndh, 12) + 0.12 * pow(ndh, 70));
    float3 gloss = tile.keyColor.rgb * shine * (0.18 + 0.82 * sqrt(front.rgb));
    gloss += tile.ambientHigh.rgb * 0.10 * pow(1 - ndv, 4);

    // Structural colour: dim off its angle, brilliant on it, bluer aslant.
    float sheen = form.z;
    if (sheen > 0.01) {
        float grate = saturate(dot(n, half1));
        float flash = pow(grate, 9);
        float3 hue = mix(front.rgb, front.rgb.brg * float3(0.55, 0.35, 0.95) + front.rgb * 0.35, pow(1 - ndv, 1.7) * 0.62);
        float3 metal = hue * (ambient * 0.75 + tile.keyColor.rgb * (0.16 + 1.35 * flash) + tile.backColor.rgb * 0.25 * pow(1 - ndv, 2));
        metal += tile.keyColor.rgb * hue.b * float3(0.20, 0.62, 0.80) * pow(grate, 40) * 0.42;
        color = mix(color, metal, sheen * (form.w > 0.5 ? 1.0 : 0.0));
        // Clear membranes keep only a thin film's colours.
        float film = 6.2831 * (ndv * 1.6 + slope.x * 4 + in.uv.y * 0.7);
        gloss += (0.5 + 0.5 * cos(film + float3(0, 2.1, 4.2))) * tile.keyColor.rgb * (form.w > 0.5 ? 0.0 : 0.16 * sheen * (0.25 + pow(ndh, 5)));
    }
    float cloth = cover * form.w;
    float4 ink = bfInk(bfEncode(bfShoulder(color + gloss * form.w)), cloth, tile);
    // On a clear membrane the highlight stands alone, without pigment under it.
    ink.rgb += bfEncode(gloss * (1 - form.w)) * cover * (tile.look.x > 0.5 ? 0.0 : 1.0);
    return ink * b.place.w;
}

// MARK: - Glow and shadow

struct BFGlowVertex {
    float4 position [[position]];
    float2 uv;
    float lift;
    int slice [[flat]];
};

/// The same sheets, drawn from the pictures' small copies: a halo of the wing's
/// own light on a dark theme, a shadow on the page on a light one.
vertex BFGlowVertex butterflyGlowVertex(uint id [[vertex_id]], constant BFTile &tile [[buffer(0)]],
                                        constant BFButterfly &b [[buffer(1)]], constant int2 &which [[buffer(2)]]) {
    int wing = which.x;
    bool hind = wing >= 2;
    float side = (wing & 1) == 0 ? -1 : 1;
    float4 rect = b.rects[hind ? 1 : 0];
    float2 uv = bfGridPoint(id) * 1.5 - 0.25, q = rect.xy + uv * rect.zw;
    float3 m = bfWingPoint(q, b.wings[wing], hind, b);
    if (q.x < 0) { m.x += q.x; }
    float3 v = bfToView(m * float3(side, 1, 1), b);
    float3 n = bfToView(float3(0, 0, 1), b);
    BFGlowVertex out;
    out.uv = uv;
    out.slice = (hind ? 2 : 0) + (n.z > 0 ? 0 : 1);
    out.lift = v.z;
    out.position = bfClip(bfToScreen(v, b) + b.shadow.xy, 3, tile);
    out.position.z = 0.9999;
    return out;
}

fragment float4 butterflyGlow(BFGlowVertex in [[stage_in]], constant BFTile &tile [[buffer(0)]], constant BFButterfly &b [[buffer(1)]],
                              texture2d_array<float> pigment [[texture(0)]]) {
    float2 grain = exp2(b.shadow.z) / float2(pigment.get_width(), pigment.get_height()) * 0.5;
    float4 c = 0;
    for (int i = 0; i < 4; i++) {
        c += 0.25 * pigment.sample(bfBlurSampler, in.uv + grain * float2(i & 1 ? 1 : -1, i & 2 ? 1 : -1), in.slice, level(b.shadow.z));
    }
    float a = smoothstep(0.12, 0.85, c.a);
    float shade = a * b.shadow.w * b.place.w;
    if (tile.look.x > 0.5) { return float4(0, 0, 0, shade); }
    // Added to a dark terminal, the shade alone shows nothing; over the flower it darkens.
    return float4(bfEncode(c.rgb / max(c.a, 0.05) * a) * b.halo.x * b.place.w, shade);
}

// MARK: - Body

struct BFBodyIn {
    float4 position [[attribute(0)]]; // w: 0 body, 1 eye
    float4 normal [[attribute(1)]];   // w: distance down the body, 0 head to 1 tail
};

struct BFBodyVertex {
    float4 position [[position]];
    float3 view;
    float3 normal;
    float3 model;
    float eye [[flat]];
    float down;
};

/// Bends the abdomen down behind the wings.
static float3 bfDroop(float3 m, float droop) {
    float d = max(0.0, -0.075 - m.y);
    return float3(m.x, m.y + d * d * droop * droop * 0.9, m.z - d * d * droop * 2.2);
}

vertex BFBodyVertex butterflyBodyVertex(BFBodyIn in [[stage_in]], constant BFTile &tile [[buffer(1)]], constant BFButterfly &b [[buffer(2)]]) {
    BFBodyVertex out;
    out.model = in.position.xyz;
    out.view = bfToView(bfDroop(in.position.xyz, b.body.x), b);
    out.normal = bfToView(in.normal.xyz, b);
    out.eye = in.position.w;
    out.down = in.normal.w;
    out.position = bfClip(bfToScreen(out.view, b), out.view.z, tile);
    return out;
}

fragment float4 butterflyBody(BFBodyVertex in [[stage_in]], constant BFTile &tile [[buffer(0)]], constant BFButterfly &b [[buffer(1)]]) {
    float3 toEye = normalize(float3(-in.view.xy, bfEye - in.view.z)), n = normalize(in.normal);
    float3 half1 = normalize(tile.key.xyz + toEye);
    float ndv = saturate(dot(n, toEye)), lit = dot(n, tile.key.xyz);
    float3 color, gloss;
    float3 ambient = mix(tile.ambientLow.rgb, tile.ambientHigh.rgb, n.y * 0.5 + 0.5);
    if (in.eye > 0.5) {
        color = float3(0.030, 0.022, 0.026) * (ambient + tile.keyColor.rgb);
        gloss = tile.keyColor.rgb * (0.9 * pow(saturate(dot(n, half1)), 70) + 0.10 * pow(1 - ndv, 3));
    } else {
        float around = atan2(in.model.x, in.model.z);
        float nap = bfNoise(float2(around * 9, in.model.y * 90));
        float abdomen = smoothstep(-0.07, -0.10, in.model.y);
        float rings = 0.5 + 0.5 * cos(in.model.y * 6.2831 / 0.040);
        float3 base = mix(b.fur.rgb, b.fur.rgb * mix(0.55, 1.15, rings), abdomen);
        // Pale flanks and bands, by species.
        base = mix(base, b.band.rgb, b.band.w * abdomen * smoothstep(0.35, 0.85, abs(sin(around))) * mix(0.55, 1.0, rings));
        base *= mix(0.72, 1.20, nap);
        color = base * (ambient + tile.keyColor.rgb * saturate(lit * 0.7 + 0.3) + tile.backColor.rgb * saturate(dot(n, tile.back.xyz) * 0.6 + 0.4));
        gloss = (tile.keyColor.rgb * 0.35 + tile.backColor.rgb * 0.8) * (base * 0.8 + 0.03) * pow(1 - ndv, 2.4);
    }
    return bfInk(bfEncode(bfShoulder(color + gloss)), b.place.w, tile);
}

struct BFHair {
    packed_float3 root;
    float length;
    packed_float3 direction;
    float tone;
};

struct BFHairVertex {
    float4 position [[position]];
    float3 color;
    float alpha;
};

vertex BFHairVertex butterflyHairVertex(uint id [[vertex_id]], uint which [[instance_id]], constant BFTile &tile [[buffer(0)]],
                                        constant BFButterfly &b [[buffer(1)]], const device BFHair *hairs [[buffer(2)]]) {
    BFHair hair = hairs[which];
    float3 root = bfDroop(float3(hair.root), b.body.x), along = float3(hair.direction);
    float3 v0 = bfToView(root, b), v1 = bfToView(root + along * hair.length, b);
    float2 p0 = bfToScreen(v0, b), p1 = bfToScreen(v1, b), d = p1 - p0;
    float2 across = float2(-d.y, d.x) / max(length(d), 1e-3);
    float natural = 0.0042 * b.place.z, width = max(natural, 0.55 / tile.look.y);
    float2 p = id == 2 ? p1 : p0 + across * width * (id == 0 ? -1.0 : 1.0);
    float3 n = normalize(bfToView(along, b));
    float lit = saturate(dot(n, tile.key.xyz) * 0.6 + 0.4), rim = saturate(dot(n, tile.back.xyz) * 0.5 + 0.5);
    float3 base = b.fur.rgb * hair.tone;
    BFHairVertex out;
    out.color = base * (tile.ambientHigh.rgb + tile.keyColor.rgb * lit + tile.backColor.rgb * rim * 1.6) * (id == 2 ? 1.5 : 0.8);
    out.alpha = saturate(natural / width) * (id == 2 ? 0.35 : 0.95);
    out.position = bfClip(p, id == 2 ? v1.z : v0.z, tile);
    return out;
}

fragment float4 butterflyHair(BFHairVertex in [[stage_in]], constant BFTile &tile [[buffer(0)]], constant BFButterfly &b [[buffer(1)]]) {
    return bfInk(bfEncode(bfShoulder(in.color)), in.alpha * b.place.w, tile);
}

// MARK: - Antennae, legs, tongue

struct BFStrandVertex {
    float4 position [[position]];
    float across;
    float alpha;
    float3 color;
    float lit;
};

vertex BFStrandVertex butterflyStrandVertex(uint id [[vertex_id]], uint which [[instance_id]], constant BFTile &tile [[buffer(0)]],
                                            constant BFButterfly &b [[buffer(1)]], constant BFStrand *strands [[buffer(2)]]) {
    BFStrand s = strands[which];
    float t = float(id / 2) / 14.0, side = (id & 1) == 0 ? -1 : 1, u = 1 - t;
    float3 p = s.a.xyz * (u * u * u) + s.b.xyz * (3 * u * u * t) + s.c.xyz * (3 * u * t * t) + s.d.xyz * (t * t * t);
    float3 d = 3 * (u * u * (s.b.xyz - s.a.xyz) + 2 * u * t * (s.c.xyz - s.b.xyz) + t * t * (s.d.xyz - s.c.xyz));
    float3 v = bfToView(p, b);
    float2 q = bfToScreen(v, b), q1 = bfToScreen(bfToView(p + normalize(d) * 0.01, b), b) - q;
    float2 across = float2(-q1.y, q1.x) / max(length(q1), 1e-4);
    float radius = mix(s.a.w, s.b.w, t) + s.c.w * smoothstep(0.80, 0.93, t) * smoothstep(1.02, 0.95, t);
    float natural = radius * b.place.z, width = max(natural, 0.62 / tile.look.y);
    BFStrandVertex out;
    out.position = bfClip(q + across * side * width, v.z, tile);
    out.across = side;
    out.alpha = saturate(natural / width);
    out.color = mix(b.limb.rgb, b.band.rgb, s.d.w * smoothstep(0.85, 1.0, t));
    out.lit = across.y * side;
    return out;
}

fragment float4 butterflyStrand(BFStrandVertex in [[stage_in]], constant BFTile &tile [[buffer(0)]], constant BFButterfly &b [[buffer(1)]]) {
    float round = sqrt(saturate(1 - in.across * in.across));
    float up = -in.lit * abs(in.across);
    float3 light = tile.ambientHigh.rgb + tile.keyColor.rgb * saturate(0.35 + 0.4 * round + 0.4 * up) + tile.backColor.rgb * (1 - round) * 1.4;
    return bfInk(bfEncode(bfShoulder(in.color * light)), in.alpha * b.place.w, tile);
}

// MARK: - Motes

struct BFMoteVertex {
    float4 position [[position]];
    float2 at;
    float3 color;
    float strength;
};

/// Wing dust and pollen.
vertex BFMoteVertex butterflyMoteVertex(uint id [[vertex_id]], uint which [[instance_id]], constant BFTile &tile [[buffer(0)]],
                                        constant BFMote *motes [[buffer(1)]]) {
    BFMote m = motes[which];
    float2 c = float2(id & 1 ? 1 : -1, id & 2 ? 1 : -1);
    float radius = max(m.place.z, 1.2 / tile.look.y);
    BFMoteVertex out;
    out.position = bfClip(m.place.xy + c * radius * 2.4, 2.5, tile);
    out.at = c * 2.4;
    out.color = m.color.rgb;
    out.strength = m.place.w * min(1.0, pow(m.place.z / radius, 2));
    return out;
}

fragment float4 butterflyMote(BFMoteVertex in [[stage_in]], constant BFTile &tile [[buffer(0)]]) {
    float d = length(in.at);
    float body = smoothstep(1.0, 0.45, d), halo = exp(-d * d * 1.1) * 0.35 * smoothstep(2.4, 1.6, d);
    if (tile.look.x > 0.5) {
        return float4(bfEncode(in.color), 1) * body * in.strength * 0.8;
    }
    return float4(bfEncode(in.color * (body + halo)) * in.strength, body * in.strength * 0.5);
}
