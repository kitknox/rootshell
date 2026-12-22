//
//  HardwareKeyModel.metal
//  rootshell
//
//  Raymarched security keys at their real proportions, USB-C and USB-A: the
//  18 x 45 mm keychain body with a recessed spun-gold touch contact, and the
//  12 mm Nanos, which are little more than the plug and are touched on a gold
//  bar or tab. A rootshell fob stands in for any other key. Lit by fixed studio
//  lights, so turning the key is what moves the highlights.
//

#include <metal_stdlib>
using namespace metal;

namespace hardwarekey {

// One unit is 10 mm. x runs toward the connector, y across, z out of the face.
constant float3 bodyHalf = float3(1.65, 0.9, 0.185);
constant float discX = 0.2;
constant float discRadius = 0.49;
constant float holeX = -1.14;
constant float holeRadius = 0.235;
constant float3 gold = float3(1.0, 0.61, 0.15);

enum Material { plastic, contact, eyelet, steel, socket, pad, casing, panel, hashMark };

/// Raw values of SecurityKeyShape.
enum Shape { keychainC, keychainA, nanoC, nanoA, generic };

struct Bounds { float3 lo, hi; };

static Bounds boundsOf(int shape) {
    switch (shape) {
    case nanoC: return { float3(-0.52, -0.62, -0.36), float3(0.52, 0.62, 0.36) };
    case nanoA: return { float3(-0.67, -0.61, -0.15), float3(0.66, 0.61, 0.15) };
    case generic: return { float3(-1.0, -0.92, -0.21), float3(1.62, 0.92, 0.24) };
    default: return { float3(-1.67, -0.92, -0.2), float3(2.84, 0.92, 0.2) };
    }
}

static float roundRect(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

/// Pull a 2D outline into a slab with rounded edges.
static float extrude(float outline, float z, float h, float r) {
    float2 w = float2(outline, abs(z) - h) + r;
    return min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - r;
}

static float smoothMin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}

static float smoothMax(float a, float b, float k) { return -smoothMin(-a, -b, k); }

static float box(float3 p, float3 b, float r) {
    float3 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0) - r;
}

/// A hollow USB-C plug from x = `from` to x = `tip`, open at the tip.
static void plugC(float3 p, float from, float tip, thread float &d, thread int &mat) {
    float middle = (from + tip) * 0.5, reach = (tip - from) * 0.5;
    float shell2D = roundRect(p.yz, float2(0.417, 0.128), 0.12);
    float along = abs(p.x - middle) - reach;
    float shell = max(max(shell2D, along), -max(shell2D + 0.03, tip - 0.52 - p.x));
    if (shell < d) { d = shell - 0.004; mat = steel; }
    float tongue = max(roundRect(p.yz, float2(0.33, 0.035), 0.02), abs(p.x - middle + 0.02) - reach + 0.04);
    if (tongue < d) { d = tongue; mat = socket; }
}

/// The four contacts of a USB-A tongue whose pads start at x = `from`.
static bool onPadsA(float2 p, float from, float reach) {
    float y = abs(p.y), x = p.x - from;
    bool inner = y > 0.018 && y < 0.205 && x < reach - 0.11;
    bool outer = y > 0.245 && y < 0.535 && x < reach;
    return x > 0.0 && (inner || outer);
}

static float mapNanoC(float3 p, thread int &mat) {
    // Rounded at the outer end, cut square where it meets the port.
    float d = smoothMax(box(p - float3(-0.2, 0, 0), float3(0.305, 0.6, 0.325), 0.12), p.x + 0.175, 0.03);
    mat = plastic;
    float bar = box(p - float3(-0.335, 0, 0), float3(0.026, 0.14, 0.348), 0.008);
    if (bar < d) { d = bar; mat = eyelet; }
    plugC(p, -0.18, 0.505, d, mat);
    return d;
}

static float mapNanoA(float3 p, thread int &mat) {
    float d = extrude(roundRect(p.xy - float2(0.08, 0), float2(0.57, 0.6), 0.07), p.z, 0.105, 0.02);
    d = min(d, box(p - float3(-0.358, 0, 0), float3(0.133, 0.6, 0.14), 0.025));
    mat = plastic;
    // The tab left showing in the port, with its slot.
    float tab = max(length(p.xy - float2(0.345, 0)) - 1.0, max(abs(p.y) - 0.55, p.x + 0.4));
    tab = max(tab, -roundRect(p.xy - float2(-0.565, 0), float2(0.045, 0.12), 0.044));
    tab = extrude(tab, p.z, 0.045, 0.012);
    if (tab < d) { d = tab; mat = eyelet; }
    return d;
}

/// The hash from the app icon, upright and leaning a little.
static float hash2D(float2 p) {
    float2 lean = float2(abs(p.x - p.y * 0.13) - 0.18, p.y);
    float2 across = float2(p.x, abs(p.y) - 0.19);
    return min(roundRect(lean, float2(0.072, 0.5), 0.05), roundRect(across, float2(0.42, 0.072), 0.05));
}

static float mapGeneric(float3 p, thread int &mat) {
    float d = extrude(roundRect(p.xy, float2(0.98, 0.9), 0.36), p.z, 0.19, 0.08);
    float face = roundRect(p.xy, float2(0.77, 0.69), 0.22);
    d = smoothMax(d, -max(face, 0.15 - p.z), 0.03);
    // The floor of the recess is the panel.
    mat = face < 0.0 && p.z > 0.1 ? panel : casing;
    float mark = extrude(hash2D(p.xy), p.z - 0.15, 0.055, 0.03);
    if (mark < d) { d = mark; mat = hashMark; }
    plugC(p, 0.9, 1.6, d, mat);
    return d;
}

static float map(float3 p, int shape, thread int &mat) {
    if (shape == generic) return mapGeneric(p, mat);
    if (shape == nanoC) return mapNanoC(p, mat);
    if (shape == nanoA) return mapNanoA(p, mat);
    float hole = length(p.xy - float2(holeX, 0));
    float disc = length(p.xy - float2(discX, 0));
    float az = abs(p.z);

    float outline = roundRect(p.xy, bodyHalf.xy, 0.13);
    // The USB-C neck shares the body's outline, filleted where they meet.
    if (shape == keychainC) outline = smoothMin(outline, roundRect(p.xy - float2(1.7, 0), float2(0.45, 0.495), 0.06), 0.16);
    float d = extrude(outline, p.z, bodyHalf.z, 0.055);
    // Soft dishes around the hole (both faces) and the contact (front only).
    d = smoothMax(d, -(length(float2(max(hole - 0.2, 0.0), az - 0.27)) - 0.16), 0.05);
    d = smoothMax(d, -max(disc - discRadius - 0.035, 0.135 - p.z), 0.05);
    d = max(d, holeRadius - hole);
    mat = plastic;

    // Sits just under the face, with a softened rim.
    float2 cd = float2(disc - discRadius, abs(p.z - 0.09) - 0.06) + 0.02;
    float pad = min(max(cd.x, cd.y), 0.0) + length(max(cd, 0.0)) - 0.02;
    if (pad < d) { d = pad; mat = contact; }

    float2 ring = float2(abs(hole - holeRadius) - 0.022, az - 0.125);
    float rim = length(max(ring, 0.0)) + min(max(ring.x, ring.y), 0.0) - 0.012;
    if (rim < d) { d = rim; mat = eyelet; }

    if (shape == keychainC) {
        plugC(p, 2.02, 2.82, d, mat);
    } else {
        float blade = extrude(roundRect(p.xy - float2(2.1, 0), float2(0.72, 0.6), 0.06), p.z, 0.105, 0.02);
        if (blade < d) { d = blade; mat = plastic; }
    }
    return d;
}

static float3 normalAt(float3 p, int shape) {
    const float h = 0.0015;
    const float2 k = float2(1, -1);
    int m;
    return normalize(k.xyy * map(p + k.xyy * h, shape, m) + k.yyx * map(p + k.yyx * h, shape, m) +
                     k.yxy * map(p + k.yxy * h, shape, m) + k.xxx * map(p + k.xxx * h, shape, m));
}

static float occlusion(float3 p, float3 n, int shape) {
    float occ = 0.0, w = 1.0;
    int m;
    for (int i = 1; i <= 4; i++) {
        float h = 0.035 * float(i);
        occ += (h - map(p + n * h, shape, m)) * w;
        w *= 0.65;
    }
    return clamp(1.0 - 3.0 * occ, 0.0, 1.0);
}

/// A rectangular studio light seen in direction r, its edges blurred by roughness.
static float softbox(float3 r, float3 dir, float2 size, float blur) {
    float facing = dot(r, dir);
    if (facing <= 0.02) return 0.0;
    float3 u = normalize(cross(float3(0, 1, 0), dir));
    float3 v = cross(dir, u);
    float2 q = abs(float2(dot(r, u), dot(r, v)) / facing) - size;
    float2 e = 1.0 - smoothstep(-blur, blur, q);
    // Brighter at the middle of the panel, so a flat face never goes flat white.
    float2 fall = float2(dot(r, u), dot(r, v)) / facing / (size + blur);
    return e.x * e.y * exp(-0.9 * dot(fall, fall));
}

constant float3 keyLight = float3(-0.342, 0.684, 0.644);
constant float3 fillLight = float3(0.780, 0.260, 0.569);
constant float3 rimLight = float3(-0.555, -0.740, 0.380);

static float3 studio(float3 r, float rough, float lightScheme) {
    float blur = 0.05 + rough * 0.9;
    float3 c = mix(float3(0.035, 0.037, 0.045), float3(0.20, 0.21, 0.235), smoothstep(-0.7, 0.9, r.y));
    c *= mix(1.0, 1.5, lightScheme);
    c += softbox(r, keyLight, float2(0.75, 0.28), blur) * float3(1.0, 0.98, 0.95) * 1.9;
    c += softbox(r, fillLight, float2(0.14, 0.7), blur) * float3(0.86, 0.93, 1.0) * 1.5;
    c += softbox(r, rimLight, float2(0.9, 0.10), blur) * float3(0.95, 0.97, 1.0) * 0.8;
    return c;
}

/// Spun metal: grooves run round the disc, so a light smears into a pair of
/// radial wedges that swing as the key turns. Each channel is a hair out of
/// step, which leaves a faint spectral fringe on the wedge edges.
static float3 spun(float3 n, float3 v, float3 l, float3 tangent, float3 radial) {
    float3 h = normalize(l + v);
    float nh = max(dot(n, h), 1e-3);
    float3 across = (dot(h, tangent) + float3(-0.012, 0.0, 0.012)) / 0.085;
    float along = dot(h, radial) / 0.42;
    return exp(-(across * across + along * along) / (nh * nh)) * max(dot(n, l), 0.0);
}

/// Contactless arcs, etched in the contact.
static float arcs(float2 p) {
    p += float2(0.17, 0.0);
    float r = length(p);
    float band = abs(fract((r - 0.03) / 0.11) - 0.5) * 0.11;
    float line = 1.0 - smoothstep(0.014, 0.024, band);
    return line * step(0.05, r) * step(r, 0.36) * smoothstep(0.90, 0.86, abs(atan2(p.y, p.x)));
}

static float hash(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

static float3 encode(float3 c) {
    // Filmic shoulder: highlights roll off instead of clipping flat.
    c = c * (2.51 * c + 0.03) / (c * (2.43 * c + 0.59) + 0.14);
    return pow(clamp(c, 0.0, 1.0), 1.0 / 2.2);
}

/// Premultiplied color of one ray.
static float4 trace(float3 ro, float3 rd, float3x3 toWorld, int shape, float lightScheme) {
    // Slab test against the key's box, so empty pixels cost nothing.
    Bounds bounds = boundsOf(shape);
    float3 a = (bounds.lo - ro) / rd, b = (bounds.hi - ro) / rd;
    float3 near3 = min(a, b), far3 = max(a, b);
    float t = max(near3.x, max(near3.y, near3.z));
    float end = min(far3.x, min(far3.y, far3.z));
    if (t > end) return 0.0;

    int mat = plastic;
    bool hit = false;
    for (int i = 0; i < 72 && t < end; i++) {
        float d = map(ro + rd * t, shape, mat);
        if (d < 0.0012) { hit = true; break; }
        t += d * 0.9;
    }
    if (!hit) return 0.0;

    float3 p = ro + rd * t;
    float3 n = normalAt(p, shape);
    float ao = occlusion(p, n, shape);
    // Lights stay put in the room; the key turns under them.
    float3 wn = toWorld * n, wv = -(toWorld * rd);
    float3 r = reflect(-wv, wn);
    float nv = max(dot(wn, wv), 0.0);
    float schlick = pow(1.0 - nv, 5.0);

    if (mat == plastic && n.z > 0.9) {
        if (shape == keychainA && onPadsA(p.xy, 1.8, 0.95)) mat = pad;
        if (shape == nanoA && onPadsA(p.xy, -0.215, 0.79)) mat = pad;
    }

    float3 c;
    if (mat == plastic) {
        // Fine molded grain breaks up the sheen without reading as noise.
        float grain = hash(floor(p.xy * 90.0)) - 0.5;
        float sheen = 0.020 + 0.30 * schlick;
        c = float3(0.007, 0.007, 0.008) * (0.6 + 0.8 * max(dot(wn, keyLight), 0.0));
        c += studio(r, 0.42, lightScheme) * sheen * (1.0 + 0.22 * grain);
    } else if (mat == contact) {
        float2 q = p.xy - float2(discX, 0);
        float radius = length(q);
        float3 radial = float3(q / max(radius, 1e-3), 0);
        float3 tangent = toWorld * float3(-radial.y, radial.x, 0);
        float3 wr = toWorld * radial;
        float flat3 = smoothstep(0.9, 0.99, n.z);
        float grooves = 1.0 + 0.05 * (hash(float2(floor(radius * 130.0), 3.0)) - 0.5) * flat3;
        c = gold * studio(r, 0.38, lightScheme) * 0.24 * grooves + gold * 0.15;
        c += flat3 * grooves * mix(gold, float3(1.0), 0.13) *
             (spun(wn, wv, keyLight, tangent, wr) * 0.72 + spun(wn, wv, fillLight, tangent, wr) * 0.65);
        c += (1.0 - flat3) * gold * studio(r, 0.12, lightScheme) * 0.5;
        c = mix(c, c * float3(0.30, 0.26, 0.22), arcs(q) * flat3);
    } else if (mat == eyelet) {
        c = gold * (studio(r, 0.14, lightScheme) * 0.6 + 0.10);
    } else if (mat == pad) {
        c = gold * (studio(r, 0.3, lightScheme) * 0.55 + 0.20);
    } else if (mat == casing) {
        c = float3(0.075, 0.075, 0.092) * (0.6 + 0.9 * max(dot(wn, keyLight), 0.0));
        c += studio(r, 0.34, lightScheme) * (0.06 + 0.4 * schlick);
    } else if (mat == panel) {
        float3 sky = mix(float3(0.018, 0.062, 0.16), float3(0.045, 0.20, 0.56), smoothstep(-0.65, 0.65, p.y));
        c = sky * (0.8 + 0.5 * max(dot(wn, keyLight), 0.0)) + studio(r, 0.3, lightScheme) * (0.02 + 0.3 * schlick);
    } else if (mat == hashMark) {
        c = float3(0.62, 0.70, 0.78) * (0.55 + 0.45 * max(dot(wn, keyLight), 0.0)) + studio(r, 0.22, lightScheme) * 0.22;
    } else if (mat == steel) {
        // Satin nickel: bright and slightly warm face on, falling off across the
        // face and dark round the rolled edges, with faint drawn lines.
        float3 metal = float3(0.92, 0.90, 0.87);
        float facing = smoothstep(0.35, 1.0, abs(n.z));
        float lines = 1.0 + 0.05 * (hash(float2(floor(p.y * 150.0), 7.0)) - 0.5);
        float satin = mix(0.07, 0.30 + 0.16 * p.y, facing) * lines;
        c = (metal + (1.0 - metal) * schlick) * (studio(r, 0.2, lightScheme) * 0.66 + satin);
        if (p.x > (shape == nanoC ? -0.01 : shape == generic ? 1.08 : 2.3) && dot(n.yz, p.yz) < 0.0) c *= 0.12;  // inside the shell
    } else {
        c = float3(0.015);
    }
    c *= mix(0.25, 1.0, ao);
    return float4(encode(c), 1.0);
}

} // namespace hardwarekey

/// - center: where the key's origin sits, in points. scale: points per 10 mm.
/// - turn: pitch, yaw and roll in radians; zero is flat to the viewer with the
///   connector to the right.
/// - shape: a SecurityKeyShape raw value.
[[ stitchable ]] half4 hardwareKeyModel(
    float2 position,
    half4 color,
    float2 center,
    float scale,
    float3 turn,
    float shape,
    float lightScheme,
    float pixel
) {
    using namespace hardwarekey;
    float3 s = sin(turn), k = cos(turn);
    float3x3 pitch = float3x3(float3(1, 0, 0), float3(0, k.x, s.x), float3(0, -s.x, k.x));
    float3x3 yaw = float3x3(float3(k.y, 0, -s.y), float3(0, 1, 0), float3(s.y, 0, k.y));
    float3x3 roll = float3x3(float3(k.z, s.z, 0), float3(-s.z, k.z, 0), float3(0, 0, 1));
    float3x3 toWorld = roll * yaw * pitch;
    float3x3 toKey = transpose(toWorld);

    const float distance = 13.0;
    float3 ro = toKey * float3(0, 0, distance);
    float4 sum = 0.0;
    for (int i = 0; i < 4; i++) {
        // Rotated grid, a quarter pixel each way.
        float2 o = i == 0 ? float2(-0.125, -0.375) : i == 1 ? float2(0.375, -0.125)
          : i == 2 ? float2(0.125, 0.375) : float2(-0.375, 0.125);
        float2 uv = (position + o * pixel - center) / scale;
        float3 rd = normalize(toKey * float3(uv.x, -uv.y, -distance));
        sum += trace(ro, rd, toWorld, int(shape), lightScheme);
    }
    return half4(sum * 0.25);
}
