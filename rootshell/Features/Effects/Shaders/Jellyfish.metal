// Jellyfish.metal
// rootshell
// Living tissue as thin sheets of light: a bell of gel over a patterned inner
// wall, ruffled mouth arms, beaded tentacles, and the drifting snow they light.
// Everything is antialiased analytically, so the pass needs no multisampling.
// On light themes the same tissue returns absorbance and prints as ink.

#include "JellyfishCommon.h"

constexpr sampler jfSkinSampler(coord::normalized, s_address::repeat, t_address::clamp_to_edge,
                                filter::linear, mip_filter::linear, max_anisotropy(4));
constexpr sampler jfLinear(coord::normalized, address::clamp_to_zero, filter::linear);
constant float3 jfSun = float3(-0.381f, -0.802f, 0.461f);
constant uint jfRingSegments = 97;   // JellyfishAssets.segments + 1
constant uint jfArmColumns = 11;     // JellyfishAssets.armColumns + 1

// MARK: Placement

static float jfPerspective(float z, constant JFBody &b) { return b.center.z / max(b.center.z - z, b.center.w); }
static float2 jfScreen(float3 p, constant JFBody &b) {
    return b.center.xy + (p.xy - b.center.xy) * jfPerspective(p.z, b);
}
static float4 jfClip(float2 p, constant JFFrame &f) {
    float2 n = (p - f.region.xy) / f.region.zw;
    return float4(n.x * 2 - 1, 1 - n.y * 2, 0, 1);
}
static float3 jfTurn(float3 v, constant JFBody &b) { return b.side.xyz * v.x + b.down.xyz * v.y + b.front.xyz * v.z; }

struct JFWall { float3 p; float3 n; };

/// A point of the bell, in radii from its centre, in body axes. JellyfishBody.margin mirrors it.
static JFWall jfWall(float4 ring, float phi, float s, constant JFBody &b) {
    float2 around = float2(cos(phi), sin(phi));
    float lappet = phi * b.form.x, skirt = smoothstep(0.84f, 1.0f, s) * b.form.y;
    float2 meridian = float2(-ring.w, ring.z);
    float2 profile = ring.xy + meridian * skirt * (cos(lappet) - 0.4f);
    float pull = s * s;
    profile.x *= 1 + b.sway.z * pull * cos(phi * 2 + b.sway.w);
    JFWall w;
    w.p = float3(around.x * profile.x, profile.y, around.y * profile.x);
    w.p.xz += b.sway.xy * pull;
    w.p.y += dot(b.sway.xy, around) * pull * 0.45f;
    // Lappets bulge between their notches.
    float bulge = sin(lappet) * min(skirt * b.form.x * 0.55f, 0.55f);
    w.n = float3(around.x * ring.z - around.y * bulge, ring.w, around.y * ring.z + around.x * bulge);
    return w;
}

// MARK: Shared light

/// Light from the organs inside the bell reaching a point, in radii from its centre.
static float3 jfInnerLight(float3 p, constant JFBody &b) {
    float3 d = p - b.down.xyz * b.optics.z;
    return b.organ.rgb * b.organ.w * 0.42f / (0.30f + dot(d, d) * 3.6f);
}

/// Photocytes: a pinwheel round the margin that then runs through the tissue.
static float jfPinwheel(float turn, constant JFBody &b) {
    float age = b.flash.x;
    if (age < 0) return 0;
    float behind = fract(age * 0.62f - turn * b.flash.z);
    float other = fract(behind + 0.5f);
    float trail = exp(-behind * 7) * smoothstep(0.0f, 0.05f, behind) + 0.55f * exp(-other * 9) * smoothstep(0.0f, 0.05f, other);
    return trail * smoothstep(0.0f, 0.35f, age) * (1 - smoothstep(2.6f, 4.0f, age)) * b.flash.y;
}
/// The pulse of light that leaves the margin and runs down a strand.
static float jfWave(float v, float turn, constant JFBody &b) {
    float age = b.flash.x, head = (age - 0.45f - fract(turn * b.flash.z) * 1.1f) * 0.42f, d = v - head;
    return exp(-d * d * (d > 0 ? 700 : 160)) * smoothstep(0.0f, 0.03f, head) * (1 - smoothstep(3.6f, 5.2f, age)) * b.flash.y;
}
/// The same pulse, with the sparks it leaves behind it.
static float jfRunner(float v, float turn, float seed, constant JFBody &b) {
    float age = b.flash.x;
    if (age < 0) return 0;
    float head = (age - 0.45f - fract(turn * b.flash.z) * 1.1f) * 0.42f;
    float d = v - head;
    float glow = exp(-d * d * 520) * step(0.0f, head);
    float cell = floor(v * 60), c = v * 60 - cell - 0.5f;
    float spark = step(0.70f, jfHash(cell + seed * 31)) * exp(-c * c * 26) * exp(-max(-d, 0.0f) * 6) * step(d, 0.0f);
    spark *= 0.5f + 0.5f * sin(age * 11 + jfHash(cell * 3 + seed) * 40);
    return (glow * 1.5f + spark * 0.8f) * (1 - smoothstep(3.6f, 5.2f, age)) * b.flash.y;
}

// MARK: Bell

struct JFShell {
    float4 position [[position]];
    float3 normal;
    float3 place;            // radii from the bell's centre, view axes
    float2 uv;
    float inner [[flat]];
};

vertex JFShell jellyfishShellVertex(uint vid [[vertex_id]], uint layer [[instance_id]],
                                    constant JFFrame &f [[buffer(0)]], constant JFBody &b [[buffer(1)]],
                                    const device JFRing *rings [[buffer(2)]], constant uint &outerFirst [[buffer(3)]],
                                    constant uint &ringCount [[buffer(4)]]) {
    bool inner = (layer == 0) != (outerFirst == 1);
    uint ring = vid / jfRingSegments;
    float s = float(ring) / float(ringCount - 1), turn = float(vid % jfRingSegments) / float(jfRingSegments - 1);
    JFWall w = jfWall(inner ? rings[ring].inner : rings[ring].outer, turn * jfTau, s, b);
    JFShell out;
    out.place = jfTurn(w.p, b);
    out.normal = jfTurn(w.n, b);
    out.position = jfClip(jfScreen(float3(b.center.xy, 0) + out.place * b.center.w, b), f);
    out.uv = float2(turn, s);
    out.inner = inner;
    return out;
}

fragment half4 jellyfishShell(JFShell in [[stage_in]], constant JFFrame &f [[buffer(0)]], constant JFBody &b [[buffer(1)]],
                              texture2d_array<half> skin [[texture(0)]]) {
    bool inner = in.inner > 0.5f;
    float s = in.uv.y, turn = in.uv.x;
    float4 t = float4(skin.sample(jfSkinSampler, in.uv, inner ? 1 : 0, bias(b.optics.x * 0.45f)));
    float3 n = normalize(in.normal);
    // The outline fades over the last pixel, where the wall turns edge-on.
    float grazing = n.z * n.z, soften = 2.0f + b.optics.x;
    float outline = saturate(grazing / max(fwidth(grazing) * soften, 1e-5f));
    outline *= saturate((1 - s) / max(fwidth(s) * soften, 1e-5f));
    float path = 1.17f / (abs(n.z) + 0.17f), sheet = path * sqrt(path);   // gel gathers toward the rim

    float margin = smoothstep(0.90f, 0.985f, s);
    float cloud = inner ? 0.5f : t.g;
    float gel = b.gel.w * sheet * (inner ? 0.26f : 0.18f + 0.44f * cloud) * (1 + margin * 0.8f);
    float stain = b.pigment.w * t.r * mix(path, 1.0f, 0.75f);
    float canals = inner ? t.g : 0, organ = inner ? t.b : 0, lamp = inner ? t.a : 0;

    if (f.look.y > 0.5f) {
        // Ink: washes for gel, darker strokes for canals, organs, and the outline.
        float3 wash = (1 - b.gel.rgb) * (gel * 0.40f + canals * 0.34f + margin * 0.10f);
        wash += (1 - b.pigment.rgb) * stain * 0.75f + (1 - b.organ.rgb) * (organ * 0.55f + lamp * 0.5f);
        return half4(half3(wash * outline * b.optics.y), 0);
    }

    if (!inner) {
        float3 round = normalize(cross(b.down.xyz, n) + 1e-5f), along = cross(n, round);
        n = normalize(n + (round * (t.b - 0.5f) + along * (t.a - 0.5f)) * b.form.z);
    }
    float sunward = dot(n, jfSun);
    float wrap = saturate(sunward * 0.62f + 0.38f), through = saturate(-sunward * 0.7f + 0.2f);
    float above = saturate(0.5f - 0.5f * n.y);
    float light = 0.10f + 0.16f * above + 0.44f * wrap * wrap + 0.20f * through;
    float3 glow = jfInnerLight(in.place, b);

    float3 color = b.gel.rgb * (light + glow) * gel + b.pigment.rgb * (light * 1.25f + glow * (inner ? 0.40f : 0.8f)) * stain;
    float coverage = 1 - exp(-(gel + stain));
    color *= coverage / max(gel + stain, 1e-4f);

    // Tissue that shines on its own.
    float3 pale = mix(b.gel.rgb, float3(1), 0.35f);
    color += pale * canals * (0.10f + 0.40f * light + glow) * 0.42f;
    color += b.organ.rgb * organ * (0.22f + 0.40f * b.organ.w);
    color += b.spark.rgb * lamp * b.spark.w;
    color += pale * margin * (inner ? 0.035f : 0.055f) * (0.7f + 0.5f * b.side.w);
    if (b.flash.x >= 0) {
        float wheel = jfPinwheel(turn, b), age = b.flash.x;
        float d = s - 0.95f, climb = s - 1.0f + (age - 0.5f) * 0.34f;
        color += b.spark.rgb * wheel * (exp(-d * d * 420) * (0.6f + 3.2f * lamp) + (canals + lamp) * exp(-climb * climb * 90) * 1.6f);
    }
    if (!inner && in.normal.z > 0) {
        // Wet surface: the sun's glint, and the bright window of the surface above.
        float3 h = normalize(jfSun + float3(0, 0, 1));
        float hn = saturate(dot(n, h)), hn8 = hn * hn; hn8 *= hn8; hn8 *= hn8;
        float glint = pow(hn8, 62.0f) * 1.5f + hn8 * hn8 * hn8 * 0.10f;
        float rim = 1 - abs(n.z), fresnel = 0.03f + 0.97f * rim * rim * rim * rim;
        float up = 1 - 2 * n.z * n.y - 1;
        float2 q = in.place.xz * 3.1f + float2(f.target.w * 0.13f, f.target.w * 0.09f);
        float ripple = sin(q.x * 2.1f + sin(q.y * 1.9f + f.target.w * 0.45f) * 1.3f) + sin(q.y * 2.6f - f.target.w * 0.36f + sin(q.x * 1.4f) * 1.1f);
        float net = saturate(1 - abs(ripple) * 0.75f); net *= net * net;
        float window = smoothstep(0.35f, 0.95f, up) * (0.35f + 0.65f * net);
        // A film's worth of colour where the gel is seen edge-on.
        float3 film = 0.62f + 0.38f * cos(jfTau * (path * 0.21f + s * 1.1f + float3(0.02f, 0.35f, 0.68f)));
        float3 wet = mix(float3(1), film, 0.55f * rim) * (glint + fresnel * (0.16f + window * 0.9f));
        color += mix(pale, float3(1), 0.4f) * (wet * b.form.w * 0.55f + net * saturate(-n.y) * 0.10f * light);
    }
    float seen = outline * b.optics.y;
    return half4(half3(color * seen), half(coverage * seen));
}

// MARK: Strands

struct JFCurve { float3 p; float3 d; };

/// Uniform cubic B-spline whose phantom ends make it start on the first node.
static JFCurve jfCurve(const device float4 *nodes, uint first, uint count, float t) {
    uint k = min(uint(max(t, 0.0f)), count - 2);
    float u = t - float(k);
    float3 b = nodes[first + k].xyz, c = nodes[first + k + 1].xyz;
    float3 a = k == 0 ? 2 * b - c : nodes[first + k - 1].xyz;
    float3 d = k + 2 >= count ? 2 * c - b : nodes[first + k + 2].xyz;
    float3 c1 = (c - a) * 0.5f, c2 = (a - 2 * b + c) * 0.5f, c3 = (d - a + 3 * (b - c)) / 6;
    JFCurve out;
    out.p = (a + 4 * b + c) / 6 + u * (c1 + u * (c2 + u * c3));
    out.d = c1 + u * (2 * c2 + u * 3 * c3);
    return out;
}

struct JFThread {
    float4 position [[position]];
    float across;            // pixels from the centre line
    float reach;             // pixels from the centre line to the edge
    float along;
    float light;
    float depth;
    float turn [[flat]];
    float seed [[flat]];
    float beads [[flat]];
};

static JFThread jfThread(JFCurve c, float width, bool right, constant JFFrame &f, constant JFBody &b) {
    float k = jfPerspective(c.p.z, b), scale = f.target.z;
    float2 p = jfScreen(c.p, b), q = jfScreen(c.p + normalize(c.d + 1e-6f) * 0.5f, b);
    float2 d = q - p;
    d /= max(length(d), 1e-4f);
    // Never thinner than a pixel; a hair keeps its light by fading instead.
    float want = width * k * scale + b.optics.x * 0.35f, half_ = max(want, 0.62f);
    float pad = half_ + 1;
    JFThread out;
    float side = right ? 1.0f : -1.0f;
    out.position = jfClip(p + float2(-d.y, d.x) * side * pad / scale, f);
    out.across = side * pad;
    out.reach = half_;
    out.light = min(want / half_, 1.0f) * min(width * k * scale / max(want, 1e-3f) + 0.35f, 1.0f);
    out.depth = c.p.z / b.center.w;
    return out;
}

vertex JFThread jellyfishTentacleVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                        constant JFFrame &f [[buffer(0)]], constant JFBody &b [[buffer(1)]],
                                        const device float4 *nodes [[buffer(2)]], const device JFStrand *strands [[buffer(3)]],
                                        constant uint &steps [[buffer(4)]]) {
    JFStrand s = strands[iid];
    uint count = uint(s.path.y);
    float v = float(vid / 2) / float(steps);
    JFCurve c = jfCurve(nodes, uint(s.path.x), count, v * float(count - 1));
    float3 axis = normalize(c.d + 1e-6f), n = normalize(cross(axis, float3(0.13f, 0.21f, 1))), m = cross(axis, n);
    // Slack tentacles coil.
    float turnAngle = v * s.look.w * jfTau + s.path.w * 7 - f.target.w * 0.35f;
    float coil = s.look.y * smoothstep(0.02f, 0.25f, v) * (0.4f + 0.6f * sin(v * 9 + s.path.w * 5 + f.target.w * 0.2f));
    c.p += (n * cos(turnAngle) + m * sin(turnAngle)) * coil;
    float bead = s.look.z > 0 ? 1 + 0.18f * sin(v * s.look.z * jfTau) : 1;
    float width = s.path.z * (0.22f + 0.78f * pow(1 - v, 0.8f) + b.front.w * 1.0f * sqrt(saturate(1 - pow((v - 0.93f) / 0.07f, 2.0f)))) * bead * (1 + 0.6f * exp(-v * 22));
    JFThread out = jfThread(c, width, vid & 1, f, b);
    out.along = v; out.turn = s.look.x; out.seed = s.path.w; out.beads = s.look.z;
    out.light *= smoothstep(0.0f, 0.035f, v);
    return out;
}

fragment half4 jellyfishTentacle(JFThread in [[stage_in]], constant JFFrame &f [[buffer(0)]], constant JFBody &b [[buffer(1)]]) {
    float a = abs(in.across), v = in.along;
    float cover = saturate((in.reach - a) / (1 + b.optics.x * 0.5f) + 0.5f);
    float x = min(a / max(in.reach, 0.5f), 1.0f);
    float tip = b.front.w * smoothstep(0.80f, 0.97f, v) * step(0.5f, in.seed);
    float fade = max(smoothstep(1.0f, 0.55f, v) * (0.35f + 0.65f * exp(-v * 1.8f)), min(tip, 1.0f)) * in.light;
    float bead = 0;
    if (in.beads > 0) {
        // Stinging cells sit in rings; past the eye's reach they average out.
        float rate = fwidth(v * in.beads), w = 0.5f + 0.5f * sin(v * in.beads * jfTau);
        bead = mix(w * w * w, 0.31f, saturate(rate * 2.2f));
    }
    if (f.look.y > 0.5f) {
        float3 wash = (1 - mix(b.gel.rgb, b.pigment.rgb, b.flash.w)) * (0.42f + 0.4f * bead);
        return half4(half3(wash * cover * fade * b.optics.y), 0);
    }
    float tube = 0.55f + 0.75f * x * x;
    float near = 1 / (1 + v * 9);
    float3 color = mix(b.gel.rgb, b.pigment.rgb, saturate(b.flash.w + 0.25f * v)) * (0.10f + 0.17f * tube);
    color += b.organ.rgb * b.organ.w * near * 0.16f;
    color += mix(b.gel.rgb, float3(1), 0.4f) * bead * 0.085f;
    color = color * (1 + clamp(in.depth, -0.8f, 0.8f) * 0.35f) + b.spark.rgb * tip * 0.9f;
    float alpha = cover * fade * b.optics.y;
    float runner = b.flash.x >= 0 ? jfRunner(v, in.turn, in.seed, b) * cover * in.light * (1 - v * 0.5f) * b.optics.y : 0;
    return half4(half3(color * alpha + b.spark.rgb * runner * 3.0f), half(alpha * 0.55f));
}

// MARK: Fringe

/// Hundreds of short hairs along the margin, posed entirely here.
vertex JFThread jellyfishFringeVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                      constant JFFrame &f [[buffer(0)]], constant JFBody &b [[buffer(1)]],
                                      constant JFRing &margin [[buffer(2)]], constant float4 &fringe [[buffer(3)]],
                                      constant uint &steps [[buffer(4)]]) {
    float seed = float(iid), h = jfHash(seed), v = float(vid / 2) / float(steps);
    float turn = (seed + 0.7f * (h - 0.5f)) / fringe.x, phi = turn * jfTau;
    JFWall w = jfWall(margin.inner, phi, 1, b);
    float2 around = float2(cos(phi), sin(phi));
    float reach = fringe.y * (0.62f + 0.55f * jfHash(seed + 9));
    float3 root = float3(b.center.xy, 0) + jfTurn(w.p, b) * b.center.w;
    // Leaves along the wall, trails behind the margin's own motion, then hangs.
    float2 wall = float2(-margin.outer.w, margin.outer.z);
    float3 start = jfTurn(float3(around.x * wall.x, wall.y, around.y * wall.x), b);
    float3 lag = jfTurn(float3(around.x, 0, around.y), b) * b.optics.w - jfTurn(float3(b.sway.x, 0, b.sway.y), b) * 1.6f;
    float wave = sin(f.target.w * 0.9f + phi * 3 + v * 4 + h * 2) * 0.16f + sin(f.target.w * 0.5f + h * 40) * 0.10f;
    float3 hang = normalize(start * 0.55f + lag + float3(0, 0.55f, 0) + jfTurn(float3(-around.y, 0, around.x), b) * wave);
    JFCurve c;
    float length_ = reach * b.center.w;
    c.p = root + (start * (v - 0.5f * v * v) + hang * 0.5f * v * v) * length_ * 1.5f;
    c.d = (start * (1 - v) + hang * v) * length_;
    JFThread out = jfThread(c, fringe.z * b.center.w * (1 - 0.75f * v), vid & 1, f, b);
    out.along = v * 0.8f; out.turn = turn; out.seed = h; out.beads = 0;
    out.light *= fringe.w * (0.6f + 0.4f * h);
    return out;
}

// MARK: Mouth arms

struct JFSheet {
    float4 position [[position]];
    float3 normal;
    float3 place;
    float2 uv;               // across -1 to 1, along 0 to 1
    float seed [[flat]];
    float turn [[flat]];
};

/// Offset from an arm's midline: a trough whose lips are too long for it, so they ruffle.
static float3 jfRuffle(float u, float v, float seed, float time, float width, float frill, float3 n, float3 m, float3 t) {
    float a = abs(u), lip = a * sqrt(a), hand = u < 0 ? 1.7f : 0.0f;
    float w1 = v * 47 + seed * 5 + hand - time * 0.55f, w2 = v * 112 - seed * 3 + hand * 2 - time * 0.8f + u * 1.5f;
    float swell = sin(w1 + sin(v * 23 + seed) * 0.8f), curl = cos(w1 * 1.02f + 0.7f), fine = sin(w2);
    float fold = 0.35f + 0.25f * sin(v * 11 + seed * 2 + time * 0.2f);
    float3 p = n * u * (1 - 0.30f * lip * (1 + swell)) + m * (a * fold + lip * frill * (swell * 0.95f + fine * 0.24f));
    return (p + t * lip * frill * (curl * 0.60f + fine * 0.12f)) * width;
}

vertex JFSheet jellyfishArmVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant JFFrame &f [[buffer(0)]], constant JFBody &b [[buffer(1)]],
                                  const device float4 *nodes [[buffer(2)]], const device JFStrand *strands [[buffer(3)]],
                                  constant uint &steps [[buffer(4)]]) {
    JFStrand s = strands[iid];
    uint count = uint(s.path.y);
    float v = float(vid / jfArmColumns) / float(steps), u = float(vid % jfArmColumns) / float(jfArmColumns - 1) * 2 - 1;
    JFCurve c = jfCurve(nodes, uint(s.path.x), count, v * float(count - 1));
    float3 t = normalize(c.d + 1e-6f);
    float phi = s.look.x * jfTau;
    float3 out_ = jfTurn(float3(cos(phi), 0, sin(phi)), b);
    float3 n0 = normalize(out_ - t * dot(out_, t) + 1e-4f), m0 = cross(t, n0);
    float twist = s.path.w + v * 5.5f + 0.45f * sin(f.target.w * 0.23f + s.path.w + v * 5);
    float3 n = n0 * cos(twist) + m0 * sin(twist), m = cross(t, n);
    float width = s.path.z * smoothstep(-0.10f, 0.16f, v) * (0.12f + 0.88f * pow(1 - v, 0.72f));
    float frill = s.look.y * smoothstep(0.0f, 0.12f, v);
    float3 p = jfRuffle(u, v, s.path.w, f.target.w, width, frill, n, m, t);
    float du = 0.06f, dv = 0.004f, span = length(c.d) * float(count - 1);
    float3 pu = jfRuffle(u + du, v, s.path.w, f.target.w, width, frill, n, m, t) - p;
    float3 pv = jfRuffle(u, v + dv, s.path.w, f.target.w, width, frill, n, m, t) - p + t * span * dv;
    JFSheet out;
    float3 world = c.p + p;
    out.position = jfClip(jfScreen(world, b), f);
    out.normal = normalize(cross(pu, pv) + 1e-7f);
    out.place = (world - float3(b.center.xy, 0)) / b.center.w;
    out.uv = float2(u, v);
    out.seed = s.path.w; out.turn = s.look.x;
    return out;
}

fragment half4 jellyfishArm(JFSheet in [[stage_in]], constant JFFrame &f [[buffer(0)]], constant JFBody &b [[buffer(1)]]) {
    float3 n = normalize(in.normal);
    float a = abs(in.uv.x), v = in.uv.y;
    float blur = 1 + b.optics.x * 0.6f;
    // A lacy hem, and a fold's outline that fades within a pixel.
    float lace = 0.93f - 0.07f * sin(v * 420 + in.seed * 9) * smoothstep(0.006f, 0.0015f, fwidth(v));
    float hem = saturate((lace - a) / max(fwidth(a) * blur * 1.3f, 1e-4f)), turned = n.z * n.z;
    hem *= saturate(turned / max(fwidth(turned) * (0.9f + blur), 1e-5f));
    float path = 1.22f / (abs(n.z) + 0.22f);
    float fade = smoothstep(1.0f, 0.62f, v) * smoothstep(-0.02f, 0.05f, v);
    float strands = 0.5f + 0.5f * sin(a * 34 + sin(v * 60 + in.seed) * 0.8f);
    float rib = smoothstep(0.22f, 0.02f, a);
    float thin = (0.045f + 0.05f * strands * (1 - a) + 0.10f * rib + 0.10f * smoothstep(0.62f, 0.92f, a)) * path * mix(1.0f, sqrt(path), 0.6f);
    if (f.look.y > 0.5f) {
        float3 wash = (1 - mix(b.gel.rgb, b.pigment.rgb, 0.5f)) * thin * 1.5f;
        return half4(half3(wash * hem * fade * b.optics.y), 0);
    }
    float sunward = dot(n, jfSun);
    float light = 0.30f + 0.42f * abs(sunward) + 0.24f * saturate(0.5f - 0.5f * n.y * sign(n.z));
    float3 tint = mix(b.gel.rgb, b.pigment.rgb, saturate(0.30f + 0.45f * v + 0.25f * a));
    float3 glow = jfInnerLight(in.place, b);
    float coverage = 1 - exp(-thin * 1.35f);
    float3 color = tint * (light * 0.95f + glow * 1.2f) * coverage;
    // Hems catch the light the way chiffon does.
    color += mix(tint, float3(1), 0.45f) * smoothstep(0.70f, 0.95f, a) * (0.05f + 0.16f * light) * min(path, 3.0f) * 0.34f;
    if (b.flash.x >= 0) color += b.spark.rgb * jfWave(v * 0.8f, in.turn, b) * (0.12f + 0.88f * a * a) * min(path, 3.0f) * 0.16f;
    float seen = hem * fade * b.optics.y;
    return half4(half3(color * seen), half(coverage * seen));
}

// MARK: Marine snow

struct JFFleck {
    float4 position [[position]];
    float2 uv;
    float2 home [[flat]];    // where it sits in the glow
    half3 color [[flat]];
    half lit [[flat]];
    float sharp [[flat]];
};

static float2 jfCorner(uint vid) { return float2(vid & 1 ? 1 : -1, vid & 2 ? 1 : -1); }

/// Flecks hang still in the water while the animal swims past, lit by whatever glows nearby.
vertex JFFleck jellyfishSnowVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                   constant JFFrame &f [[buffer(0)]], constant JFBody &b [[buffer(1)]],
                                   constant float4 &area [[buffer(2)]]) {
    float seed = float(iid) + fract(b.down.w * 7.31f) * 53;   // small, or the hash runs out of digits
    float3 h = float3(jfHash(seed), jfHash(seed + 0.37f), jfHash(seed + 0.71f));
    float box = b.center.w * 7.2f, z = h.z * 2 - 1, parallax = 1 + z * 0.28f;
    float time = f.target.w;
    float2 home = h.xy * box + float2(sin(time * 0.11f + seed) * 5 + time * 0.6f, time * (1.4f + 1.6f * h.x) + cos(time * 0.13f + seed * 2) * 4);
    float2 rel = home - b.center.xy * parallax;
    rel -= floor(rel / box + 0.5f) * box;
    float edge = 1 - smoothstep(0.30f, 0.49f, length(rel) / box);
    float2 p = b.center.xy + rel;
    // Gone before the drawn area ends, so none is cut in half.
    float2 inside = min(p - area.xy, area.xy + area.zw - p);
    edge *= smoothstep(3.0f, 16.0f, min(inside.x, inside.y));
    float size = (0.45f + 0.95f * h.y * h.y) * (1 + max(z, 0.0f) * 2.4f), blur = max(z - 0.35f, 0.0f);
    JFFleck out;
    float2 uv = jfCorner(vid);
    float pixels = max(size * f.target.z, 0.9f);
    out.position = jfClip(p + uv * (pixels + 1) / f.target.z, f);
    out.uv = uv * (pixels + 1) / pixels;
    out.sharp = mix(4.5f, 1.6f, saturate(blur * 2));
    out.home = (p - f.glow.xy) / f.glow.zw;
    float twinkle = 0.65f + 0.35f * sin(time * (0.4f + h.x) + seed);
    float dim = edge * twinkle * b.optics.y * (1 - 0.72f * saturate(blur * 2)) * min(size * f.target.z / pixels, 1.0f);
    out.color = f.look.y > 0.5f ? half3((1 - b.gel.rgb) * 0.16f * dim)
                                : half3(b.gel.rgb * 0.085f * dim);
    out.lit = f.look.y > 0.5f ? 0 : half(2.6f * dim);
    return out;
}

/// The glow is looked up here: a vertex lookup would hold the whole pass until the glow is done.
fragment half4 jellyfishSnow(JFFleck in [[stage_in]], texture2d<half> glow [[texture(0)]]) {
    float r = dot(in.uv, in.uv);
    half3 color = in.color + glow.sample(jfLinear, in.home).rgb * in.lit;
    return half4(color * half(exp(-r * in.sharp) * smoothstep(1.0f, 0.75f, r)), 0);
}

// MARK: Glow
//
// Three small steps: a quarter-size copy, a haze gathered from it in one round
// kernel, and a map of haze and halo smooth enough for the frame to look up once.

/// Only what shines keeps its full light.
static float3 jfShine(float3 c) {
    float l = max3(c.r, c.g, c.b);
    return c * (0.22f + 1.1f * l / (l + 0.45f));
}

kernel void jellyfishGlowGather(texture2d<half> source [[texture(0)]], texture2d<half, access::write> out [[texture(1)]],
                                uint2 id [[thread_position_in_grid]]) {
    float2 texel = 1.0f / float2(source.get_width(), source.get_height()), centre = float2(id) * 4 + 2;
    float3 sum = 0;
    // Bilinear taps two apart see every pixel, so a small lamp never flickers.
    for (int y = 0; y < 4; ++y) for (int x = 0; x < 4; ++x) {
        float weight = (x == 1 || x == 2 ? 3 : 1) * (y == 1 || y == 2 ? 3 : 1);
        sum += jfShine(float3(source.sample(jfLinear, (centre + float2(x, y) * 2 - 3) * texel).rgb)) * weight;
    }
    out.write(half4(half3(sum / 64), 1), id);
}

kernel void jellyfishGlowHaze(texture2d<half> source [[texture(0)]], texture2d<half, access::write> out [[texture(1)]],
                              uint2 id [[thread_position_in_grid]]) {
    float3 sum = 0;
    float total = 0;
    for (int y = -7; y <= 7; ++y) for (int x = -7; x <= 7; ++x) {
        float r2 = float(x * x + y * y);
        if (r2 > 53) continue;
        // Falls the way light does in water: steep at first, then a long faint tail.
        float weight = (exp(-r2 * 0.42f) + 0.17f * exp(-r2 * 0.075f)) * (1 - r2 / 56);
        total += weight;
        int2 at = int2(id) + int2(x, y);
        if (all(at >= 0) && at.x < int(source.get_width()) && at.y < int(source.get_height())) sum += float3(source.read(uint2(at)).rgb) * weight;
    }
    out.write(half4(half3(sum / total), 1), id);
}

/// Bicubic from four bilinear taps, so the coarse haze shows no grid.
static float3 jfGlow(texture2d<half> glow, float2 uv) {
    float2 size = float2(glow.get_width(), glow.get_height()), p = uv * size - 0.5f, i = floor(p), f = p - i;
    float2 a = (1 - f) * (1 - f) * (1 - f) / 6, b = 2.0f / 3 - f * f * (1 - 0.5f * f), d = f * f * f / 6, c = 1 - a - b - d;
    float2 low = a + b, high = c + d, near = (i - 0.5f + b / low) / size, far = (i + 1.5f + d / high) / size;
    half3 top = glow.sample(jfLinear, near).rgb * half(low.x) + glow.sample(jfLinear, float2(far.x, near.y)).rgb * half(high.x);
    half3 bottom = glow.sample(jfLinear, float2(near.x, far.y)).rgb * half(low.x) + glow.sample(jfLinear, far).rgb * half(high.x);
    return float3(top * half(low.y) + bottom * half(high.y));
}

kernel void jellyfishGlowMap(texture2d<half> source [[texture(0)]], texture2d<half> haze [[texture(1)]],
                             texture2d<half, access::write> out [[texture(2)]], uint2 id [[thread_position_in_grid]]) {
    float2 texel = 1.0f / float2(out.get_width(), out.get_height()), uv = (float2(id) + 0.5f) * texel;
    float3 halo = 0;
    for (int y = -1; y <= 1; ++y) for (int x = -1; x <= 1; ++x)
        halo += jfShine(float3(source.sample(jfLinear, uv + float2(x, y) * 1.6f * texel).rgb)) * (x == 0 ? 2 : 1) * (y == 0 ? 2 : 1);
    out.write(half4(half3(halo / 16 * 0.55f + jfGlow(haze, uv) * 1.5f), 1), id);
}

// MARK: Finish

struct JFScreenPoint { float4 position [[position]]; float2 uv; };   // uv in the glow

/// One rectangle per animal; pixels under none of them stay clear.
vertex JFScreenPoint jellyfishFinishVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant JFFrame &f [[buffer(0)]],
                                           const device float4 *areas [[buffer(1)]]) {
    float2 p = areas[iid].xy + areas[iid].zw * (jfCorner(vid) * 0.5f + 0.5f);
    return {jfClip(p, f), (p - f.glow.xy) / f.glow.zw};
}

/// Adds the glow and encodes once.
static half4 jfFinish(half4 tissue, JFScreenPoint in, constant JFFrame &f, texture2d<half> glow) {
    half3 light = tissue.rgb;
    if (f.look.z > 0) light += max(glow.sample(jfLinear, in.uv).rgb - 0.0016h, 0.0h) * half(f.look.z);
    // Most of the area is open water.
    if (max3(light.r, light.g, light.b) <= 0) return 0;
    // Screen-locked noise under one step hides banding and leaves empty pixels empty.
    half opacity = half(f.look.x);
    float noise = fract(52.9829189f * fract(dot(in.position.xy, float2(0.06711056f, 0.00583715f))));
    if (f.look.y > 0.5f) {
        half3 dark = 1 - exp(-light);
        dark *= opacity * (1 + (1 - opacity) * 0.8h * max3(dark.r, dark.g, dark.b));
        return half4(half3(1 - floor(float3(dark) * 255 + noise) / 255), 1);
    }
    half3 c = 1 - exp(-light * 1.25h);
    // The sRGB curve from square roots, within a fraction of a step.
    half3 r2 = sqrt(c), r4 = sqrt(r2), r8 = sqrt(r4);
    c = max(0.6620027h * r2 + 0.6841221h * r4 - 0.3235836h * r8 - 0.0225412h * c, 0.0h);
    // Turned down, the washes fade before the fine bright work does.
    c *= opacity * (1 + (1 - opacity) * 1.1h * max3(c.r, c.g, c.b));
    c = half3(floor(float3(c) * 255 + noise) / 255);
    return half4(c, max3(c.r, c.g, c.b));
}

struct JFFinished { half4 color [[color(1)]]; };

/// Reads the tissue straight out of tile memory.
fragment JFFinished jellyfishFinish(JFScreenPoint in [[stage_in]], half4 tissue [[color(0)]], constant JFFrame &f [[buffer(0)]],
                                    texture2d<half> glow [[texture(0)]]) {
    return {jfFinish(tissue, in, f, glow)};
}

/// The same from a stored picture, where tile memory can't be read: the simulator, and Macs without an Apple GPU.
fragment half4 jellyfishFinishStored(JFScreenPoint in [[stage_in]], constant JFFrame &f [[buffer(0)]],
                                     texture2d<half> glow [[texture(0)]], texture2d<half> tissue [[texture(1)]]) {
    return jfFinish(tissue.read(uint2(in.position.xy)), in, f, glow);
}
