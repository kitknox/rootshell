//
//  AppearanceLandscape.metal
//  rootshell
//
//  The sky, water, and light of the Appearance picker's landscape. `night`
//  turns one wheel that carries the sun and moon, and everything else follows
//  from where they are: the sky's color, the light on the land, the glitter on
//  the lake. The land itself comes painted, by day and by night, from
//  AppearanceLandscapeArt. A card is 100 units tall, with y up and x measured
//  from its middle.
//

#include <metal_stdlib>
using namespace metal;

namespace lake {

struct Scene {
    float night, time, still, follow;   // follow shows the wheel's track
    float2 sun, moon;
    float altitude;                     // the sun's, -1 to 1
    float dusk, dark;                   // how much of a sunset, how much of a night
};

/// Width of a layer in units, and each one's height and first row: day, then night.
constant float across = 400.0;
constant float rows = 288.0;
constant float heights[3] = { 40.0, 26.0, 78.0 };
constant float starts[3] = { 0.0, 40.0, 66.0 };

constant float shore = 45.0;            // the far side of the lake
constant float2 hub = float2(24.0, 38.0);
constant float spoke = 46.0;

static float square(float x) { return x * x; }
static float hash(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}
static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}
static float smin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}
static float box(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

static float4 layer(texture2d<half> art, int index, float2 p, float base, thread const Scene &s) {
    float up = p.y - base;
    if (up < 0.0 || up > heights[index] - 0.3) return float4(0);
    constexpr sampler smooth_(address::repeat, filter::linear);
    float2 at = float2((p.x + 0.5 * across) / across, (starts[index] + heights[index] - up) / rows);
    float4 day = s.dark < 1.0 ? float4(art.sample(smooth_, at)) : float4(0);
    float4 dim = s.dark > 0.0 ? float4(art.sample(smooth_, at + float2(0.0, 0.5))) : float4(0);
    // Low sun: warm on whatever faces it, violet in the shade.
    float toward = smoothstep(-90.0, 70.0, p.x);
    float3 light = mix(float3(1.0), mix(float3(0.62, 0.46, 0.66), float3(1.10, 0.66, 0.42), toward), s.dusk * 0.9);
    day.rgb *= light;
    return mix(day, dim, s.dark);
}

static float cloud(float2 p) {
    float d = box(p + float2(0.0, 0.28), float2(1.75, 0.30), 0.30);
    d = smin(d, length(p - float2(-0.62, 0.02)) - 0.55, 0.10);
    d = smin(d, length(p - float2(0.28, 0.26)) - 0.72, 0.10);
    return smin(d, length(p - float2(1.08, -0.06)) - 0.42, 0.10);
}

static float3 sky(float2 p, bool mirrored, thread const Scene &s) {
    float h = clamp((p.y - 40.0) / 60.0, 0.0, 1.0);
    float3 day = mix(float3(0.80, 0.92, 1.00), float3(0.27, 0.58, 0.94), pow(h, 0.85));
    float3 dim = mix(float3(0.20, 0.26, 0.52), float3(0.035, 0.055, 0.18), pow(h, 0.8));
    float3 low = mix(float3(1.00, 0.66, 0.36), float3(0.95, 0.45, 0.44), smoothstep(0.0, 0.35, h));
    float3 set = mix(low, float3(0.32, 0.27, 0.58), smoothstep(0.18, 0.95, h));
    float3 color = mix(day, dim, s.dark);
    float side = exp(-square((p.x - s.sun.x) / 95.0));
    color = mix(color, set, s.dusk * mix(0.45, 1.0, side) * mix(1.0, 0.8, h));

    // Stars, sharpest overhead.
    float stars = smoothstep(0.45, 1.0, s.dark);
    if (stars > 0.0) {
        float2 g = p * 0.30, cell = floor(g), f = fract(g) - 0.5;
        float seed = hash(cell);
        float2 jitter = (float2(hash(cell + 3.1), hash(cell + 7.7)) - 0.5) * 0.7;
        float size = mix(0.035, 0.10, square(square(hash(cell + 1.3))));
        float twinkle = s.still > 0.5 ? 0.9 : 0.62 + 0.38 * sin(s.time * (0.9 + 2.0 * seed) + seed * 40.0);
        float r = length(f - jitter);
        float bright = step(0.60, seed) * smoothstep(size, size * 0.3, r) * twinkle;
        if (seed > 0.95) {
            float2 d = abs(f - jitter);
            bright += twinkle * 0.7 * max(smoothstep(0.022, 0.0, d.x) * smoothstep(0.34, 0.0, d.y), smoothstep(0.022, 0.0, d.y) * smoothstep(0.34, 0.0, d.x));
        }
        color += float3(0.90, 0.94, 1.0) * bright * stars * smoothstep(0.02, 0.35, h);
        // The faint river of the galaxy.
        float2 q = float2(p.x * 0.8 + p.y * 0.6, p.y * 0.8 - p.x * 0.6);
        color += float3(0.16, 0.17, 0.30) * stars * exp(-square((q.y - 62.0) / 13.0)) * (0.35 + 0.8 * noise(q * float2(0.06, 0.12))) * 0.45;
        if (s.still < 0.5 && !mirrored) {
            float cycle = floor(s.time / 7.0), t = fract(s.time / 7.0) * 7.0 / 0.9;
            if (t < 1.0) {
                float2 from = float2(-75.0 + 75.0 * hash(float2(cycle, 2.0)), 82.0 + 14.0 * hash(float2(cycle, 5.0))), dir = normalize(float2(0.93, -0.36));
                float2 d = p - from - dir * 42.0 * t;
                float back = -dot(d, dir), off = abs(d.x * dir.y - d.y * dir.x);
                color += stars * sin(t * M_PI_F) * smoothstep(0.42, 0.0, off) * smoothstep(15.0, 0.0, back) * step(0.0, back);
            }
        }
    }

    if (s.follow > 0.0 && !mirrored) {
        // The track the sun and moon keep to when the system is in charge.
        float2 d = p - hub;
        float ring = abs(length(d) - spoke), a = atan2(d.y, d.x) * spoke;
        float dash = smoothstep(0.9, 0.6, abs(fract(a / 4.4 + 0.5) - 0.5) * 4.4);
        float clear = smoothstep(9.0, 13.0, min(length(p - s.sun), length(p - s.moon)));
        color = mix(color, float3(1.0), 0.42 * s.follow * dash * clear * smoothstep(0.55, 0.20, ring));
    }

    // Sun, moon.
    float3 warm = mix(float3(1.0, 0.95, 0.76), float3(1.0, 0.60, 0.26), s.dusk);
    float r = length(p - s.sun);
    color += warm * (0.34 * exp(-r * 0.058) + 0.30 * exp(-r * 0.19)) * (1.0 - s.dark) * mix(1.0, 1.35, s.dusk);
    float3 disc = mix(mix(float3(1.0, 0.84, 0.30), float3(1.0, 0.95, 0.66), smoothstep(8.0, 0.0, length(p - s.sun - float2(-2.2, 2.4)))), float3(1.0, 0.50, 0.20), s.dusk * 0.75);
    // The water shows their light, not their shape.
    if (!mirrored) color = mix(color, disc, 1.0 - smoothstep(7.3, 7.6, r));
    float m = length(p - s.moon);
    float risen = smoothstep(0.15, 0.6, s.night);
    color += float3(0.62, 0.70, 0.95) * (0.20 * exp(-m * 0.07) + 0.26 * exp(-m * 0.24)) * risen;
    if (m < 8.0 && !mirrored) {
        float2 q = (p - s.moon) / 7.4;
        float sea = 0.0;
        sea = max(sea, 1.0 - smoothstep(0.18, 0.26, length(q - float2(-0.30, 0.24))));
        sea = max(sea, 1.0 - smoothstep(0.13, 0.20, length(q - float2(0.30, -0.16))));
        sea = max(sea, 1.0 - smoothstep(0.09, 0.15, length(q - float2(-0.10, -0.46))));
        sea = max(sea, 1.0 - smoothstep(0.07, 0.12, length(q - float2(0.42, 0.40))));
        // Lit from one side; the rest is only earthshine.
        float phase = smoothstep(0.80, 0.90, length(q - float2(0.52, 0.30)));
        float3 face = float3(0.99, 0.97, 0.88) * (1.0 - 0.13 * sea);
        float3 shade = mix(color, float3(0.20, 0.24, 0.42), 0.55);
        color = mix(color, mix(shade, face, phase), (1.0 - smoothstep(7.2, 7.5, m)) * risen);
    }

    for (int i = 0; i < 5; i++) {
        float size = float4(5.2, 7.0, 3.9, 5.8)[i & 3] * (i == 4 ? 0.8 : 1.0);
        float x = fract(float(i) * 0.231 + 0.10 + s.time * (0.0016 + 0.0004 * float(i & 1))) * 260.0 - 130.0;
        float2 q = (p - float2(x, 66.0 + float4(20.0, 9.0, 27.0, 4.0)[i & 3])) / size;
        if (abs(q.x) > 2.2 || abs(q.y) > 1.4) continue;
        float d = cloud(q);
        float up = smoothstep(-0.55, 0.45, q.y - 0.22 * q.x);
        float3 white = mix(float3(0.76, 0.87, 0.97), float3(1.0), up);
        // At sunset they're lit from beneath.
        white = mix(white, mix(float3(1.0, 0.62, 0.40), float3(0.80, 0.48, 0.60), up), s.dusk);
        white = mix(white, float3(0.15, 0.19, 0.36) * mix(0.8, 1.3, up), s.dark);
        color = mix(color, white, (1.0 - smoothstep(-0.02, 0.05, d)) * mix(0.95, 0.5, s.dark));
    }

    if (!mirrored && s.dark < 0.6) {
        // Three birds riding the air above the lake.
        for (int i = 0; i < 3; i++) {
            float t = s.still > 0.5 ? 9.0 : s.time;
            float2 at = float2(fract(t * 0.011 + 0.52 + 0.035 * float(i)) * 240.0 - 120.0, 78.0 + 3.6 * float(i) + 1.6 * sin(t * 0.7 + float(i)));
            float2 d = p - at;
            float wing = abs(d.x), beat = 0.9 + 0.7 * sin(t * 5.2 + 1.9 * float(i));
            float curve = beat * (wing * 0.62 - wing * wing * 0.13);
            color = mix(color, float3(0.18, 0.22, 0.32), 0.75 * smoothstep(0.42, 0.12, abs(d.y - curve)) * smoothstep(3.3, 2.7, wing) * (1.0 - s.dark / 0.6));
        }
    }
    return color;
}

/// Everything beyond the near bank, above the waterline.
static float3 beyond(texture2d<half> art, float2 p, bool mirrored, thread const Scene &s) {
    float3 color = sky(p, mirrored, s);
    for (int i = 0; i < 2; i++) {
        float4 land = layer(art, i, p, shore - 0.5, s);
        color = color * (1.0 - land.a) + land.rgb;
    }
    // The sun's glare spills over the ridges as it goes down.
    color += float3(1.0, 0.52, 0.22) * s.dusk * 0.34 * exp(-length((p - s.sun) * float2(0.8, 1.2)) * 0.062);
    return color;
}

static float3 water(texture2d<half> art, float2 p, thread const Scene &s) {
    float depth = shore - p.y;                  // toward the viewer
    float t = s.still > 0.5 ? 2.0 : s.time;
    float scale = 1.0 / (1.6 + depth * 0.30);
    float wave = noise(float2(p.x * 0.22 * scale * 3.0 + t * 0.20, depth * 2.6 * scale * 1.7 - t * 0.55)) - 0.5;
    float chop = noise(float2(p.x * 0.9 * scale * 3.0 - t * 0.35, depth * 7.0 * scale * 1.7 + t * 0.8)) - 0.5;
    float2 seen = float2(p.x + (wave * 2.4 + chop) * (0.4 + depth * 0.10), shore + depth * 1.55 + (wave * 3.0 + chop * 1.4) * (0.35 + depth * 0.12));
    float3 color = beyond(art, seen, true, s);
    float3 body = mix(mix(float3(0.13, 0.45, 0.62), float3(0.40, 0.25, 0.42), s.dusk), float3(0.035, 0.07, 0.19), s.dark);
    color = mix(color, body, mix(0.18, 0.46, smoothstep(0.0, 32.0, depth)));
    // A road of light beneath whichever is up.
    float day = 1.0 - s.dark;
    for (int i = 0; i < 2; i++) {
        float x = i == 0 ? s.sun.x : s.moon.x, on = i == 0 ? day * mix(0.55, 1.4, s.dusk) : smoothstep(0.5, 1.0, s.night) * 0.9;
        float wide = 3.0 + depth * 0.42;
        float road = exp(-square((p.x - x) / wide));
        float near_ = 3.0 / (1.6 + depth * 0.13);
        float spark = smoothstep(0.60, 0.86, noise(float2(p.x * near_ + t * 0.5, depth * 5.6 * near_ + t * 1.7)));
        color += (i == 0 ? mix(float3(1.0, 0.98, 0.86), float3(1.0, 0.58, 0.26), s.dusk) : float3(0.86, 0.91, 1.0)) * road * (0.12 + 0.85 * spark) * on;
    }
    // Light catching the ripples everywhere else.
    color += mix(float3(0.9, 0.97, 1.0), float3(0.35, 0.42, 0.7), s.dark) * 0.20 * smoothstep(0.80, 0.95, noise(float2(p.x * 0.4 * scale * 3.0 - t * 0.2, depth * 8.0 * scale * 1.7 + t * 0.7)));
    return color * mix(0.90, 1.0, smoothstep(0.0, 1.6, depth));
}

} // namespace lake

/// - night: 0 day, 1 night; the sunset is on the way.
/// - follow: 1 when the system decides, which shows the sun and moon's track.
[[ stitchable ]] half4 appearanceLandscape(float2 position, half4 color, float2 size, float scale, float night, float follow, float time, float still, texture2d<half> art) {
    using namespace lake;
    Scene s;
    s.night = clamp(night, 0.0, 1.0); s.time = time; s.still = still; s.follow = follow;
    float turn = mix(1.02, 1.02 - M_PI_F, s.night);
    s.sun = hub + spoke * float2(cos(turn), sin(turn));
    s.moon = hub - spoke * float2(cos(turn), sin(turn));
    s.altitude = (s.sun.y - shore) / spoke;
    s.dark = smoothstep(0.02, -0.92, s.altitude);
    s.dusk = smoothstep(0.66, 0.12, s.altitude) * smoothstep(-1.02, -0.22, s.altitude);

    float2 p = float2(position.x - 0.5 * size.x, size.y - position.y) * (100.0 / size.y);
    float4 near = layer(art, 2, p, 0.0, s);
    float3 c = float3(0);
    if (near.a < 0.999) c = p.y > shore ? beyond(art, p, false, s) : water(art, p, s);
    c = c * (1.0 - near.a) + near.rgb;

    float t = s.still > 0.5 ? 2.0 : s.time;
    // Smoke from the chimney, leaning with the breeze and thinning as it climbs.
    float2 pot = float2(-35.8, 66.2);
    float rise = (p.y - pot.y) / 34.0;
    if (rise > 0.0 && rise < 1.0) {
        float drift = pot.x + rise * rise * 15.0 + 2.2 * rise * sin(rise * 7.0 - t * 0.9);
        float wide = 1.0 + 5.2 * rise;
        float puff = noise(float2((p.x - drift) / wide * 1.5 + 4.0, rise * 9.0 - t * 0.85)) * 0.7 + noise(float2((p.x - drift) / wide * 3.0, rise * 18.0 - t * 1.4)) * 0.3;
        float a = exp(-square((p.x - drift) / wide)) * smoothstep(0.22, 0.72, puff) * smoothstep(0.0, 0.05, rise) * square(1.0 - rise) * 0.8;
        c = mix(c, mix(mix(float3(0.97, 0.98, 1.0), float3(0.98, 0.74, 0.62), s.dusk), float3(0.42, 0.46, 0.64), s.dark), a);
    }
    if (s.dark > 0.55 && s.still < 0.5) {
        // Fireflies over the grass.
        for (int i = 0; i < 9; i++) {
            float k = float(i);
            float2 at = float2(-78.0 + 19.0 * k + 7.0 * sin(t * 0.31 + k * 2.1), 12.0 + 9.0 * hash(float2(k, 3.0)) + 3.0 * sin(t * 0.47 + k * 1.3));
            float blink = pow(max(sin(t * 1.1 + k * 2.4), 0.0), 3.0) * smoothstep(0.55, 1.0, s.dark);
            float r = length(p - at);
            c += float3(0.95, 1.0, 0.45) * blink * (0.5 * exp(-r * 0.9) + smoothstep(0.55, 0.25, r));
        }
    }
    float2 corner = position / size - 0.5;
    c *= 1.0 - mix(0.08, 0.26, s.dark) * smoothstep(0.20, 0.62, dot(corner, corner));
    float2 q = floor(position * scale);
    c += (hash(q) + hash(q + 17.0) - 1.0) / 255.0;
    return half4(half3(saturate(c)), 1.0h);
}
