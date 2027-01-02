#include <metal_stdlib>
using namespace metal;

// The Mechanical keyboard's keycaps and its metal deck, lit once per surface
// into an image. Lengths are in points, x right, y down, z toward the viewer;
// colors are linear.

struct MechanicalCap {
    float4 frame;   // footprint width, height; image width, height
    float4 shape;   // height, foot radius, face radius, dish depth (negative domes)
    float4 skirt;   // side, back and front slope widths; pixels per point
    float4 face;    // plastic, lamp behind it (0...1)
    float4 light;   // lamp color, night (0...1)
    float4 mark;    // homing bar below the face's middle (0 for none), half its length, unused
};

struct MechanicalDeck {
    float4 frame;   // width, height, pixels per point, openings
    float4 metal;   // color, night (0...1)
    float4 floor;   // under the keys, bands
    float4 edge;    // the keyboard's top edge, corner radius of an opening
};

namespace mechanical {

static float hash(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x),
               mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}

static float roundBox(float2 p, float2 extent, float radius) {
    float2 q = abs(p) - extent + radius;
    return length(max(q, 0)) + min(max(q.x, q.y), 0.0) - radius;
}

/// Smooth to the second derivative, or the shoulder shows a line where it starts.
static float smoothMin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * h * k * (1 / 6.0);
}

static uint pack(float3 linear, float alpha) {
    float3 c = saturate(linear);
    c = select(1.055 * pow(c, 1 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
    return pack_float_to_unorm4x8(float4(c * alpha, alpha));
}

// A wide softbox hangs beyond the top of the keyboard, a little to the left.
constant float3 softbox = float3(-0.1961, -0.5884, 0.7845);

/// Light arriving on a surface, 1 on one that faces the viewer.
static float3 studio(float3 n, float night) {
    float wrap = 0.55;
    float direct = max(0.0, (dot(n, softbox) + wrap) / (1 + wrap));
    float flat_ = (softbox.z + wrap) / (1 + wrap);
    float room = 0.62 + 0.38 * n.z;
    float share = mix(0.62, 0.70, night);
    return float3((share * direct + (1 - share) * room) / (share * flat_ + 1 - share));
}

struct Surface { float height; float rise; float inside; };

/// The cap as a height over its footprint: low walls that roll over a soft
/// shoulder into a shallow dish.
static Surface surface(float2 p, constant MechanicalCap &cap) {
    float2 base = cap.frame.xy * 0.5;
    float tall = cap.shape.x, dish = cap.shape.w;
    float side = cap.skirt.x, back = cap.skirt.y, front = cap.skirt.z;
    float2 middle = float2(0, (back - front) * 0.5);
    float2 extent = max(float2(1), base - float2(side, (front + back) * 0.5));
    float2 q = p - middle;

    float foot = -roundBox(p, base, cap.shape.y);
    float face = roundBox(q, extent, min(cap.shape.z, min(extent.x, extent.y)));
    Surface out;
    out.inside = foot;
    out.rise = face > 0 ? saturate(foot / max(foot + face, 1e-3)) : 1;
    // The wall carried on past the shoulder, so the two surfaces meet in a curve.
    float2 edge = normalize(q / extent * abs(q / extent) * abs(q / extent) + 1e-4);
    float wall = max(0.8, abs(edge.x) * side + max(edge.y, 0.0) * front + max(-edge.y, 0.0) * back);
    float skirt = face > 0 ? tall * out.rise : tall + min(-face, 10.0) * tall / wall;
    float2 r = clamp(q / extent, -1.0, 1.0);
    // Round on a letter, a trough along a wide key, a low crown on Space.
    float2 scoop = float2(r.x * min(1.0, extent.y / extent.x * 1.35), r.y);
    float bowl = dish >= 0 ? tall - dish * (1 - 0.62 * dot(scoop, scoop)) : tall + dish * r.y * r.y;
    out.height = smoothMin(skirt, bowl, 1.9);
    if (cap.mark.x > 0) {
        float bar = roundBox(q - float2(0, cap.mark.x), float2(cap.mark.y, 0.55), 0.55);
        out.height += 0.5 * smoothstep(0.55, -0.4, bar);
    }
    return out;
}

static float4 shade(float2 p, constant MechanicalCap &cap) {
    Surface here = surface(p, cap);
    if (here.inside <= 0) { return float4(0); }
    float night = cap.light.w, lit = cap.face.w;
    float e = 0.12;
    float2 slope = float2(surface(p + float2(e, 0), cap).height - surface(p - float2(e, 0), cap).height,
                          surface(p + float2(0, e), cap).height - surface(p - float2(0, e), cap).height) / (2 * e);
    slope = clamp(slope, -3.5, 3.5);
    // The fine texture of PBT, felt more than seen.
    float2 cell = p * 4.3 + cap.frame.xy;
    float2 bump = (float2(noise(cell), noise(cell + 41.7)) - 0.5) * 0.035;
    float3 n = normalize(float3(-slope + bump, 1));

    // Light runs out toward the foot, down between the keys.
    float open = mix(mix(0.74, 0.56, night), 1.0, smoothstep(-0.1, 0.8, here.rise));
    float3 plastic = cap.face.rgb;
    float3 tint = plastic / max(max3(plastic.r, plastic.g, plastic.b), 1e-3);
    float3 color = plastic * studio(n, night) * open * mix(tint, float3(1), mix(0.45, 1.0, open));

    // A soft sheen, and the thin bright line where the shoulder turns to the light.
    float3 h = normalize(softbox + float3(0, 0, 1));
    float sheen = (pow(saturate(dot(n, h)), 16.0) - pow(h.z, 16.0)) * 0.05;
    float grazing = pow(1 - saturate(n.z), 2.0) * saturate(dot(n, softbox) * 1.2);
    color += (sheen * mix(0.2, 1.0, saturate(plastic.g * 1.5)) + grazing * mix(0.16, 0.30, night)) * open * mix(float3(1), tint, 0.35);

    if (lit > 0) {
        // Lit from below: brightest over the lamp, deeper in the walls.
        float2 c = p / (cap.frame.xy * 0.5);
        float lamp = exp(-dot(c, c) * 0.9);
        float3 through = plastic * mix(0.80, 1.10, lamp) * mix(0.72, 1.0, here.rise);
        color = mix(color, through * mix(float3(1), studio(n, night), 0.5) + grazing * 0.12, lit);
    }
    return float4(color, 1);
}

} // namespace mechanical

kernel void mechanicalCapKernel(device uint *out [[buffer(0)]],
                                constant MechanicalCap &cap [[buffer(1)]],
                                constant uint2 &size [[buffer(2)]],
                                uint2 id [[thread_position_in_grid]]) {
    float scale = cap.skirt.w;
    float4 sum = 0;
    for (int i = 0; i < 9; i++) {
        float2 offset = (float2(i % 3, i / 3) + 0.5) / 3;
        float4 c = mechanical::shade((float2(id) + offset) / scale - cap.frame.zw * 0.5, cap);
        sum += float4(c.rgb * c.a, c.a);
    }
    sum /= 9;
    out[id.y * size.x + id.x] = mechanical::pack(sum.a > 0 ? sum.rgb / sum.a : float3(0), sum.a);
}

// MARK: - Deck

/// Bead-blasted metal with an opening milled for every key. `rects` holds the
/// openings (x, y, width, height), then the bands the deck covers.
kernel void mechanicalDeckKernel(device uint *out [[buffer(0)]],
                                 constant MechanicalDeck &deck [[buffer(1)]],
                                 constant uint2 &size [[buffer(2)]],
                                 constant float4 *rects [[buffer(3)]],
                                 uint2 id [[thread_position_in_grid]]) {
    using namespace mechanical;
    float scale = deck.frame.z, night = deck.metal.w;
    int openings = int(deck.frame.w), bands = int(deck.floor.w);
    float2 p = (float2(id) + 0.5) / scale;

    float covered = 0;
    for (int i = 0; i < bands; i++) {
        float4 band = rects[openings + i];
        if (p.y >= band.y && p.y <= band.y + band.w) { covered = 1; }
    }
    if (covered == 0) { out[id.y * size.x + id.x] = 0; return; }

    float d = 1e5, cast_ = 1e5, near = 0;
    float2 toward = 0;
    for (int i = 0; i < openings; i++) {
        float4 r = rects[i];
        float2 extent = r.zw * 0.5, q = p - r.xy - extent;
        float radius = min(deck.edge.y, min(extent.x, extent.y) * 0.5);
        float here = roundBox(q, extent, radius);
        if (here < d) {
            d = here;
            float e = 0.2;
            toward = float2(roundBox(q + float2(e, 0), extent, radius) - roundBox(q - float2(e, 0), extent, radius),
                            roundBox(q + float2(0, e), extent, radius) - roundBox(q - float2(0, e), extent, radius)) / (2 * e);
        }
        // The cap standing in it keeps light off the metal in front of it.
        float shadow = roundBox(q - float2(0.5, 2.4), extent - 0.6, radius + 1);
        cast_ = min(cast_, shadow);
        near += exp(-max(here, 0.0) * 0.55);
    }

    float2 uv = p / deck.frame.xy;
    // The softbox falls off down the deck; the blasted surface scatters it.
    float pool = mix(1.07, mix(0.93, 0.82, night), smoothstep(0.0, 1.1, length((uv - float2(0.42, -0.05)) * float2(0.55, 1.0))));
    float grain = (noise(p * 5.1) - 0.5) * 0.045 + (noise(p * 2.3 + 17) - 0.5) * 0.02;
    float3 metal = deck.metal.rgb * pool * (1 + grain);

    // A hair-thin chamfer around each opening: bright where it faces the light.
    float chamfer = smoothstep(0.75, 0.15, d) * smoothstep(-0.35, 0.05, d);
    float facing = dot(-toward, softbox.xy) * 1.5;
    metal += deck.metal.rgb * chamfer * facing * mix(0.30, 0.55, night) + chamfer * max(facing, 0.0) * mix(0.05, 0.022, night);

    float shade = smoothstep(3.0, -2.4, cast_) * mix(0.42, 0.50, night) + saturate(near - 0.3) * 0.05;
    metal *= 1 - shade;

    // The deck's own front edge catches the light where it meets the terminal.
    float top = p.y - deck.edge.x;
    metal += (deck.metal.rgb * 0.55 + mix(0.10, 0.03, night)) * smoothstep(1.0 / scale + 0.35, 0.0, top);

    // The far side of a gap is in the shade of its rim, the near side in the shade of the cap.
    float3 floor_ = deck.floor.rgb * mix(0.75, 1.25, saturate(0.5 - toward.y * 0.5));
    float inside = saturate(0.5 - d * scale);
    out[id.y * size.x + id.x] = pack(max(mix(metal, floor_, inside), 0.0), 1);
}
