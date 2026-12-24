//
//  NeonGrid.metal
//  rootshell
//
//  The world behind the Neon Grid keyboard: a banded sun between dark
//  mountains, over a wet floor. It stays quiet at rest; keys light it as they're struck. Positions are in points
//  and light is linear until `neonFinish`. The Swift twin of these structs is
//  NeonGridScene.swift.
//

#include <metal_stdlib>
using namespace metal;

constant bool neonDark [[function_constant(0)]];

struct NeonFrame {
    float2 size;
    float2 sun;
    float sunRadius;
    float top;
    float horizon;
    float scale;
    /// Width of one floor cell at the near edge, and that edge's depth in cells.
    float cell;
    float near;
    float travel;
    float slits;
    /// How hard the keyboard is being typed on, and the surge when light reaches the sun.
    float energy;
    float flare;
    float opacity;
    /// The brightness setting: linear gain on everything the scene emits.
    float gain;
    float4 base;
    float4 floorTint;
    float4 bands[8];
    uint bandCount;
    uint strikeCount;
    uint2 pad;
};

/// One key press: a lit key, a ripple in the floor and light running down its lines.
struct NeonStrike {
    float4 color;
    float4 rect;
    float column;       // which floor line the key stands on, in cells from the middle
    float halfWidth;    // cells either side of it whose lines carry light
    float level;        // the key's own glow
    float ripple;       // radius in points
    float rippleGain;
    float start;        // the key's depth on screen, 0 at the horizon and 1 at the near edge
    float2 heads;       // how far its light has run: away, and toward the viewer
    float2 gains;
    float sweep;        // a rung of light across the whole floor, riding the first head
    float pad;
};

struct NeonKey {
    float4 rect;
    float4 top;
    float4 bottom;
    float4 shape;       // corner radius
};

// MARK: - Shared

static float neonHash(float2 p) {
    float3 q = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float neonNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(neonHash(i), neonHash(i + float2(1, 0)), f.x),
               mix(neonHash(i + float2(0, 1)), neonHash(i + float2(1, 1)), f.x), f.y);
}

/// Repeats every `rows` steps down, so the floor can start its scroll over unseen.
static float neonNoise(float2 p, float rows) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    float2 y = i.y + float2(0, 1);
    y -= rows * floor(y / rows);
    return mix(mix(neonHash(float2(i.x, y.x)), neonHash(float2(i.x + 1, y.x)), f.x),
               mix(neonHash(float2(i.x, y.y)), neonHash(float2(i.x + 1, y.y)), f.x), f.y);
}

/// Signed distance to a rounded rectangle given as (x, y, width, height).
static float neonBox(float2 p, float4 rect, float radius) {
    float2 h = rect.zw * 0.5, q = abs(p - rect.xy - h) - h + radius;
    return length(max(q, 0)) + min(max(q.x, q.y), 0.0) - radius;
}

static float3 neonEncode(float3 c) {
    c = saturate(c);
    return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}

struct NeonVertex {
    float4 position [[position]];
    float2 point;
    uint key [[flat]];
};

static float4 neonClip(float2 point, float2 size) {
    return float4(point.x / size.x * 2 - 1, 1 - point.y / size.y * 2, 0.5, 1);
}

// MARK: - Sun

/// The sun's face, unlit bands and all. `soft` blurs it, for the reflection.
static float4 neonSun(float2 p, constant NeonFrame& f, float soft) {
    float2 q = (p - f.sun) / f.sunRadius;
    float edge = 1.0 / (f.sunRadius * f.scale) + soft;
    float disc = smoothstep(edge, -edge, length(q) - 1);
    float crown = f.sun.y - f.sunRadius;
    float v = saturate((p.y - crown) / max(1.0, f.horizon - crown));
    float3 face;
    if (neonDark) {
        face = mix(float3(2.3, 0.98, 0.075), float3(2.2, 0.27, 0.035), smoothstep(0.0, 0.55, v));
        face = mix(face, float3(1.7, 0.03, 0.40), smoothstep(0.45, 1.0, v));
    } else {
        face = mix(float3(1.0, 0.80, 0.42), float3(1.0, 0.50, 0.34), smoothstep(0.0, 0.55, v));
        face = mix(face, float3(0.98, 0.30, 0.48), smoothstep(0.45, 1.0, v));
    }
    // Bands open under the crown and widen as they sink into the haze.
    float count = 5, u = (v - 0.36) / 0.64 * count - f.slits;
    float width = saturate((v - 0.36) / 0.64) * 0.62;
    float blur = max(soft * 5, count / (0.64 * max(1.0, (f.horizon - crown) * f.scale)));
    float band = smoothstep(width + blur, width - blur, abs(fract(u) - 0.5) * 2) * step(0.36, v);
    return float4(face, disc * (1 - band * (1 - 0.6 * saturate(soft * 4))));
}

/// Light the sun leaks into the air around it.
static float3 neonBloom(float2 p, constant NeonFrame& f) {
    float2 q = (p - float2(f.sun.x, min(f.sun.y, f.horizon))) / f.sunRadius;
    float r = max(0.0, length(q * float2(0.72, 1)) - 0.72);
    float surge = 1 + 0.45 * f.energy + 1.8 * f.flare;
    return (float3(1.0, 0.10, 0.09) * exp(-r * 5.0) * 0.30 + float3(0.30, 0.012, 0.34) * exp(-r * 2.3) * 0.13) * surge;
}

// MARK: - Sky

constexpr sampler neonLinear(filter::linear, mip_filter::linear, address::clamp_to_edge);

/// `sky` holds everything that never moves: rgb is light, a is mountain.
static float3 neonAbove(float2 p, constant NeonFrame& f, texture2d<float> sky, float soft) {
    float span = max(1.0, f.horizon - f.top);
    float4 still = sky.sample(neonLinear, float2(p.x / f.size.x, (p.y - f.top) / span), level(soft > 0 ? 1.8 + soft * 14 : 0));
    float4 sun = neonSun(p, f, soft);
    float gain = 1 + 0.12 * f.energy + 0.5 * f.flare;
    if (!neonDark) {
        float3 c = still.rgb + float3(0.30, 0.14, 0.04) * exp(-length((p - f.sun) / f.sunRadius * float2(0.8, 1)) * 1.4);
        return mix(mix(c, sun.rgb, sun.a), still.rgb, still.a);
    }
    float3 bloom = neonBloom(p, f);
    float3 c = mix(still.rgb + bloom, sun.rgb * gain, sun.a);
    // Haze hangs in front of the mountains too.
    return mix(c, still.rgb + bloom * 0.22, still.a);
}

// MARK: - Floor

/// Distance-true line: a bright core that holds its light when it gets thinner than a pixel, in a soft halo.
static float neonLine(float d, float width, float pixel, float halo) {
    float w = max(width, pixel);
    return smoothstep(w * 0.5 + pixel * 0.5, w * 0.5 - pixel * 0.5, d) * (width / w) + halo * exp(-d * 0.42) ;
}

/// Light thrown by keys that are down or fading, on top of the baked resting glow.
static float3 neonStruck(float2 p, constant NeonFrame& f, constant NeonStrike* strikes) {
    float3 light = 0;
    for (uint i = 0; i < f.strikeCount; i++) {
        constant NeonStrike& s = strikes[i];
        if (s.level < 0.004) continue;
        float d = max(0.0, neonBox(p - float2(0, 3), s.rect, 9));
        light += s.color.rgb * s.level * (2.4 * exp(-d * 0.15) + 0.85 * exp(-d * 0.035));
    }
    return light;
}

/// `frost` is how much the glass in front blurs away: resting lines sink into it, struck ones still show.
static float3 neonBelow(float2 p, float frost, constant NeonFrame& f, constant NeonStrike* strikes, texture2d<float> sky, texture2d<float> glow) {
    float depth = max(1.0, f.size.y - f.horizon);
    float t = max((p.y - f.horizon) / depth, 0.0008);

    // A press dents the floor, and the dent runs outward lighting the lines it crosses.
    float lift = 0, slope = 0;
    float3 wash = 0;
    for (uint i = 0; i < f.strikeCount; i++) {
        constant NeonStrike& s = strikes[i];
        if (s.rippleGain < 0.004) continue;
        float2 middle = s.rect.xy + s.rect.zw * 0.5;
        middle.y = max(middle.y, f.horizon + 6);
        // Rounder underfoot, flatter toward the horizon.
        float r = length((p - middle) * float2(1, mix(2.6, 1.5, saturate(t))));
        float x = (r - s.ripple) / (7 + s.ripple * 0.13);
        float wave = exp(-x * x) * s.rippleGain;
        lift += wave * cos(x * 1.6);
        slope += wave;
        wash += s.color.rgb * wave;
    }
    // Lines rise with the floor they are drawn on.
    t = max(t + lift * 0.055 * t * smoothstep(0.02, 0.25, t), 0.0008);
    float cells = f.near / t;
    float2 at = float2((p.x - f.sun.x) / (f.cell * t), cells + f.travel);
    float pixel = 1 / f.scale;

    // Spokes run to the sun; rungs cross them.
    float lean = (p.x - f.sun.x) / (t * depth);
    float across = abs(fract(at.x + 0.5) - 0.5) * f.cell * t / sqrt(1 + lean * lean);
    float down = abs(fract(at.y + 0.5) - 0.5) * depth * f.near / (cells * cells);
    float near = smoothstep(0.03, 0.20, t);
    float fade = exp(-max(0.0, cells - f.near) * 0.34) * near;
    // Lines closer together than this read as noise, so they go.
    float crowd = smoothstep(8.0, 30.0, f.cell * t / sqrt(1 + lean * lean));
    float rungCrowd = smoothstep(7.0, 24.0, depth * f.near / (cells * cells));
    float spokes = neonLine(across, 0.35 + 1.0 * t, pixel, 0.20) * crowd;
    float rungs = neonLine(down, 0.35 + 1.0 * t, pixel, 0.20) * rungCrowd;
    float lines = max(spokes, rungs) + 0.35 * min(spokes, rungs);

    float3 struck = neonStruck(p, f, strikes);
    float3 keys = glow.sample(neonLinear, p / f.size).rgb + struck;

    // Light runs both ways along the lines a key stands on.
    float3 running = 0;
    float column = round(at.x);
    // Bundled far lines carry less each, or a wide keyboard shows a sheaf of them.
    float open = smoothstep(2.0, 14.0, f.cell * t / sqrt(1 + lean * lean));
    float beam = open * exp(-across * across / (0.30 + 2.4 * t * t)) * 3.4 + open * exp(-across * (0.16 + 0.12 / max(t, 0.15))) * 0.40;
    for (uint i = 0; i < f.strikeCount; i++) {
        constant NeonStrike& s = strikes[i];
        float2 gains = s.gains * step(abs(column - s.column), s.halfWidth);
        if (max(gains.x, gains.y) > 0.004) {
            float2 behind = float2(t - s.heads.x, s.heads.y - t);
            float2 trail = exp(-max(behind, 0.0) / (0.035 + 0.42 * s.heads)) * smoothstep(-0.012 - 0.03 * t, 0.0, behind);
            float2 spark = exp(-abs(behind) * depth * 0.22 / (0.4 + t));
            // Neither runs back through the key it left.
            trail *= float2(smoothstep(s.start + 0.05, s.start - 0.02, t), smoothstep(s.start - 0.05, s.start + 0.02, t));
            running += s.color.rgb * beam * dot(gains, trail * 1.3 + spark * 1.8) * smoothstep(0.0, 0.08, t);
        }
        if (s.sweep > 0.004) {
            float2 d = abs(t - s.heads) * depth;
            running += s.color.rgb * s.sweep * dot(s.gains, exp(-d * d / (0.5 + 6 * t)) * 3.4 + exp(-d * 0.13) * 0.5);
        }
    }

    // The floor is wet: the sky stands in it upside down, breaking up toward the viewer.
    // The texture averages out where it's finer than a pixel, and repeats every ten cells, as `travel` does.
    float streak = (neonNoise(float2(at.x * 5, at.y * 1.6), 16) - 0.5) * smoothstep(0.05, 0.22, t);
    float fine = (neonNoise(float2(at.x * 19, at.y * 5), 50) - 0.5) * smoothstep(0.14, 0.45, t);
    float2 mirror = float2(p.x + (streak * 7 + fine * 1.5) * t * (1 + slope * 4), 2 * f.horizon - p.y + (streak * 10 - lift * 14) * t);
    float soft = 0.04 + 0.34 * t + 0.10 * frost;
    float3 above = neonAbove(float2(mirror.x, max(mirror.y, f.top)), f, sky, soft);
    float overhead = smoothstep(f.top - 6, f.top + 26, mirror.y);
    float shine = mix(0.40, 0.012, saturate(pow(t, 0.5))) * (0.75 + 0.5 * saturate(0.5 + streak * 1.4));

    if (!neonDark) {
        float3 c = mix(f.floorTint.rgb, above, shine * overhead * 0.9);
        c *= 1 - 0.05 * (streak + fine) * t;
        float3 ink = float3(0.34, 0.90, 0.28);
        c *= exp(-ink * lines * fade * (1 - 0.85 * frost) * 0.6);
        // Colored light on a pale floor takes away what it isn't.
        float3 cast = keys - struck * 0.6;
        c *= exp(-(max(cast.r, max(cast.g, cast.b)) - cast) * 0.62);
        float run = max(running.r, max(running.g, running.b));
        c *= exp(-(run - running) * 0.34);
        float swell = max(wash.r, max(wash.g, wash.b));
        c *= exp(-(swell - wash) * (0.35 + 0.9 * lines));
        float haze = exp(-t * 11);
        return mix(c, float3(1.0, 0.80, 0.80), haze * 0.6);
    }

    float3 c = f.floorTint.rgb;
    c += above * shine * overhead;
    c += keys * (0.03 + 0.08 * saturate(0.5 + streak + fine * 0.6));
    float3 violet = float3(0.20, 0.035, 0.92);
    float3 hot = float3(1.0, 0.09, 0.42);
    float toward = exp(-abs(p.x - f.sun.x) / (f.sunRadius * 1.5)) * exp(-t * 2.2);
    float3 line = mix(violet, hot, saturate(toward * 1.1)) * (0.46 + 0.60 * f.energy);
    c += struck * 0.10;
    c += lines * fade * (1 - 0.85 * frost) * (line + keys * 0.40) + lines * wash * near * (1 - 0.6 * frost) * 2.2;
    c += running;
    // Crests catch the sun.
    c += wash * 0.10 + slope * toward * float3(0.30, 0.05, 0.08);
    // Air thickens toward the horizon and glows with it.
    float haze = exp(-t * 13);
    float reach = exp(-abs(p.x - f.sun.x) / (f.size.x * 0.34));
    float surge = 1 + 0.6 * f.energy + 2.2 * f.flare;
    c += (float3(0.60, 0.030, 0.26) * reach + float3(0.030, 0.005, 0.12)) * haze * 0.26 * surge;
    return c;
}

/// The seam of light where floor meets sky.
static float3 neonSeam(float2 p, constant NeonFrame& f) {
    float d = abs(p.y - f.horizon), x = abs(p.x - f.sun.x);
    float reach = exp(-x / (f.sunRadius * 1.15)), far = exp(-x / (f.size.x * 0.5));
    float surge = 1 + 0.4 * f.energy + 2.4 * f.flare;
    if (!neonDark) return float3(0.5, 0.42, 0.40) * (exp(-d * 1.3) * reach + exp(-d * 2.4) * far * 0.4) * surge;
    float3 hot = float3(1.6, 0.62, 0.42), pink = float3(1.15, 0.06, 0.50);
    return (hot * exp(-d * d * 1.8) * (reach * 1.7 + 0.08) + pink * exp(-d * 0.5) * (reach * 0.34 + far * 0.08)
            + pink * exp(-d * d * 1.8) * far * 0.6) * surge;
}

static float3 neonWorld(float2 p, float frost, constant NeonFrame& f, constant NeonStrike* strikes, texture2d<float> sky, texture2d<float> glow) {
    if (p.y < f.horizon) {
        float3 c = neonAbove(p, f, sky, frost * 0.10);
        float3 struck = neonStruck(p, f, strikes), keys = glow.sample(neonLinear, p / f.size).rgb + struck;
        if (!neonDark) {
            float3 cast = keys - struck * 0.6;
            c *= exp(-(max(cast.r, max(cast.g, cast.b)) - cast) * 0.42);
            return c + neonSeam(p, f);
        }
        return c + keys * 0.07 + struck * 0.12 + neonSeam(p, f);
    }
    return neonBelow(p, frost, f, strikes, sky, glow) + neonSeam(p, f);
}

static float4 neonFinish(float3 c, float2 p, float2 pixel, constant NeonFrame& f) {
    float covered = 0;
    for (uint i = 0; i < f.bandCount; i++) covered = max(covered, step(f.bands[i].x, p.y) * step(p.y, f.bands[i].y));
    if (neonDark) {
        // Film falls off at the edges and burns to white where it's hottest.
        float2 v = (p / f.size - 0.5) * float2(1.15, 0.9);
        c *= f.gain;
        c *= 1 - smoothstep(0.32, 0.85, length(v)) * 0.45;
        float peak = max(c.r, max(c.g, c.b));
        c += max(0.0, peak - 1.1) * float3(0.14, 0.12, 0.13);
        c = 1 - exp(-c * 1.25);
        // The sky rises out of the terminal's own color.
        c = mix(f.base.rgb, c, smoothstep(f.top, f.top + 16, p.y));
    } else {
        c = mix(f.base.rgb, min(c, 1.0) * f.gain, smoothstep(f.top, f.top + 14, p.y));
    }
    float3 encoded = neonEncode(c) + (neonHash(pixel) + neonHash(pixel + 71.7) - 1) * (neonDark ? 1.6 : 1.0) / 255;
    float alpha = f.opacity * covered;
    return float4(saturate(encoded) * alpha, alpha);
}

vertex NeonVertex neonFrameVertex(uint id [[vertex_id]], constant NeonFrame& f [[buffer(0)]]) {
    float2 corner = float2(id == 1 ? 2 : 0, id == 2 ? 2 : 0);
    return { neonClip(corner * f.size, f.size), corner * f.size, 0 };
}

fragment float4 neonFrameFragment(NeonVertex in [[stage_in]], constant NeonFrame& f [[buffer(0)]],
                                  constant NeonStrike* strikes [[buffer(1)]],
                                  texture2d<float> sky [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
    return neonFinish(neonWorld(in.point, 0, f, strikes, sky, glow), in.point, in.position.xy, f);
}

// MARK: - Glass

/// Each key is a slab of glass: the world behind it bends at the bevel and sits slightly nearer.
vertex NeonVertex neonGlassVertex(uint id [[vertex_id]], uint key [[instance_id]], constant NeonFrame& f [[buffer(0)]],
                                  constant NeonKey* keys [[buffer(2)]]) {
    float2 corner = float2(id & 1, id >> 1);
    float2 p = keys[key].rect.xy + corner * keys[key].rect.zw;
    return { neonClip(p, f.size), p, key };
}

/// The part of a key that hides everything behind it: the square that fits inside its rounded corners.
vertex float4 neonCoverVertex(uint id [[vertex_id]], uint key [[instance_id]], constant NeonFrame& f [[buffer(0)]],
                              constant NeonKey* keys [[buffer(2)]]) {
    float2 corner = float2(id & 1, id >> 1);
    float inset = keys[key].shape.x * 0.3 + 1;
    float2 p = keys[key].rect.xy + inset + corner * max(keys[key].rect.zw - inset * 2, 0);
    float4 at = neonClip(p, f.size);
    return float4(at.xy, 0.25, 1);
}

fragment float4 neonGlassFragment(NeonVertex in [[stage_in]], constant NeonFrame& f [[buffer(0)]],
                                  constant NeonStrike* strikes [[buffer(1)]], constant NeonKey* keys [[buffer(2)]],
                                  texture2d<float> sky [[texture(0)]], texture2d<float> glow [[texture(1)]]) {
    constant NeonKey& key = keys[in.key];
    float2 p = in.point, middle = key.rect.xy + key.rect.zw * 0.5;
    float d = neonBox(p, key.rect, key.shape.x);
    float cover = saturate(0.5 - d * f.scale);
    if (cover <= 0) discard_fragment();
    float2 e = float2(0.75, 0);
    float2 normal = float2(neonBox(p + e.xy, key.rect, key.shape.x) - neonBox(p - e.xy, key.rect, key.shape.x),
                           neonBox(p + e.yx, key.rect, key.shape.x) - neonBox(p - e.yx, key.rect, key.shape.x));
    normal /= max(length(normal), 1e-3);
    float bevel = saturate(1 + d / 6);
    // Gentle enough that the view never folds back on itself and doubles a line.
    float2 bent = middle + (p - middle) * float2(0.97, 0.96) - normal * bevel * bevel * 2.4;
    float3 c = neonWorld(bent, smoothstep(0.5, -4.0, d), f, strikes, sky, glow);
    float4 out = neonFinish(c, p, in.position.xy, f);
    return out * cover;
}

// MARK: - Baked once per layout

/// What each key throws on the floor at rest, summed at low resolution.
vertex NeonVertex neonGlowVertex(uint id [[vertex_id]], uint key [[instance_id]], constant NeonFrame& f [[buffer(0)]],
                                 constant NeonKey* keys [[buffer(2)]]) {
    float2 corner = float2(id & 1, id >> 1);
    float2 p = keys[key].rect.xy - 70 + corner * (keys[key].rect.zw + 140);
    return { neonClip(p, f.size), p, key };
}

fragment float4 neonGlowFragment(NeonVertex in [[stage_in]], constant NeonKey* keys [[buffer(2)]]) {
    constant NeonKey& key = keys[in.key];
    // The tube runs around the rim, so the floor under the middle is darker than under the edge.
    float d = neonBox(in.point - float2(0, 3), key.rect, key.shape.x);
    float v = saturate((in.point.y - key.rect.y) / key.rect.w);
    float reach = d > 0 ? 0.75 * exp(-d * 0.22) + 0.10 * exp(-d * 0.06) : 0.75 * exp(d * 0.16) + 0.10;
    float3 c = mix(key.top.rgb, key.bottom.rgb, v) * reach * smoothstep(70, 45, d);
    return float4(c, 1);
}

/// Sky gradient, dust and stars.
fragment float4 neonSkyFragment(NeonVertex in [[stage_in]], constant NeonFrame& f [[buffer(0)]]) {
    float span = max(1.0, f.horizon - f.top);
    float2 p = float2(in.point.x, f.top + in.point.y / f.size.y * span);
    float v = saturate((p.y - f.top) / span);
    float side = (p.x - f.sun.x) / f.size.x;
    if (!neonDark) {
        float3 c = mix(float3(0.52, 0.66, 0.98), float3(0.80, 0.66, 0.96), smoothstep(0.0, 0.55, v));
        c = mix(c, float3(1.0, 0.62, 0.66), smoothstep(0.45, 1.0, v));
        float veil = neonNoise(float2(p.x * 0.012 + 4, p.y * 0.10)) * 0.6 + neonNoise(float2(p.x * 0.03, p.y * 0.24)) * 0.4;
        c = mix(c, float3(1.0, 0.95, 0.96), smoothstep(0.45, 0.85, veil) * 0.55);
        return float4(c, 0);
    }
    float3 c = mix(float3(0.003, 0.003, 0.018), float3(0.009, 0.006, 0.075), smoothstep(0.0, 0.5, v));
    c = mix(c, float3(0.032, 0.006, 0.125), smoothstep(0.35, 1.0, v));
    // A band of dust climbs away from the sun.
    float2 q = float2(p.x * 0.018, p.y * 0.030);
    float dust = neonNoise(q * 1.7 + 3) * 0.55 + neonNoise(q * 4.1) * 0.3 + neonNoise(q * 9.3) * 0.15;
    float band = exp(-pow((v - 0.55 + abs(side) * 0.9) * 2.6, 2.0));
    c += float3(0.09, 0.014, 0.22) * smoothstep(0.42, 0.85, dust) * band * 0.20;
    c += float3(0.012, 0.05, 0.12) * smoothstep(0.5, 0.9, neonNoise(q * 2.3 + 19)) * (1 - v) * 0.25;
    for (int layer = 0; layer < 2; layer++) {
        float pitch = layer == 0 ? 7.0 : 17.0;
        float2 cell = floor(p / pitch), seat = float2(neonHash(cell + 11.3 * (layer + 1)), neonHash(cell + 47.1 * (layer + 1)));
        float2 at = (cell + 0.2 + 0.6 * seat) * pitch;
        float bright = neonHash(cell + 91.7), kind = neonHash(cell + 5.9);
        float r = length(p - at), size = layer == 0 ? 0.30 : 0.42;
        float3 tint = kind < 0.3 ? float3(0.55, 0.85, 1.0) : (kind > 0.8 ? float3(1.0, 0.62, 0.82) : float3(1.0));
        float power = bright > (layer == 0 ? 0.86 : 0.66) ? pow(bright, 5.0) * (layer == 0 ? 0.45 : 1.8) : 0;
        float glint = layer == 1 && bright > 0.86 ? exp(-abs(p.x - at.x) * 1.1) * exp(-abs(p.y - at.y) * 7) + exp(-abs(p.y - at.y) * 1.1) * exp(-abs(p.x - at.x) * 7) : 0;
        c += tint * power * (exp(-r * r / (size * size)) + glint * 0.35 + exp(-r * 1.4) * 0.05) * (1 - smoothstep(0.35, 0.95, v));
    }
    return float4(c, 0);
}

struct NeonPeak {
    float2 position;    // points
    float crest;        // points below the ridge
    float range;        // 0 for the far range, 1 for the near one
};

struct NeonPeakVertex {
    float4 position [[position]];
    float2 point;
    float crest;
    float range [[flat]];
};

vertex NeonPeakVertex neonPeakVertex(uint id [[vertex_id]], constant NeonFrame& f [[buffer(0)]], constant NeonPeak* peaks [[buffer(2)]]) {
    constant NeonPeak& v = peaks[id];
    float span = max(1.0, f.horizon - f.top);
    return { float4(v.position.x / f.size.x * 2 - 1, 1 - (v.position.y - f.top) / span * 2, 0, 1), v.position, v.crest, v.range };
}

/// Silhouettes against the afterglow, with the last light along the ridge.
fragment float4 neonPeakFragment(NeonPeakVertex in [[stage_in]], constant NeonFrame& f [[buffer(0)]]) {
    float toSun = exp(-abs(in.point.x - f.sun.x) / (f.size.x * 0.24));
    float foot = saturate((in.point.y - f.top) / max(1.0, f.horizon - f.top));
    float haze = foot * foot * mix(0.75, 0.40, in.range);
    if (!neonDark) {
        float3 c = mix(float3(0.62, 0.50, 0.90), float3(0.42, 0.32, 0.78), in.range);
        c = mix(c, float3(1.0, 0.86, 0.90), exp(-in.crest * 0.9) * 0.6);
        return float4(mix(c, float3(1.0, 0.70, 0.76), haze), 1);
    }
    float3 c = mix(float3(0.013, 0.004, 0.050), float3(0.0030, 0.0015, 0.014), in.range);
    c += float3(0.95, 0.07, 0.42) * exp(-in.crest * 1.1) * (0.05 + 0.75 * toSun) * mix(0.5, 1.0, in.range);
    return float4(mix(c, float3(0.050, 0.006, 0.105), haze), 1);
}
