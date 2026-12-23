#include <metal_stdlib>
using namespace metal;

// The Beige Box keyboard, lit once per surface into an image. Lengths are in
// points, x right, y down, z toward the viewer; colors are linear.

struct BeigeCap {
    float4 frame;   // footprint width, height; the face's center from the footprint's
    float4 shape;   // height, travel used (0...1), corner radius, dish depth (negative domes)
    float4 skirt;   // side, back and front slope widths; image padding
    float4 face;    // plastic, lamp behind it (0...1)
    float4 screen;  // light from the terminal above, night (0...1)
    float4 finish;  // pixels per point, gloss, grain, the footprint's offset down the image
    float4 mark;    // homing ridge center, 1 when there is one, unused
};

struct BeigeCase {
    float4 frame;   // width, height, pixels per point, top edge
    float4 shell;   // plastic, well count
    float4 screen;  // light from the terminal above, night (0...1)
    float4 floor;   // well floor, unused
    float4 trim;    // badge center, lock light center; negative x when there is no room
};

static float hash21(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float valueNoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash21(i), hash21(i + float2(1, 0)), f.x),
               mix(hash21(i + float2(0, 1)), hash21(i + float2(1, 1)), f.x), f.y);
}

static float roundBox(float2 p, float2 half_, float radius) {
    float2 q = abs(p) - half_ + radius;
    return length(max(q, 0)) + min(max(q.x, q.y), 0.0) - radius;
}

static float smoothMin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}

static uint pack(float3 linear, float alpha) {
    float3 c = saturate(linear);
    c = select(1.055 * pow(c, 1 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
    return pack_float_to_unorm4x8(float4(c * alpha, alpha));
}

constant float3 lampDirection = float3(-0.3954, -0.6101, 0.6865);

/// Light arriving on a surface, 1 on one that faces the viewer. A lamp stands
/// behind the keyboard to the left; the room fills in the rest.
static float3 roomLight(float3 n, float night) {
    float wrap = 0.10;
    float direct = max(0.0, (dot(n, lampDirection) + wrap) / (1 + wrap));
    float up = (lampDirection.z + wrap) / (1 + wrap);
    float room = 0.5 + 0.5 * n.z;
    float share = mix(0.60, 0.72, night);
    // Lamp light is warm and the room cool, but only where they differ.
    float3 warm = float3(1.0, 0.985, 0.955), cool = mix(float3(0.98, 0.99, 1.02), float3(0.99, 0.98, 0.96), night);
    float3 light = share * warm * direct + (1 - share) * cool * room;
    return light / (share * warm * up + (1 - share) * cool);
}

struct CapSurface { float height; float rise; float inside; };

/// The cap as a height over its footprint: a tapered skirt that rolls over a
/// soft lip into a dished (or domed) top.
static CapSurface capSurface(float2 p, constant BeigeCap &cap) {
    float2 base = cap.frame.xy * 0.5;
    float tall = cap.shape.x, dish = cap.shape.w;
    float side = cap.skirt.x, back = cap.skirt.y, front = cap.skirt.z;
    float2 topCenter = cap.frame.zw;
    float2 topHalf = max(float2(1), base - float2(side, (front + back) * 0.5));
    float foot = cap.shape.z, topRadius = min(foot + 1.6, min(topHalf.x, topHalf.y));

    // Seen from the front, a dish pulls the middle of the face's edges down.
    float2 q = p - topCenter;
    float across = clamp(q.x / topHalf.x, -1.0, 1.0), along = clamp(q.y / topHalf.y, -1.0, 1.0);
    float dip = max(dish, 0.0) * (1 - across * across);
    float2 bent = p - float2(0, dip * 0.42);

    CapSurface out;
    out.inside = -roundBox(p, base, foot);
    float top = roundBox(bent - topCenter, topHalf, topRadius);
    float s = 1;
    if (top > 0) {
        float low = 0, high = 1;
        for (int i = 0; i < 11; i++) {
            float mid = (low + high) * 0.5;
            float d = roundBox(mix(p, bent, mid) - topCenter * mid, mix(base, topHalf, mid), mix(foot, topRadius, mid));
            if (d < 0) { low = mid; } else { high = mid; }
        }
        s = (low + high) * 0.5;
    }
    out.rise = s;
    // The slope carried on past the lip, so the two surfaces meet in a curve.
    float2 edge = normalize(q / topHalf + 1e-4);
    float slope = tall / max(1.0, abs(edge.x) * side + max(edge.y, 0.0) * front + max(-edge.y, 0.0) * back);
    float skirt = top > 0 ? tall * s : tall + min(-top, 8.0) * slope;
    float bowl = dish >= 0 ? tall - dish * (1 - across * across)
                           : tall + dish * along * along;
    out.height = smoothMin(skirt, bowl, 1.5);
    if (cap.mark.z > 0) { out.height += 0.55 * smoothstep(0.55, -0.35, roundBox(p - cap.mark.xy, float2(3.2, 0.6), 0.6)); }
    return out;
}

/// Light in the narrow gaps has bounced off plastic on its way, so it keeps the
/// plastic's color instead of turning gray.
static float3 occlude(float3 plastic, float amount) {
    float3 tint = plastic / max(max3(plastic.r, plastic.g, plastic.b), 1e-3);
    return amount * mix(tint, float3(1), amount);
}

static float4 shadeCap(float2 p, constant BeigeCap &cap) {
    CapSurface here = capSurface(p, cap);
    float night = cap.screen.w, lit = cap.face.w, floating = cap.shape.y < 0 ? 1 : 0;
    float2 half_ = cap.frame.xy * 0.5;
    if (here.inside <= 0) {
        float reach = -here.inside;
        // A lamp key spills onto what is around it; every other cap darkens the well at its foot.
        float spill = lit * 0.62 * exp(-reach * 0.5);
        float shadow = floating > 0 ? 0.42 * pow(saturate(1 - reach / 6), 1.8) * smoothstep(-half_.y * 1.6, half_.y, p.y) : 0.55 * exp(-reach * reach * 1.4);
        return lit > 0 ? float4(cap.face.rgb * float3(1, 0.84, 0.6), spill) : float4(0, 0, 0, shadow);
    }
    float e = 0.14;
    float2 dx = float2(e, 0), dy = float2(0, e);
    float2 slope = float2(capSurface(p + dx, cap).height - capSurface(p - dx, cap).height,
                          capSurface(p + dy, cap).height - capSurface(p - dy, cap).height) / (2 * e);
    slope = clamp(slope, -4.0, 4.0);

    // Fine spark texture on the plastic, worn smooth where the gloss is.
    float2 cell = p * 3.1 + cap.frame.xy;
    float grain = cap.finish.z;
    float2 bump = (float2(valueNoise(cell), valueNoise(cell + 41.7)) - 0.5) * 0.085 * grain;
    float3 n = normalize(float3(-slope + bump, 1));

    float rise = here.rise;
    // Neighbors stand on every side: light runs out toward the foot of the skirt.
    float open = mix(mix(0.26, 0.13, night), 1.0, pow(smoothstep(-0.05, 1.0, rise), 0.9));
    // A pressed key sits in the shade of the keys behind it and to its left.
    float sink = saturate(cap.shape.y);
    float fromBack = p.y + half_.y, fromLeft = p.x + half_.x;
    open *= 1 - sink * (0.5 * exp(-max(0.0, fromBack - 3) * 0.13) + 0.25 * exp(-max(0.0, fromLeft - 2) * 0.2) + 0.06);

    float3 color = cap.face.rgb * roomLight(n, night) * occlude(cap.face.rgb, open);

    // The lamp's reflection: a wide sheen on textured plastic, a tighter glint on polished.
    float3 h = normalize(lampDirection + float3(0, 0, 1));
    float gloss = cap.finish.y;
    float power = mix(22.0, 70.0, gloss), strength = mix(0.11, 0.26, gloss);
    float shine = (pow(saturate(dot(n, h)), power) - pow(saturate(h.z), power)) * strength;
    color += float3(1, 0.96, 0.88) * shine * open * mix(1.0, 0.5, night) * mix(0.45, 1.0, saturate(cap.face.g * 1.6));

    // The terminal above lights whatever faces it.
    color += cap.screen.rgb * saturate(-n.y * 1.1 + 0.02) * open;

    if (lit > 0) {
        // The bulb sits under the middle of the cap and the thick skirt soaks up its light.
        float2 c = (p - cap.frame.zw) / half_;
        float bulb = exp(-dot(c, c) * 1.15);
        float3 deep = cap.face.rgb * float3(0.98, 0.84, 0.70), hot = mix(cap.face.rgb, float3(1.0, 0.86, 0.50), 0.72);
        float3 through = mix(deep, hot, bulb) * mix(0.34, 1.0, smoothstep(0.0, 1.0, rise));
        float3 relief = clamp(roomLight(n, night), 0.55, 1.35);
        color = through * mix(float3(1), relief, 0.55) + float3(1, 0.96, 0.88) * max(0.0, shine) * 1.5;
    }
    return float4(color, 1);
}

kernel void beigeCapKernel(device uint *out [[buffer(0)]],
                           constant BeigeCap &cap [[buffer(1)]],
                           constant uint2 &size [[buffer(2)]],
                           uint2 id [[thread_position_in_grid]]) {
    float scale = cap.finish.x;
    float2 middle = float2(cap.skirt.w) + cap.frame.xy * 0.5 + float2(0, cap.finish.w);
    float4 sum = 0;
    for (int i = 0; i < 9; i++) {
        float2 offset = (float2(i % 3, i / 3) + 0.5) / 3;
        float4 c = shadeCap((float2(id) + offset) / scale - middle, cap);
        sum += float4(c.rgb * c.a, c.a);
    }
    sum /= 9;
    out[id.y * size.x + id.x] = pack(sum.a > 0 ? sum.rgb / sum.a : float3(0), sum.a);
}

// MARK: - Case

static float lampPool(float2 uv, float night) {
    return mix(1.05, mix(0.86, 0.62, night), smoothstep(0.0, 1.25, length((uv - float2(0.3, 0.0)) * float2(0.8, 1.0))));
}

/// Distance to the edge of the key wells, negative inside. Rows that touch
/// flow into one opening with filleted corners.
static float wells(float2 p, constant float4 *rects, int count) {
    float d = 1e5;
    for (int i = 0; i < count; i++) {
        float4 r = rects[i];
        float2 half_ = r.zw * 0.5;
        d = smoothMin(d, roundBox(p - r.xy - half_, half_, min(4.5, min(half_.x, half_.y))), 3.0);
    }
    return d;
}

/// The maker's badge: brushed aluminium let into the plastic, the hash stamped through it.
static float3 badge(float2 q, float3 shell, float night) {
    float edge = roundBox(q, float2(7), 1.5);
    if (edge > 0.7) { return shell; }
    if (edge > 0) { return shell * mix(0.28, 1.0, smoothstep(0.1, 0.7, edge)) + shell * 0.35 * smoothstep(2.0, 6.5, q.y) * smoothstep(0.35, 0.6, edge); }
    float brushed = valueNoise(float2(q.x * 0.5 + 9, q.y * 7)) * 0.6 + valueNoise(float2(q.x * 1.3, q.y * 13 + 5)) * 0.4;
    float sweep = 0.62 + 0.38 * cos((q.x + q.y * 0.55) * 0.34 + 0.9);
    float3 metal = float3(0.60, 0.59, 0.57) * mix(0.62, 1.14, sweep) * mix(0.88, 1.06, brushed) * mix(1.0, 0.42, night);
    float rim = smoothstep(-1.1, 0.0, edge);
    metal *= 1 + rim * 0.55 * clamp(-(q.x + q.y * 1.6) / 9, -1.0, 1.0);
    float2 m = float2(q.x, -q.y) / 5.0;
    float lean = 0.16, across = m.x - m.y * lean;
    float bars = min(abs(abs(m.y) - 0.30), abs(abs(across) - 0.30));
    float inside = max(abs(across) - 0.82, abs(m.y) - 0.82);
    float mark = smoothstep(0.155, 0.095, bars) * smoothstep(0.03, -0.03, inside);
    float below = smoothstep(0.155, 0.095, min(abs(abs(m.y + 0.09) - 0.30), abs(abs(across) - 0.30))) * smoothstep(0.03, -0.03, max(abs(across) - 0.82, abs(m.y + 0.09) - 0.82));
    metal = mix(metal, metal * 1.45, max(0.0, below - mark) * 0.8);
    return mix(metal, float3(0.030, 0.036, 0.050), mark);
}

/// A flat lamp in a slot. `on` lights it and the plastic around it.
static float3 lamp(float2 q, float3 shell, float3 color, float on, float night) {
    float edge = roundBox(q, float2(3.6, 1.25), 0.9);
    float3 around = shell * mix(0.22, 1.0, smoothstep(0.0, 0.75, edge)) + color * on * 0.30 * exp(-max(edge, 0.0) * 0.8);
    if (edge > 0) { return around; }
    float core = exp(-dot(q * float2(0.30, 0.8), q * float2(0.30, 0.8)));
    float3 dark = color * 0.10 + 0.012, bright = color * 0.75 + (color * 0.4 + 0.45) * core;
    float glint = smoothstep(0.55, 0.2, abs(q.y + 0.6)) * smoothstep(3.0, 1.0, abs(q.x + 0.6)) * mix(0.20, 0.08, night);
    return mix(dark, bright, on) + glint;
}

kernel void beigeCaseKernel(device uint *out [[buffer(0)]],
                            constant BeigeCase &box [[buffer(1)]],
                            constant uint2 &size [[buffer(2)]],
                            constant float4 *rects [[buffer(3)]],
                            uint2 id [[thread_position_in_grid]]) {
    float scale = box.frame.z, night = box.screen.w;
    int count = int(box.shell.w);
    float2 p = (float2(id) + 0.5) / scale;
    float d = wells(p, rects, count);
    float e = 0.25;
    float2 away = float2(wells(p + float2(e, 0), rects, count) - wells(p - float2(e, 0), rects, count),
                         wells(p + float2(0, e), rects, count) - wells(p - float2(0, e), rects, count)) / (2 * e);

    // Moulded plastic: a fine spark texture over a slower ripple.
    float2 cell = p * 2.3;
    float2 bump = (float2(valueNoise(cell), valueNoise(cell + 41.7)) - 0.5) * 0.13
        + (float2(valueNoise(p * 0.8), valueNoise(p * 0.8 + 23.1)) - 0.5) * 0.035;

    // The lip rolls down into the well; the back edge rolls away from the viewer.
    float lip = saturate(1 - d / 1.5);
    float2 tilt = away * -lip * lip * 1.6;
    float fromTop = p.y - box.frame.w;
    float backEdge = saturate(1 - fromTop / 1.4);
    tilt.y -= backEdge * backEdge * 1.1;
    float3 n = normalize(float3(tilt + bump * (1 - lip), 1));
    // The pool of lamp light falls off across the case.
    float pool = lampPool(p / box.frame.xy, night);
    float3 shell = box.shell.rgb * roomLight(n, night) * pool;
    float3 h = normalize(lampDirection + float3(0, 0, 1));
    shell += float3(1, 0.96, 0.88) * (pow(saturate(dot(n, h)), 24.0) - pow(h.z, 24.0)) * 0.12 * pool * mix(1.0, 0.5, night);
    shell += box.screen.rgb * (saturate(-n.y * 1.1 + 0.02) + 0.5 * exp(-fromTop * 0.10));

    if (box.trim.x > 0) { shell = badge(p - box.trim.xy, shell, night); }
    if (box.trim.z > 0) {
        shell = lamp(p - box.trim.zw + float2(0, 4), shell, float3(0.10, 0.95, 0.22), 1, night);
        shell = lamp(p - box.trim.zw - float2(0, 4), shell, float3(1.0, 0.46, 0.05), 0, night);
    }

    // Inside: a wall in the case's own plastic, then the dark plate under the keys.
    float shaded = smoothstep(-2.0, 2.0, wells(p + lampDirection.xy * 6, rects, count));
    float3 floor_ = box.floor.rgb * mix(1.0, 0.35, shaded) * pool;
    float wallLight = roomLight(normalize(float3(-away * 2.4, 0.6)), night).x;
    float3 wall = box.shell.rgb * occlude(box.shell.rgb, 0.5) * wallLight * pool;
    float3 inside = mix(wall, floor_, smoothstep(-0.35, -1.0, d));

    float edge = saturate(0.5 - d * scale);
    out[id.y * size.x + id.x] = pack(max(mix(shell, inside, edge), 0.0), 1);
}
