//
//  KeyRepeatDesk.metal
//  rootshell
//
//  Settings → Key Repeat header: a raymarched desk seen from the chair. Two
//  hands rest on a keyboard in front of a screen; the fingers are posed on
//  the CPU and arrive here as joints, the keys arrive with how far each is
//  down and how brightly it is lit. The layer behind the effect is a sheet of
//  flat artwork the scene is textured from: the terminal for the screen, and
//  the keycap legends.
//
//  Desk space is in key units (19 mm): x across the board from its left
//  edge, y up from the desk, z away from the sitter from the board's near edge.
//

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

namespace keyrepeat {

// Materials.
constant float matDesk = 0.0;
constant float matMat = 1.0;
constant float matCase = 2.0;
constant float matCap = 3.0;
constant float matSkin = 4.0;
constant float matSleeve = 5.0;
constant float matScreen = 6.0;
constant float matBezel = 7.0;
constant float matStand = 8.0;
constant float matMug = 9.0;
constant float matCoffee = 10.0;
constant float matWall = 11.0;
constant float matMouse = 12.0;

constant int keyStride = 5;      // x, width, row from the near edge, travel, light
constant int handStride = 82;    // see KeyRepeatHandData
constant float boardWidth = 16.0;
constant float boardDepth = 5.0;

struct Scene {
    float time;
    float rig;           // 0 custom, 1 gamer, 2 low profile, 3 laptop, 4 retro
    bool night;
    // Board solid.
    float capHeight, taper, gap, travel, border, capRadius, plateBase, plateSlope, lip, dish;
    // The case's margin in front of the keys and behind them; a laptop's palm rest is the front one.
    float front, back;
    // Screen panel: bottom centre, size, tilt back in radians, and the part of it the terminal covers.
    float3 panelOrigin;
    float2 panelSize;
    float panelTilt;
    float2 terminalSize;
    // Colours, linear.
    float3 background, foreground, accent, wall, wood, caseColor, matColor, sleeve, mug;
    float backlight;     // how much the keys are lit from beneath, 0...1
    bool mouse;          // the card is wide enough to show a mouse beside the board
    float spectrum;      // 1 sweeps the lighting through the spectrum
};

// MARK: Helpers

static float2x2 rot(float a) {
    float c = cos(a), s = sin(a);
    return float2x2(float2(c, s), float2(-s, c));
}

static float smin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}

static float box(float3 p, float3 b) {
    float3 q = abs(p) - b;
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0);
}

static float roundBox(float3 p, float3 b, float r) { return box(p, b - r) - r; }

static float roundRect(float2 p, float2 b, float r) {
    float2 q = abs(p) - (b - r);
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

/// A capsule whose ends have different radii.
static float roundCone(float3 p, float3 a, float3 b, float r1, float r2) {
    float3 ba = b - a;
    float l2 = dot(ba, ba);
    float rr = r1 - r2;
    float a2 = l2 - rr * rr;
    float il2 = 1.0 / l2;
    float3 pa = p - a;
    float y = dot(pa, ba);
    float z = y - l2;
    float3 xv = pa * l2 - ba * y;
    float x2 = dot(xv, xv);
    float y2 = y * y * l2;
    float z2 = z * z * l2;
    float k = sign(rr) * rr * rr * x2;
    if (sign(z) * a2 * z2 > k) return sqrt(x2 + z2) * il2 - r2;
    if (sign(y) * a2 * y2 < k) return sqrt(x2 + y2) * il2 - r1;
    return (sqrt(x2 * a2 * il2) + y * rr) * il2 - r1;
}

static float hash1(float n) { return fract(sin(n) * 43758.5453); }

static float noise2(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float n = i.x + i.y * 57.0;
    return mix(mix(hash1(n), hash1(n + 1.0), f.x), mix(hash1(n + 57.0), hash1(n + 58.0), f.x), f.y);
}

static float3 toLinear(float3 c) { return pow(max(c, 0.0), 2.2); }
static float3 toEncoded(float3 c) { return pow(max(c, 0.0), 1.0 / 2.2); }

static float3 spectrumColor(float h) {
    float3 c = clamp(abs(fract(h + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
    return c * c;
}

// MARK: Board

static float plateY(float z, Scene s) { return s.plateBase + s.plateSlope * z; }

/// One keycap. `p.y` is height above the plate.
static float cap(float3 p, float x, float width, float row, float travel, Scene s) {
    float3 q = float3(p.x - (x + width * 0.5), p.y + s.travel * travel, p.z - (row + 0.5));
    float t = clamp(q.y / s.capHeight, 0.0, 1.0);
    float2 extent = float2(width * 0.5 - s.gap, 0.5 - s.gap) - s.taper * t;
    float side = roundRect(q.xz, extent, s.capRadius);
    // The top is dished across the cap, as sculpted caps are.
    float u = q.x / max(extent.x, 0.05);
    float top = s.capHeight + s.dish * (u * u - 0.6);
    float e = min(0.045, s.capHeight * 0.4);
    float2 d = float2(side + e, max(q.y - top, -q.y - 0.4) + e);
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - e;
}

/// The keyboard: case, plate, caps. Returns the distance and what was nearest.
static float board(float3 p, Scene s, device const float *keys, device const float *lookup, thread float &mat, thread float &key) {
    float3 centre = float3(boardWidth * 0.5, 0.0, boardDepth * 0.5);
    // The case runs further toward the sitter than away, when it has a palm rest.
    float2 caseCentre = float2(boardWidth * 0.5, boardDepth * 0.5 + (s.back - s.front) * 0.5);
    float2 reach = float2(boardWidth * 0.5 + s.border, boardDepth * 0.5 + (s.back + s.front) * 0.5);
    float tallest = plateY(boardDepth + s.back, s) + s.capHeight + 0.3;
    float bound = box(p - float3(caseCentre.x, tallest * 0.5, caseCentre.y), float3(reach.x + 0.1, tallest * 0.5, reach.y + 0.1));
    if (bound > 0.5) return bound;

    float above = p.y - plateY(p.z, s);
    // The case: a slab from the desk up to a lip around the keys, with a well cut for them.
    float outline = roundRect(p.xz - caseCentre, reach, s.rig == 3.0 ? 0.7 : 0.42);
    float e = 0.07;
    float2 dc = float2(outline + e, max(above - s.lip, -p.y) + e);
    float shell = length(max(dc, 0.0)) + min(max(dc.x, dc.y), 0.0) - e;
    float well = max(roundRect(p.xz - centre.xz, float2(boardWidth * 0.5 + 0.07, boardDepth * 0.5 + 0.07), 0.14), -above);
    float d = max(shell, -well);
    mat = matCase;
    key = -1.0;

    if (well < 0.6) {
        float3 q = float3(p.x, above, p.z);
        float row = clamp(floor(p.z), 0.0, boardDepth - 1.0);
        float column = clamp(floor(p.x * 4.0), 0.0, 63.0);
        // The cap under the point, the one beside it, and the one in the next row.
        int here = int(lookup[int(row) * 64 + int(column)]);
        float best = cap(q, keys[here * keyStride], keys[here * keyStride + 1], row, keys[here * keyStride + 3], s);
        float which = float(here);
        float within = p.x - keys[here * keyStride];
        int beside = within < keys[here * keyStride + 1] * 0.5 ? here - 1 : here + 1;
        if (beside >= 0 && keys[beside * keyStride + 2] == row) {
            float other = cap(q, keys[beside * keyStride], keys[beside * keyStride + 1], row, keys[beside * keyStride + 3], s);
            if (other < best) { best = other; which = float(beside); }
        }
        float nextRow = row + (fract(p.z) < 0.5 ? -1.0 : 1.0);
        if (nextRow >= 0.0 && nextRow < boardDepth) {
            int next = int(lookup[int(nextRow) * 64 + int(column)]);
            float other = cap(q, keys[next * keyStride], keys[next * keyStride + 1], nextRow, keys[next * keyStride + 3], s);
            if (other < best) { best = other; which = float(next); }
        }
        if (best < d) { d = best; mat = matCap; key = which; }
    }
    return d;
}

// MARK: Hands

/// Radii at a finger's four joints, knuckle to tip. Index to pinky.
static float4 fingerRadii(int finger) {
    if (finger == 0) return float4(0.38, 0.36, 0.32, 0.265);
    if (finger == 1) return float4(0.39, 0.37, 0.33, 0.275);
    if (finger == 2) return float4(0.365, 0.345, 0.31, 0.255);
    return float4(0.32, 0.305, 0.275, 0.23);
}

static float3 point(device const float *data, int at) { return float3(data[at], data[at + 1], data[at + 2]); }

static float segment(float3 p, float3 a, float3 b) {
    float3 pa = p - a, ba = b - a;
    return length(pa - ba * clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0));
}

/// One hand: a palm with its knuckles and tendons, four fingers, the thumb, and the wrist running off into a cuff.
static float hand(float3 p, device const float *data, int base, thread float &mat) {
    float3 wrist = point(data, base + 4);
    float3 forearm = point(data, base + 7);
    // Two volumes to stay out of when the point is nowhere near: the hand itself, and the arm behind it.
    float handBound = length(p - point(data, base)) - data[base + 3];
    float armBound = segment(p, wrist, forearm + (forearm - wrist) * 0.4) - 2.3;
    float bound = min(handBound, armBound);
    if (bound > 0.6) return bound;

    float d = 1e5;
    mat = matSkin;
    if (handBound < 0.6) {
        float3 k0 = point(data, base + 22), k1 = point(data, base + 34), k2 = point(data, base + 46), k3 = point(data, base + 58);
        // The hand's own frame: along it from the wrist, across the knuckles, and out of its back.
        float3 middle = (k0 + k1 + k2 + k3) * 0.25;
        float3 along = normalize(middle - wrist);
        float3 span = k3 - k0;
        float3 across = normalize(span - along * dot(span, along));
        float3 out = cross(across, along);
        if (out.y < 0.0) out = -out;
        float reach = length(middle - wrist);
        float3 rel = p - wrist;
        float3 q = float3(dot(rel, across), dot(rel, out), dot(rel, along));

        // The palm: a slab that widens from the wrist to the knuckle line, its back gently domed.
        float grow = clamp(q.z / reach, 0.0, 1.0);
        float halfWidth = mix(1.42, 0.5 * length(span) + 0.4, grow);
        float2 slab = float2(abs(q.x) - (halfWidth - 0.42), abs(q.z - reach * 0.5 + 0.2) - (reach * 0.5 - 0.1));
        float outline = length(max(slab, 0.0)) + min(max(slab.x, slab.y), 0.0) - 0.42;
        float crown = 0.2 - 0.05 * q.x * q.x;
        float2 body = float2(outline + 0.3, abs(q.y - (crown - 0.5)) - 0.5 + 0.3);
        float palm = length(max(body, 0.0)) + min(max(body.x, body.y), 0.0) - 0.3;

        float fingers = 1e5;
        for (int finger = 0; finger < 4; finger++) {
            int at = base + 22 + finger * 12;
            float3 j0 = point(data, at), j3 = point(data, at + 9);
            float4 r = fingerRadii(finger);
            // The knuckle, and the tendon running back from it under the skin.
            palm = smin(palm, length(p - (j0 + out * 0.02)) - r.x * 1.1, 0.3);
            palm = smin(palm, roundCone(p, wrist + (j0 - middle) * 0.45 - out * 0.1, j0 - out * 0.06, 0.2, 0.26), 0.42);
            // A finger the point is far from is only a distance.
            float away = segment(p, j0, j3) - 1.25;
            if (away > 0.5) { fingers = min(fingers, away); continue; }
            float3 j1 = point(data, at + 3), j2 = point(data, at + 6);
            float chain = roundCone(p, j0, j1, r.x, r.y * 0.97);
            chain = smin(chain, roundCone(p, j1, j2, r.y, r.z * 0.97), 0.06);
            chain = smin(chain, roundCone(p, j2, j3, r.z, r.w), 0.05);
            // Joints stand a little proud of the bones between them.
            chain = smin(chain, length(p - j1) - r.y * 0.94, 0.22);
            chain = smin(chain, length(p - j2) - r.z * 0.94, 0.18);
            fingers = min(fingers, chain);
        }
        d = smin(palm, fingers, 0.14);

        float3 t0 = point(data, base + 10), t1 = point(data, base + 13), t2 = point(data, base + 16), t3 = point(data, base + 19);
        // The ball of the thumb belongs to the palm; its two free bones stay their own shape.
        d = smin(d, roundCone(p, t0, t1, 0.5, 0.5), 0.45);
        // The web of skin between the thumb and the first finger.
        d = smin(d, roundCone(p, mix(t0, t1, 0.75) - out * 0.25, mix(wrist, k0, 0.72) - out * 0.3, 0.2, 0.26), 0.55);
        float thumb = roundCone(p, t1, t2, 0.5, 0.45);
        thumb = smin(thumb, roundCone(p, t2, t3, 0.45, 0.36), 0.1);
        thumb = smin(thumb, length(p - t1) - 0.52, 0.15);
        d = smin(d, thumb, 0.12);
    }

    if (armBound < 0.6 || handBound < 0.6) {
        // The wrist, then the forearm: wider than deep, as an arm is.
        float3 axis = normalize(forearm - wrist);
        float3 lateral = normalize(cross(axis, float3(0.0, 1.0, 0.0)));
        float3 rise = cross(lateral, axis);
        float3 arm = float3(dot(p - wrist, lateral), dot(p - wrist, rise) * 1.5, dot(p - wrist, axis));
        float length2 = length(forearm - wrist);
        float limb = roundCone(arm, float3(0.0, -0.15, -0.5), float3(0.0, -0.15, length2), 1.36, 1.6) / 1.5;
        d = smin(d, limb, 0.4);
        // A knitted cuff a little way up the arm.
        float cuff = roundCone(arm, float3(0.0, -0.15, 1.3), float3(0.0, -0.15, length2 + 2.0), 1.72, 1.95) / 1.5;
        if (cuff < d) { d = cuff; mat = matSleeve; }
    }
    return d;
}

// MARK: Screen and props

/// Into the screen panel's own frame: x across, y up the panel, z out of its back.
static float3 panelSpace(float3 p, Scene s) {
    float3 q = p - s.panelOrigin;
    q.yz = rot(-s.panelTilt) * q.yz;
    return q;
}

static float display(float3 p, Scene s, thread float &mat) {
    // Everything here stands behind the panel's bottom edge.
    float ahead = s.panelOrigin.z - 1.6 - p.z;
    mat = matBezel;
    if (ahead > 1.0) return ahead;
    float3 q = panelSpace(p, s);
    float panel = roundBox(q - float3(0.0, s.panelSize.y * 0.5, 0.0), float3(s.panelSize.x * 0.5, s.panelSize.y * 0.5, 0.16), 0.12);
    mat = matBezel;
    float d = panel;
    if (s.rig < 2.5) {
        // A neck behind the panel, down to a flat foot.
        float neck = roundBox(q - float3(0.0, 2.2, 0.75), float3(1.3, 2.6, 0.18), 0.1);
        float foot = roundBox(p - float3(s.panelOrigin.x, 0.09, s.panelOrigin.z + 1.5), float3(4.3, 0.09, 1.7), 0.08);
        float stand = min(neck, foot);
        if (stand < d) { d = stand; mat = matStand; }
    } else if (s.rig == 3.0) {
        // The hinge the lid turns on.
        float3 h = p - s.panelOrigin;
        float hinge = length(float2(h.y + 0.1, h.z)) - 0.3;
        hinge = max(hinge, abs(h.x) - s.panelSize.x * 0.36);
        if (hinge < d) { d = hinge; mat = matStand; }
    } else {
        // A tube in its shell, on the machine's own case.
        float shell = roundBox(q - float3(0.0, s.panelSize.y * 0.5, 3.3), float3(s.panelSize.x * 0.5 + 1.3, s.panelSize.y * 0.5 + 1.2, 3.4), 0.9);
        float unit = roundBox(p - float3(s.panelOrigin.x, s.panelOrigin.y * 0.5 - 0.1, s.panelOrigin.z + 3.4),
                              float3(s.panelSize.x * 0.5 + 2.6, s.panelOrigin.y * 0.5 - 0.1, 4.6), 0.25);
        float body = min(shell, unit);
        if (body < d) { d = body; mat = matStand; }
    }
    return d;
}

static float mug(float3 p, Scene s, thread float &mat) {
    float3 centre = float3(-4.3, 0.0, 4.6);
    float3 q = p - centre;
    float bound = length(q - float3(0.0, 1.5, 0.0)) - 2.6;
    if (bound > 0.4) return bound;
    float radial = length(q.xz);
    // A cup with a wall's thickness, hollowed from the top.
    float2 outer = float2(radial - 1.3, abs(q.y - 1.45) - 1.45);
    float body = min(max(outer.x, outer.y), 0.0) + length(max(outer, 0.0)) - 0.06;
    float hollow = max(radial - 1.12, 0.3 - q.y);
    float d = max(body, -hollow);
    float3 h = q - float3(-1.1, 1.5, 1.1);
    float3 hr = float3(h.x * 0.7071 - h.z * 0.7071, h.y, h.x * 0.7071 + h.z * 0.7071);
    float handle = length(float2(length(hr.xy) - 0.72, hr.z)) - 0.17;
    d = smin(d, max(handle, -(radial - 1.2)), 0.08);
    mat = matMug;
    float coffee = max(radial - 1.13, abs(q.y - 2.3) - 0.04);
    if (coffee < d) { d = coffee; mat = matCoffee; }
    return d;
}

/// A mouse beside the board, for the rigs that have one.
static float mouse(float3 p, Scene s, thread float &mat) {
    float3 q = p - float3(21.6, 0.0, 1.3);
    float bound = length(q - float3(0.0, 0.5, 0.0)) - 3.2;
    mat = matMouse;
    if (bound > 0.4) return bound;
    // A low dome, wider at the back where the palm sits; the retro one is a box.
    if (s.rig == 4.0) return roundBox(q - float3(0.0, 0.45, 0.0), float3(1.35, 0.45, 2.1), 0.2);
    float3 e = float3(q.x / (1.55 + 0.12 * clamp(-q.z, -1.0, 1.0)), (q.y - 0.05) / 1.05, q.z / 2.55);
    float body = (length(e) - 1.0) * 1.0;
    return max(body, -q.y);
}

static float deskMat(float3 p) {
    return roundBox(float3(p.x - 8.0, p.y - 0.035, p.z - 0.6), float3(10.4, 0.035, 5.6), 0.03);
}

// MARK: Scene

static float map(float3 p, Scene s, device const float *keys, device const float *lookup, device const float *hands,
                 thread float &mat, thread float &key) {
    float d = p.y;
    mat = matDesk;
    key = -1.0;
    float m, k;

    if (s.rig < 2.5) {
        float pad = deskMat(p);
        if (pad < d) { d = pad; mat = matMat; }
    }
    float b = board(p, s, keys, lookup, m, k);
    if (b < d) { d = b; mat = m; key = k; }
    for (int index = 0; index < 2; index++) {
        float h = hand(p, hands, index * handStride, m);
        if (h < d) { d = h; mat = m; key = -1.0; }
    }
    float screen = display(p, s, m);
    if (screen < d) { d = screen; mat = m; key = -1.0; }
    float cup = mug(p, s, m);
    if (cup < d) { d = cup; mat = m; key = -1.0; }
    if (s.mouse) {
        float pointer = mouse(p, s, m);
        if (pointer < d) { d = pointer; mat = m; key = -1.0; }
    }
    return d;
}

static float3 normalAt(float3 p, Scene s, device const float *keys, device const float *lookup, device const float *hands) {
    const float h = 0.004;
    const float2 k = float2(1, -1);
    float m, key;
    return normalize(k.xyy * map(p + k.xyy * h, s, keys, lookup, hands, m, key) + k.yyx * map(p + k.yyx * h, s, keys, lookup, hands, m, key) +
                     k.yxy * map(p + k.yxy * h, s, keys, lookup, hands, m, key) + k.xxx * map(p + k.xxx * h, s, keys, lookup, hands, m, key));
}

/// How much of a soft light reaches `ro` past one bone, with nothing to march: the answer is exact for a capsule.
static float boneShadow(float3 ro, float3 rd, float3 a, float3 b, float r, float k) {
    float3 ba = b - a, oa = ro - a;
    float oad = dot(oa, rd), dba = dot(rd, ba), baba = dot(ba, ba), oaba = dot(oa, ba);
    float2 th = float2(-oad * baba + dba * oaba, oaba - oad * dba) / max(baba - dba * dba, 1e-4);
    th.x = max(th.x, 0.0001);
    th.y = clamp(th.y, 0.0, 1.0);
    float d = length((a + ba * th.y) - (ro + rd * th.x)) - r;
    float sh = clamp(k * d / th.x + 0.5, 0.0, 1.0);
    return sh * sh * (3.0 - 2.0 * sh);
}

/// The lamp's shadow: the hands' bones, the mug, and the board's own edge. Marching a soft shadow through
/// hands this close to the eye leaves rings, and costs far more. `from` is the material being shaded.
static float lampShadow(float3 ro, float3 rd, Scene s, device const float *hands, float from) {
    float lit = 1.0;
    const float k = 2.6;
    for (int index = 0; index < 2; index++) {
        int base = index * handStride;
        float3 wrist = point(hands, base + 4), forearm = point(hands, base + 7);
        lit *= boneShadow(ro, rd, wrist - float3(0.0, 0.5, 0.0), forearm - float3(0.0, 0.5, 0.0), 0.6, k);
        // Skip a hand the light's ray never comes near.
        float3 oc = point(hands, base) - ro;
        float along = dot(oc, rd);
        float miss = length(oc - rd * along) - hands[base + 3];
        if (miss > 1.5 || along < -hands[base + 3]) continue;
        float3 middle = float3(0.0);
        for (int finger = 0; finger < 4; finger++) {
            int at = base + 22 + finger * 12;
            float3 j0 = point(hands, at), j1 = point(hands, at + 3), j2 = point(hands, at + 6), j3 = point(hands, at + 9);
            float4 r = fingerRadii(finger);
            lit *= boneShadow(ro, rd, j0, j1, r.x * 0.97, k);
            lit *= boneShadow(ro, rd, j1, j2, r.y * 0.97, k);
            lit *= boneShadow(ro, rd, j2, j3, r.z * 0.94, k);
            middle += j0 * 0.25;
        }
        // The palm as four bones under its back, and the thumb.
        for (int finger = 0; finger < 4; finger++) {
            float3 j0 = point(hands, base + 22 + finger * 12);
            lit *= boneShadow(ro, rd, wrist + (j0 - middle) * 0.55 - float3(0.0, 0.42, 0.0), j0 - float3(0.0, 0.3, 0.0), 0.3, k);
        }
        float3 t1 = point(hands, base + 13), t2 = point(hands, base + 16), t3 = point(hands, base + 19);
        lit *= boneShadow(ro, rd, point(hands, base + 10), t1, 0.36, k);
        lit *= boneShadow(ro, rd, t1, t2, 0.41, k);
        lit *= boneShadow(ro, rd, t2, t3, 0.35, k);
        if (lit < 0.01) return 0.0;
    }
    // The cup and the mouse shade the desk, not themselves.
    if (from != matMug && from != matCoffee) lit *= boneShadow(ro, rd, float3(-4.3, 0.6, 4.6), float3(-4.3, 2.3, 4.6), 1.3, k);
    if (s.mouse && from != matMouse) lit *= boneShadow(ro, rd, float3(21.6, 0.2, 0.3), float3(21.6, 0.2, 2.3), 1.0, k);
    return lit;
}

static float occlusion(float3 p, float3 n, Scene s, device const float *keys, device const float *lookup, device const float *hands) {
    float occ = 0.0, w = 1.0, m, key;
    for (int i = 1; i <= 4; i++) {
        float h = 0.09 * float(i);
        occ += (h - map(p + n * h, s, keys, lookup, hands, m, key)) * w;
        w *= 0.62;
    }
    return clamp(1.0 - 1.6 * occ, 0.0, 1.0);
}

static float3 dithered(float3 c, float2 position) {
    float2 q = floor(position * 3.0);
    float n = fract(sin(dot(q, float2(12.9898, 78.233))) * 43758.5453)
            + fract(sin(dot(q, float2(39.346, 11.135))) * 24634.6345) - 1.0;
    return c + n / 255.0;
}

static float3 softClip(float3 c) {
    float3 over = max(c - 0.8, 0.0);
    return min(c, 0.8) + 0.2 * (1.0 - exp(-over / 0.2));
}

} // namespace keyrepeat

/// - position: points, as SwiftUI passes them. size: the card.
/// - frame: (time, rig, 1 for a dark theme, 1 to sweep the lighting through the spectrum).
/// - eye, view: the camera; view is (yaw, pitch, focal length in points, 1 when the card is wide enough for the mouse).
/// - centre: where the camera's axis meets the card, in points.
/// - shape: (cap height, taper, gap, travel) then (border, cap radius, plate base, plate slope) then (lip, dish, backlight, unused).
/// - panel: (bottom centre xyz, tilt), then (width, height, terminal width, terminal height) in key units.
/// - art: where the terminal, the keycap faces and the legend mask sit in the layer, each (x, y, width, height) in points.
[[ stitchable ]] half4 keyRepeatDesk(
    float2 position,
    SwiftUI::Layer layer,
    float2 size,
    float4 frame,
    float3 eye,
    float4 view,
    float2 centre,
    float4 shapeA,
    float4 shapeB,
    float4 shapeC,
    float4 panelA,
    float4 panelB,
    float4 terminalArt,
    float4 capArt,
    float4 legendArt,
    half4 backgroundColor,
    half4 foregroundColor,
    half4 accentColor,
    half4 wallColor,
    half4 woodColor,
    half4 caseColor,
    half4 matColor,
    half4 sleeveColor,
    half4 mugColor,
    device const void *keyData, int keyCount,
    device const void *lookupData, int lookupCount,
    device const void *handData, int handCount
) {
    using namespace keyrepeat;
    device const float *keys = (device const float *)keyData;
    device const float *lookup = (device const float *)lookupData;
    device const float *hands = (device const float *)handData;

    Scene s;
    s.time = frame.x;
    s.rig = frame.y;
    s.night = frame.z > 0.5;
    s.spectrum = frame.w;
    s.capHeight = shapeA.x; s.taper = shapeA.y; s.gap = shapeA.z; s.travel = shapeA.w;
    s.border = shapeB.x; s.capRadius = shapeB.y; s.plateBase = shapeB.z; s.plateSlope = shapeB.w;
    s.lip = shapeC.x; s.dish = shapeC.y; s.backlight = shapeC.z;
    s.front = shapeC.w;
    s.back = s.rig == 3.0 ? 0.9 : s.border;
    s.mouse = view.w > 0.5 && s.rig != 3.0;
    s.panelOrigin = panelA.xyz; s.panelTilt = panelA.w;
    s.panelSize = panelB.xy; s.terminalSize = panelB.zw;
    s.background = toLinear(float3(backgroundColor.rgb));
    s.foreground = toLinear(float3(foregroundColor.rgb));
    s.accent = toLinear(float3(accentColor.rgb));
    s.wall = toLinear(float3(wallColor.rgb));
    s.wood = toLinear(float3(woodColor.rgb));
    s.caseColor = toLinear(float3(caseColor.rgb));
    s.matColor = toLinear(float3(matColor.rgb));
    s.sleeve = toLinear(float3(sleeveColor.rgb));
    s.mug = toLinear(float3(mugColor.rgb));

    // Camera.
    float cy = cos(view.x), sy = sin(view.x), cp = cos(view.y), sp = sin(view.y);
    float3 fw = float3(sy * cp, -sp, cy * cp);
    float3 rt = float3(cy, 0.0, -sy);
    float3 up = cross(fw, rt);
    float3 ro = eye;
    float3 rd = normalize(fw * view.z + rt * (position.x - centre.x) + up * (centre.y - position.y));

    // March.
    float t = 0.0, mat = matWall, key = -1.0;
    bool hit = false;
    float limit = 60.0;
    t = 6.0;
    for (int i = 0; i < 120; i++) {
        float h = map(ro + rd * t, s, keys, lookup, hands, mat, key);
        if (h < 0.0005 * t) { hit = true; break; }
        t += h * 0.86;
        if (t > limit) break;
    }
    if (hit) {
        // Settle onto the surface: a hit left a hair short shades in rings.
        for (int i = 0; i < 3; i++) t += map(ro + rd * t, s, keys, lookup, hands, mat, key);
    }

    // Lights: a lamp above and behind the sitter's left shoulder, and the screen.
    float3 lampDir = normalize(float3(-0.3, 0.86, -0.3));
    float3 lampColor = s.night ? float3(1.0, 0.84, 0.66) * 0.95 : float3(1.0, 0.96, 0.9) * 1.02;
    float3 screenCentre = s.panelOrigin + float3(0.0, s.terminalSize.y * 0.55, -0.4);
    float3 screenColor = mix(s.background, s.foreground, 0.2) * (s.night ? 9.0 : 1.2) + (s.night ? 0.25 : 0.0);
    float3 skyTop = s.night ? s.wall * 0.5 + 0.012 : float3(0.5, 0.54, 0.62);
    float3 skyLow = s.night ? s.wood * 0.1 : s.wood * 0.28 + 0.04;

    float3 col;
    if (!hit) {
        // The wall behind the desk, washed by the screen.
        float3 wallPoint = ro + rd * ((16.0 - ro.z) / max(rd.z, 0.001));
        float glow = exp(-length((wallPoint - screenCentre).xy) * 0.11);
        col = s.wall * (s.night ? 0.3 : 0.85) + screenColor * glow * (s.night ? 0.05 : 0.02);
    } else {
        float3 p = ro + rd * t;
        float3 n = normalAt(p, s, keys, lookup, hands);
        float3 v = -rd;
        float ao = occlusion(p, n, s, keys, lookup, hands);
        float shadow = lampShadow(p + n * 0.06, lampDir, s, hands, mat);

        float3 albedo = float3(0.5);
        float rough = 0.6;
        float metal = 0.0;
        float3 emit = float3(0.0);
        float subsurface = 0.0;

        if (mat == matDesk) {
            // Boards running away from the sitter, each its own shade, with grain along them.
            float plank = floor(p.x / 3.1 + 40.0);
            float tone = hash1(plank * 7.31);
            float grain = noise2(float2(p.x * 9.0 + tone * 30.0, p.z * 0.7)) * 0.6 + noise2(float2(p.x * 28.0, p.z * 1.9 + tone * 9.0)) * 0.4;
            albedo = s.wood * (0.72 + 0.4 * tone) * (0.82 + 0.3 * grain);
            float seam = smoothstep(0.045, 0.0, abs(fract(p.x / 3.1) - 0.5) * 3.1 - 1.5 + 0.045);
            albedo *= 1.0 - 0.55 * seam;
            rough = 0.34 + 0.2 * grain;
        } else if (mat == matMat) {
            float weave = noise2(p.xz * 46.0) * 0.5 + noise2(p.xz * 110.0) * 0.5;
            albedo = s.matColor * (0.8 + 0.3 * weave);
            rough = 0.95;
            // Stitching just inside the edge.
            float2 q = abs(p.xz - float2(8.0, 0.6)) - float2(10.4, 5.6);
            float edge = max(q.x, q.y) + 0.36;
            float along = (q.x > q.y) ? p.z : p.x;
            float stitch = smoothstep(0.035, 0.0, abs(edge)) * step(0.42, fract(along * 2.4));
            albedo = mix(albedo, s.accent * 0.8, stitch * 0.85);
        } else if (mat == matCase) {
            albedo = s.caseColor;
            rough = s.rig == 1.0 || s.rig == 4.0 ? 0.55 : 0.38;
            metal = s.rig == 1.0 || s.rig == 4.0 ? 0.0 : 0.75;
            float above = p.y - plateY(p.z, s);
            bool inWell = abs(p.x - 8.0) < 8.07 && abs(p.z - 2.5) < 2.57 && above < 0.08;
            if (s.rig == 3.0 && !inWell && n.y > 0.9) {
                // The trackpad: glass set flush into the palm rest.
                float pad = roundRect(p.xz - float2(8.0, -2.95), float2(3.5, 2.1), 0.3);
                albedo = mix(albedo, albedo * 0.93, smoothstep(0.02, -0.02, pad));
                albedo *= 1.0 - 0.3 * smoothstep(0.035, 0.0, abs(pad));
                rough = mix(rough, 0.18, smoothstep(0.02, -0.02, pad));
            }
            if (inWell) {
                // The plate under the caps, lit by whatever is under each key.
                albedo = s.caseColor * 0.25;
                metal = 0.0;
                rough = 0.7;
                float row = clamp(floor(p.z), 0.0, 4.0);
                int here = int(lookup[int(row) * 64 + int(clamp(floor(p.x * 4.0), 0.0, 63.0))]);
                float level = keys[here * keyStride + 4];
                float3 light = mix(s.accent, spectrumColor(p.x / 16.0 + p.z * 0.05 - s.time * 0.1), s.spectrum);
                emit += light * s.backlight * (0.3 + 1.3 * level) * 0.95;
            }
        } else if (mat == matCap) {
            int index = int(key);
            float x = keys[index * keyStride], width = keys[index * keyStride + 1], row = keys[index * keyStride + 2];
            float level = keys[index * keyStride + 4];
            // The cap's face and its legend come from the artwork.
            float2 uv = float2(p.x / boardWidth, 1.0 - p.z / boardDepth);
            float2 face = float2(capArt.x + uv.x * capArt.z, capArt.y + uv.y * capArt.w);
            float2 middle = float2(capArt.x + (x + width * 0.5) / boardWidth * capArt.z, capArt.y + (1.0 - (row + 0.82) / boardDepth) * capArt.w);
            bool onTop = n.y > 0.62;
            float3 capColor = toLinear(float3(layer.sample(middle).rgb));
            albedo = onTop ? toLinear(float3(layer.sample(face).rgb)) : capColor * 0.82;
            rough = 0.46;
            float3 light = mix(s.accent, spectrumColor((x + width * 0.5) / 16.0 + row * 0.05 - s.time * 0.1), s.spectrum);
            if (onTop) {
                float2 mask = float2(legendArt.x + uv.x * legendArt.z, legendArt.y + uv.y * legendArt.w);
                float legend = float(layer.sample(mask).r);
                // Shine-through legends.
                emit += light * legend * s.backlight * (0.8 + 2.4 * level) * mix(0.25, 1.0, s.spectrum);
            } else {
                // Light from the plate climbs the cap's skirt.
                float above = p.y - plateY(p.z, s);
                emit += light * s.backlight * (0.12 + 0.9 * level) * exp(-above * 5.0) * 0.9;
            }
            albedo *= 1.0 + 0.25 * level * s.backlight;
        } else if (mat == matSkin) {
            albedo = toLinear(float3(0.82, 0.61, 0.5));
            rough = 0.5;
            subsurface = 1.0;
            float flush = 0.0, nail = 0.0, rim = 0.0, moon = 0.0, crease = 0.0;
            float3 nailBack = float3(0.0, 1.0, 0.0), tilt = float3(0.0);
            for (int index = 0; index < 2; index++) {
                int base = index * handStride;
                // Only the hand the point is on.
                if (length(p - point(hands, base)) > hands[base + 3]) continue;
                float side = index == 0 ? -1.0 : 1.0;
                for (int finger = 0; finger < 5; finger++) {
                    // The thumb is the fifth finger here: its bones and the way its nail faces.
                    int at = finger < 4 ? base + 22 + finger * 12 : base + 10;
                    float3 j0 = point(hands, at), j1 = point(hands, at + 3), j2 = point(hands, at + 6), j3 = point(hands, at + 9);
                    float tipRadius = finger < 4 ? fingerRadii(finger).w : 0.36;
                    float3 axis = normalize(j3 - j2);
                    float3 back = finger < 4 ? point(hands, base + 70 + finger * 3) : float3(-side * 0.6, 0.8, 0.0);
                    back = normalize(back - axis * dot(back, axis));
                    float3 across = cross(axis, back);
                    float3 rel = p - j2;
                    float u = dot(rel, across) / tipRadius;
                    float v = dot(rel, back) / tipRadius;

                    // Blood shows at the knuckles and fingertips.
                    flush = max(flush, exp(-dot(p - j1, p - j1) * 6.0) * (finger < 4 ? 0.75 : 0.3));
                    flush = max(flush, exp(-dot(p - j0, p - j0) * 3.5) * (finger < 4 ? 0.6 : 0.0));
                    flush = max(flush, exp(-dot(p - j2, p - j2) * 8.0) * 0.5);
                    flush = max(flush, exp(-dot(p - j3, p - j3) * 5.0) * 0.7);

                    // The nail: a rounded plate on the back of the last bone, squarer toward its free edge.
                    float fromEnd = dot(p - j3, axis);
                    if (fromEnd > -1.2 && fromEnd < 0.6 && abs(u) < 1.4 && v > 0.0) {
                        float du = abs(u) / (finger < 4 ? 0.78 : 0.7);
                        float dt = (fromEnd + (finger < 4 ? 0.2 : 0.26)) / (finger < 4 ? 0.46 : 0.52);
                        float shape = pow(pow(du, 3.2) + pow(abs(dt), dt > 0.0 ? 4.0 : 2.4), 1.0 / 3.0);
                        float plate = smoothstep(1.0, 0.94, shape) * smoothstep(0.2, 0.42, v);
                        if (plate > nail) {
                            nail = plate;
                            nailBack = back;
                            // The fold of skin around it, and the pale moon at its root.
                            rim = smoothstep(0.8, 0.97, shape);
                            moon = smoothstep(-0.55, -0.85, dt) * smoothstep(0.75, 0.3, du);
                        }
                    }

                    // Creases over the two joints, on the back of the finger only.
                    float3 fingerAcross = normalize(cross(j3 - j0, float3(0.0, 1.0, 0.0)));
                    for (int joint = 1; joint <= 2; joint++) {
                        float3 here = joint == 1 ? j1 : j2;
                        float3 through = normalize(joint == 1 ? j2 - j0 : j3 - j1);
                        float3 jointBack = normalize(cross(fingerAcross, through));
                        if (jointBack.y < 0.0) jointBack = -jointBack;
                        float3 off = p - here;
                        float near = length(off);
                        float reach = (joint == 1 ? 0.62 : 0.4);
                        if (near > reach) continue;
                        float along = dot(off, through);
                        float spacing = joint == 1 ? 0.1 : 0.085;
                        float wave = cos(along * 6.2832 / spacing);
                        float lines = pow(0.5 + 0.5 * wave, 6.0);
                        // An oval of fine lines on the very back of the joint, fading round the sides.
                        float window = smoothstep(reach, reach * 0.35, near) * smoothstep(0.55, 0.92, dot(n, jointBack))
                                     * exp(-along * along / (joint == 1 ? 0.022 : 0.009));
                        crease = max(crease, lines * window * 0.7);
                        tilt += through * sin(along * 6.2832 / spacing) * window * 0.12;
                    }
                }
            }
            albedo = mix(albedo, toLinear(float3(0.86, 0.5, 0.45)), flush * 0.4);
            // Faint unevenness, as skin has.
            albedo *= 0.96 + 0.08 * noise2(p.xz * 3.1 + p.y * 2.0);
            albedo *= 1.0 - 0.3 * crease;
            n = normalize(n + tilt);
            if (nail > 0.0) {
                float3 plate = mix(toLinear(float3(0.93, 0.72, 0.68)), toLinear(float3(0.97, 0.86, 0.83)), moon);
                albedo = mix(albedo, plate, nail);
                albedo = mix(albedo, toLinear(float3(0.72, 0.47, 0.42)), nail * rim * 0.55);
                rough = mix(rough, 0.14, nail * (1.0 - rim));
                subsurface = mix(subsurface, 0.45, nail);
                // A nail is flatter than the finger under it.
                n = normalize(mix(n, nailBack, 0.3 * nail));
            }
        } else if (mat == matSleeve) {
            float rib = 0.5 + 0.5 * sin(dot(p, float3(7.0, 0.0, 2.0)));
            albedo = s.sleeve * (0.75 + 0.3 * rib);
            rough = 0.95;
        } else if (mat == matBezel || mat == matStand) {
            albedo = s.rig == 1.0 ? float3(0.012) : (s.night ? float3(0.07, 0.072, 0.08) : float3(0.6, 0.61, 0.64));
            rough = 0.4;
            metal = mat == matStand && s.rig != 1.0 ? 0.8 : 0.0;
            if (s.rig == 3.0) { albedo = mat == matStand ? s.caseColor * 0.5 : float3(0.02); metal = mat == matStand ? 0.75 : 0.0; }
            if (s.rig == 4.0) { albedo = mat == matStand ? s.caseColor : s.caseColor * 0.3; metal = 0.0; rough = 0.6; }
            float3 q = panelSpace(p, s);
            bool front = mat == matBezel && q.z < -0.1 && abs(q.x) < s.panelSize.x * 0.5 - 0.22 && q.y > 0.3 && q.y < s.panelSize.y - 0.22;
            if (front) {
                // The glass: the terminal across the bottom of it, plain background above.
                float2 uv = float2((q.x + s.terminalSize.x * 0.5) / s.terminalSize.x, 1.0 - (q.y - 0.3) / s.terminalSize.y);
                float3 shown = s.background;
                if (uv.y > 0.0 && uv.y < 1.0) {
                    // Past the artwork's sides its edge repeats, so the status bar runs the panel's width.
                    float across = clamp(uv.x, 0.004, 0.996);
                    shown = toLinear(float3(layer.sample(float2(terminalArt.x + across * terminalArt.z, terminalArt.y + uv.y * terminalArt.w)).rgb));
                }
                if (s.rig == 4.0) {
                    // A tube: scan lines, and dimmer toward its corners.
                    float2 fromMiddle = float2(q.x / (s.panelSize.x * 0.5), (q.y - s.panelSize.y * 0.5) / (s.panelSize.y * 0.5));
                    shown *= (0.82 + 0.18 * sin(q.y * 38.0)) * (1.0 - 0.3 * dot(fromMiddle, fromMiddle));
                    shown += s.foreground * 0.012;
                }
                albedo = float3(0.0);
                emit = shown * (s.night ? 1.25 : 1.05) + (s.night ? 0.0 : 0.04);
                rough = 0.12;
            }
        } else if (mat == matMug) {
            albedo = s.mug;
            rough = 0.25;
            // The rootshell hash, glazed onto the side that faces the chair.
            float3 q = p - float3(-4.3, 1.45, 4.6);
            if (q.z < 0.0 && length(q.xz) > 1.2) {
                float2 m = float2(atan2(q.x, -q.z) * 1.3, q.y);
                float lean = 0.16;
                float bars = min(abs(abs(m.y) - 0.27), abs(abs(m.x - m.y * lean) - 0.27));
                float inside = max(abs(m.x - m.y * lean) - 0.74, abs(m.y) - 0.7);
                float mark = smoothstep(0.1, 0.07, bars) * smoothstep(0.02, -0.02, inside);
                albedo = mix(albedo, s.night ? float3(0.9, 0.88, 0.86) : float3(0.98), mark);
            }
        } else if (mat == matMouse) {
            float3 q = p - float3(21.6, 0.0, 1.3);
            albedo = s.rig == 1.0 ? float3(0.02) : (s.rig == 4.0 ? s.caseColor : (s.rig == 2.0 ? float3(0.75) : s.caseColor * 0.9));
            rough = s.rig == 4.0 ? 0.6 : 0.3;
            // The seam between its two buttons, and the wheel in it.
            float seam = smoothstep(0.03, 0.0, abs(q.x)) * step(0.3, q.z);
            float split = smoothstep(0.03, 0.0, abs(q.z - 0.3));
            albedo *= 1.0 - 0.5 * max(seam, split);
            float wheel = smoothstep(0.02, -0.02, max(abs(q.x) - 0.08, abs(q.z - 1.35) - 0.26));
            albedo = mix(albedo, float3(0.03), wheel);
            if (s.rig == 1.0) emit += spectrumColor(0.6 - s.time * 0.1) * (wheel * 1.2 + smoothstep(0.25, 0.0, q.y) * 0.5);
        } else if (mat == matCoffee) {
            albedo = float3(0.05, 0.022, 0.012);
            rough = 0.08;
        }

        // Direct light from the lamp.
        float nl = dot(n, lampDir);
        float wrap = subsurface * 0.35;
        float lamp = clamp((nl + wrap) / (1.0 + wrap), 0.0, 1.0) * shadow;
        // And from the screen, which is close and wide, so it wraps.
        float3 toScreen = screenCentre - p;
        float distance2 = dot(toScreen, toScreen);
        float3 screenDir = toScreen / sqrt(distance2);
        float facing = clamp((dot(n, screenDir) + 0.45) / 1.45, 0.0, 1.0);
        float3 screenLight = screenColor * facing * 26.0 / (distance2 + 26.0) * (mat == matScreen ? 0.0 : 1.0);
        float3 ambient = mix(skyLow, skyTop, n.y * 0.5 + 0.5);

        float3 diffuse = albedo * (1.0 - metal) * (lampColor * lamp + screenLight * mix(0.45, 1.0, ao) + ambient * ao);
        if (subsurface > 0.0) {
            // Light bleeds red through skin at the edge of shadow.
            float edge = smoothstep(0.0, 0.5, lamp) * smoothstep(1.0, 0.5, lamp);
            diffuse += albedo * float3(0.9, 0.22, 0.12) * edge * 0.22 * subsurface * lampColor;
            // Skin in shadow stays warm: light that went in elsewhere comes back out of it.
            diffuse += albedo * float3(0.75, 0.3, 0.2) * (1.0 - lamp) * 0.16 * subsurface * (lampColor + ambient * 2.0);
            diffuse += albedo * float3(1.0, 0.35, 0.25) * (1.0 - ao) * 0.12 * subsurface;
        }

        // Reflections: the room, the lamp, and the screen itself where the surface can see it.
        float3 r = reflect(rd, n);
        float nv = max(dot(n, v), 0.0);
        float3 f0 = mix(float3(0.04), albedo, metal);
        float3 fresnel = f0 + (1.0 - f0) * pow(1.0 - nv, 5.0);
        float3 env = mix(skyLow, skyTop, smoothstep(-0.3, 0.6, r.y));
        float3 h = normalize(lampDir + v);
        float power = min(2.0 / (rough * rough * rough + 0.002), 1200.0);
        float spec = pow(max(dot(n, h), 0.0), power) * (power + 8.0) / 25.0 * shadow;
        // Where the reflected ray meets the screen's plane.
        float3 q0 = panelSpace(p, s);
        float3 qd = r;
        qd.yz = rot(-s.panelTilt) * qd.yz;
        float reach = qd.z > 0.001 ? (-0.2 - q0.z) / qd.z : -1.0;
        float mirror = 0.0;
        if (reach > 0.0 && mat != matScreen) {
            float3 at = q0 + qd * reach;
            float2 inside = float2(s.panelSize.x * 0.5 - abs(at.x), min(at.y, s.panelSize.y - at.y));
            float soft = 0.4 + rough * 6.0;
            mirror = smoothstep(-soft, soft, inside.x) * smoothstep(-soft, soft, inside.y);
        }
        float3 reflected = env * ao + lampColor * spec + screenColor * mirror * (1.0 - rough * 0.8) * 0.5;
        col = diffuse + fresnel * reflected * (mat == matSkin ? mix(0.5, 1.4, clamp(0.5 - rough, 0.0, 1.0) * 2.0) : 1.0) + emit;

        // The keys' light under the hands and on the desk around the board.
        if (s.backlight > 0.0 && mat != matCap && mat != matCase) {
            float3 light = mix(s.accent, spectrumColor(p.x / 16.0 - s.time * 0.1), s.spectrum);
            float2 off = abs(p.xz - float2(8.0, 2.5)) - float2(8.0, 2.5);
            float away = length(max(off, 0.0));
            float under = mat == matSkin ? clamp(0.5 - n.y, 0.0, 1.0) * exp(-max(p.y - 1.4, 0.0) * 1.2) * 0.8
                                         : exp(-away * 1.5) * clamp(1.2 - p.y, 0.0, 1.0) * 0.35;
            col += albedo * light * s.backlight * under;
        }

        // Distance softens into the room's air.
        float haze = 1.0 - exp(-max(t - 22.0, 0.0) * 0.035);
        col = mix(col, s.wall * (s.night ? 0.3 : 0.85), haze * 0.5);
    }

    // Darker corners, as a lens leaves them.
    float2 fromCentre = (position - size * 0.5) / size.y;
    col *= 1.0 - 0.28 * dot(fromCentre, fromCentre) * (s.night ? 1.6 : 0.7);
    return half4(half3(dithered(toEncoded(softClip(col)), position)), 1);
}
