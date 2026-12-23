//
//  ThemeRoomLight.metal
//  rootshell
//
//  Lights the theme's room as a space. The painter supplies it in sheets: the
//  wall and floor, the furniture, what hangs from the ceiling, and a map of the
//  openings. Each stands at its own depth here. Sun and moon are traced back
//  through the real shape of the window, so they fall across the floor and the
//  furniture alike, and every lamp and flame lights and shades what is near it.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

namespace room {

struct Light { float3 at; float reach; float3 color; float power; bool casts; };
struct Scene {
    float2 size; float k, extra, ceiling, night, time; float2 camera;
    float sun, wet; int count; float3 sunColor, ambient; Light lights[8];
};

// Room units: x and y as the painter uses them, z out from the wall.
constant float floorLine = 113.0;
constant float floorDepth = 64.0;       // from the wall to the front edge
constant float2 vanishing = float2(180.0, 30.0);
constant float standing = 24.0;         // where the furniture is
constant float hanging = 34.0;
constant float3 sunward = float3(-0.74, -1.18, -1.0);   // back toward the window, per unit of depth

static float3 linear(float3 c) { return c * (c * (c * 0.305306011 + 0.682171111) + 0.012522878); }
static float3 encoded(float3 c) { return max(1.055 * pow(max(c, 0.0), 0.416666667) - 0.055, 0.0); }
static float hash(float2 p) { float3 q = fract(float3(p.xyx) * 0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
static float noise(float2 p) {
    float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}

static Scene unpack(device const float *u) {
    Scene s;
    s.size = float2(u[0], u[1]); s.k = u[2]; s.extra = u[3]; s.ceiling = u[4]; s.night = u[5]; s.time = u[6]; s.camera = float2(u[7], u[8]);
    s.sun = u[9]; s.wet = u[10]; s.count = int(u[11]);
    s.sunColor = linear(float3(u[12], u[13], u[14])); s.ambient = linear(float3(u[15], u[16], u[17]));
    for (int i = 0; i < 8; i++) { device const float *l = u + 18 + i * 9; s.lights[i] = { float3(l[0], l[1], l[2]), l[3], linear(float3(l[4], l[5], l[6])), l[7], l[8] > 0.5 }; }
    return s;
}

/// A sheet at a point in room units.
static float4 sheet(SwiftUI::Layer layer, int index, float2 q, thread const Scene &s) {
    float2 p = float2((q.x + s.extra) * s.k, (q.y - s.ceiling) * s.k);
    p = clamp(p, float2(0.5), s.size - 0.5);
    return float4(layer.sample(float2(p.x, p.y + float(index) * s.size.y)));
}
static float3 paint(float4 c) { return linear(c.rgb / max(c.a, 1e-3)); }
/// A dark theme's surfaces are painted as they look unlit; lamplight needs a little more in them to give back.
static float3 body(float3 albedo, thread const Scene &s) { return mix(albedo, albedo * 1.35 + 0.012, s.night); }

/// Sun or moon at a point: 1 where a line back toward it leaves by the glass and nothing stands in the way.
static float sunlight(SwiftUI::Layer layer, float3 p, float turn, bool shaded, thread const Scene &s) {
    float2 at = p.xy + sunward.xy * p.z;
    float open = 0.0, spread = 0.5 + p.z * 0.045;
    for (int i = 0; i < 4; i++) { float a = turn + float(i) * 1.5708; open += sheet(layer, 3, at + float2(cos(a), sin(a)) * spread, s).r; }
    open *= 0.25;
    if (shaded && open > 0.003 && p.z > standing + 1.0) {
        float back = p.z - standing;
        float2 through = p.xy + sunward.xy * back;
        float blocked = 0.0;
        for (int i = 0; i < 4; i++) { float a = turn + float(i) * 1.5708; blocked += sheet(layer, 4, through + float2(cos(a), sin(a)) * back * 0.05, s).a; }
        open *= 1.0 - 0.92 * blocked / 4.0;
    }
    return open;
}

/// What the lamps add at `p`, facing `n`.
static float3 lamps(SwiftUI::Layer layer, float3 p, float3 n, float wrap, float turn, bool shaded, thread const Scene &s) {
    float3 total = float3(0);
    for (int i = 0; i < s.count; i++) {
        Light l = s.lights[i];
        float3 d = l.at - p;
        float gap = length(d);
        float falls = 1.0 / (1.0 + pow(gap / l.reach, 2.4) * 3.0);
        float faces = max((dot(n, d) / gap + wrap) / (1.0 + wrap), 0.0);
        float3 add = l.color * l.power * falls * faces;
        if (shaded && l.casts && p.z < standing - 1.0 && l.at.z > standing) {
            // The furniture's soft outline, thrown onto the wall behind it.
            float t = (standing - p.z) / (l.at.z - p.z);
            float2 through = mix(p.xy, l.at.xy, t);
            float blocked = sheet(layer, 4, through, s).a;
            add *= 1.0 - 0.80 * blocked;
        }
        total += add;
    }
    return total;
}

/// A rounded surface normal for a flat cut-out, from its softened copy: it turns away toward its own edges, and follows its painted light and dark.
static float3 relief(SwiftUI::Layer layer, int index, float2 q, float reach, float amount, thread const Scene &s) {
    const float3 grey = float3(0.3, 0.59, 0.11);
    float4 r = sheet(layer, index, q + float2(reach, 0), s), l = sheet(layer, index, q - float2(reach, 0), s);
    float4 d = sheet(layer, index, q + float2(0, reach), s), u = sheet(layer, index, q - float2(0, reach), s);
    float2 g = float2(r.a - l.a, d.a - u.a), t = float2(dot(r.rgb - l.rgb, grey), dot(d.rgb - u.rgb, grey));
    return normalize(float3(-g * amount - t * 0.9, 1.0));
}

static float3 tone(float3 c) {
    float peak = max(c.r, max(c.g, c.b));
    if (peak <= 0.62) return c;
    float mapped = 0.62 + 0.38 * (1.0 - exp(-(peak - 0.62) / 0.38));
    return mix(c * (mapped / peak), float3(mapped), smoothstep(1.0, 6.0, peak) * 0.7);
}

/// The wall and everything flat on it, or the floor, lit.
static float3 shell(SwiftUI::Layer layer, float2 q, float turn, bool mirror, thread const Scene &s) {
    float4 base = sheet(layer, 0, q, s);
    float3 albedo = paint(base);
    float4 map = sheet(layer, 3, q, s);
    float fire = smoothstep(0.60, 0.80, map.g), glass = smoothstep(0.2, 0.45, map.g) * (1.0 - fire);
    if (q.y < floorLine) {
        const float3 grey = float3(0.3, 0.59, 0.11);
        float2 t = float2(dot(sheet(layer, 0, q + float2(0.5, 0), s).rgb - sheet(layer, 0, q - float2(0.5, 0), s).rgb, grey), dot(sheet(layer, 0, q + float2(0, 0.5), s).rgb - sheet(layer, 0, q - float2(0, 0.5), s).rgb, grey));
        float3 n = normalize(float3(-t * 1.1, 1.0));
        float3 p = float3(q, 0.0);
        // Dim in the corners, where the wall meets the floor and the ceiling.
        float shade = mix(0.58, 1.0, smoothstep(0.0, 26.0, floorLine - q.y)) * mix(0.62, 1.0, smoothstep(0.0, 34.0, q.y - s.ceiling));
        float3 light = s.ambient * mix(1.0, 1.05, s.night) * shade;
        // Daylight washing back around the opening.
        light += lamps(layer, p, n, 0.15, turn, !mirror, s);
        float3 color = body(albedo, s) * light;
        return mix(mix(color, albedo * mix(1.15, 1.25, s.night), glass), albedo * 2.0, fire);
    }
    float depth = (q.y - floorLine) / (150.0 - floorLine);
    float u = vanishing.x + (q.x - vanishing.x) * (floorLine - vanishing.y) / (q.y - vanishing.y);
    float3 p = float3(u, floorLine, depth * floorDepth);
    float3 n = float3(0, -1, 0);
    float3 light = s.ambient * mix(0.92, 0.85, s.night) * mix(0.55, 1.0, smoothstep(0.0, 0.35, depth));
    light += lamps(layer, p, n, 0.25, turn, false, s) * 1.15;
    light += s.sunColor * s.sun * sunlight(layer, p, turn, true, s) * mix(1.0, 0.75, s.night);
    // Shade pooling under what stands here.
    float under = 0.0;
    for (int i = 0; i < 6; i++) { float w = (float(i) - 2.5) * 3.2; under += sheet(layer, 4, float2(u + w, floorLine + 1.5 - abs(w) * 0.35), s).a; }
    light *= 1.0 - 0.72 * (under / 6.0) * exp(-pow((p.z - standing + 4.0) / 15.0, 2.0));
    return body(albedo, s) * light;
}

} // namespace room

[[ stitchable ]] half4 themeRoomLight(float2 position, SwiftUI::Layer layer, float scale, float edge, device const float *values, int count) {
    using namespace room;
    float shown = saturate((edge - position.x) * scale + 0.5);
    if (shown <= 0.0) return half4(0.0h);
    if (count < 90) return layer.sample(position);
    Scene s = unpack(values);
    float2 q = float2(position.x / s.k - s.extra, position.y / s.k + s.ceiling);

    // Nearer things slide further as the view drifts.
    float2 front = q + s.camera * (standing / 24.0), near = q + s.camera * (hanging / 24.0);
    float depth = clamp((q.y - floorLine) / (150.0 - floorLine), 0.0, 1.0);
    float2 back = q + float2(s.camera.x * depth * floorDepth / 24.0, 0.0);

    // Turns each pixel's few samples a different way, so soft edges come out smooth instead of stepped.
    float jitter = fract(52.9829189 * fract(dot(floor(position * scale), float2(0.06711056, 0.00583715)))), turn = jitter * 2.0 * M_PI_F;
    float3 color = shell(layer, back, turn, false, s);
    if (back.y > floorLine) {
        // Polish: the room upside down in the floor, blurring with distance from what it mirrors.
        float4 map = sheet(layer, 3, back, s);
        float gloss = mix(0.30, 0.42, s.night) * (1.0 - 0.94 * map.b) * mix(1.0, 0.55, depth);
        float3 seen = float3(0);
        float wood = noise(float2(back.x * 0.5, back.y * 2.4)) - 0.5;
        for (int i = 0; i < 5; i++) {
            float w = (float(i) - 2.5 + jitter) * (0.25 + depth * 1.1);
            float2 up = float2(back.x + w + wood * 1.1, 2.0 * (floorLine + 5.5) - back.y - 3.0 + w * 0.7 * depth);
            float2 wall = float2(up.x, floorLine - (back.y - floorLine) * 2.3 + w);
            float4 thing = sheet(layer, 1, up, s);
            float3 behind = shell(layer, wall, turn, true, s);
            seen += mix(behind, paint(thing) * (s.ambient * 0.6 + 0.25), thing.a);
        }
        color += seen / 5.0 * gloss * (0.28 + 0.72 * pow(1.0 - depth * 0.6, 2.0));
    }

    float4 thing = sheet(layer, 1, front, s);
    if (thing.a > 0.004) {
        float3 n = relief(layer, 4, front, 1.4, 1.9, s);
        float3 p = float3(front, standing);
        float3 albedo = paint(thing);
        float low = mix(0.62, 1.0, smoothstep(0.0, 30.0, floorLine + 6.0 - front.y));
        float3 light = s.ambient * mix(0.95, 0.80, s.night) * low * (0.72 + 0.28 * max(-n.y, 0.0) + 0.2 * n.z);
        light += lamps(layer, p, n, 0.35, turn, false, s);
        // The window's own light, raking across from its side.
        float rake = max(dot(n, normalize(float3(sunward.x, sunward.y, 0.85))), 0.0);
        light += s.sunColor * s.sun * sunlight(layer, p, turn, false, s) * (0.35 + 0.9 * rake) * mix(0.9, 0.20, s.night);
        float3 lit = albedo * light;
        // Lacquer, glass and leather catch the lamps; the darkest things are holes, or eyes, and keep their depth.
        float polish = smoothstep(0.01, 0.12, dot(albedo, float3(0.3, 0.59, 0.11)));
        for (int i = 0; i < s.count; i++) {
            Light l = s.lights[i];
            float3 h = normalize(normalize(l.at - p) + float3(0, 0, 1));
            lit += l.color * l.power * pow(max(dot(n, h), 0.0), 42.0) * 0.16 * polish / (1.0 + pow(length(l.at - p) / l.reach, 2.0) * 2.0);
        }
        // Screens and flames shine through whatever the light is doing.
        float own = smoothstep(0.7, 0.9, sheet(layer, 3, front, s).g);
        lit = mix(lit, albedo * mix(1.0, 1.7, s.night), own);
        float peak = max(albedo.r, max(albedo.g, albedo.b));
        lit = max(lit, albedo * smoothstep(0.80, 1.0, peak) * 0.40 * s.night);
        color = mix(color, lit, thing.a);
    }
    float4 over = sheet(layer, 2, near, s);
    if (over.a > 0.004) {
        float3 n = relief(layer, 2, near, 1.4, 0.6, s);
        float3 albedo = paint(over);
        float3 light = s.ambient * mix(0.95, 0.85, s.night) + lamps(layer, float3(near, hanging - 6.0), n, 0.5, turn, false, s) * 0.55;
        light += s.sunColor * s.sun * sunlight(layer, float3(near, hanging), turn, false, s) * 0.8;
        float peak = max(albedo.r, max(albedo.g, albedo.b));
        color = mix(color, max(albedo * light, albedo * smoothstep(0.8, 1.0, peak) * 1.3), over.a);
    }

    // Light in the air: a few steps out from the wall, each asking whether the sun gets that far.
    if (s.sun > 0.2) {
        float air = 0.0;
        for (int i = 0; i < 14; i++) {
            float z = (float(i) + jitter) / 14.0 * floorDepth;
            // Only what hangs in front of whatever is seen here: the furniture, or the floor where the view meets it.
            if (z < standing * thing.a || (q.y > floorLine && z > mix(depth * floorDepth, floorDepth, thing.a))) continue;
            float2 at = q + sunward.xy * z;
            air += sheet(layer, 3, at, s).r;
        }
        float dust = 0.75 + 0.5 * noise(q * 0.09 + float2(s.time * 0.05, -s.time * 0.03));
        color += s.sunColor * s.sun * air / 14.0 * mix(0.070, 0.020, s.night) * dust;
    }
    for (int i = 0; i < s.count; i++) {
        Light l = s.lights[i];
        float r = length(q - l.at.xy + s.camera * 0.0);
        color += l.color * l.power * (exp(-r * 0.055) * 0.020 + exp(-r * 0.20) * 0.055) * mix(0.35, 0.62, s.night);
    }

    float2 corner = position / s.size - 0.5;
    color *= 1.0 - mix(0.16, 0.34, s.night) * smoothstep(0.16, 0.62, dot(corner, corner));
    float3 c = encoded(tone(color));
    float2 g = floor(position * scale);
    c += (hash(g) + hash(g + 17.0) - 1.0) / 255.0;
    return half4(half3(saturate(c)), 1.0h) * half(shown);
}
