//
//  KeyRepeatDesk.metal
//  rootshell
//
//  Settings → Key Repeat header: a raymarched desk seen from the chair. Two
//  hands rest on a keyboard in front of a screen; the fingers are posed on
//  the CPU and arrive here as bones, the keys arrive with how far each is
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
constant int matWall = 0, matDesk = 1, matMat = 2, matCase = 3, matCap = 4, matSkin = 5, matSleeve = 6;
constant int matBezel = 7, matStand = 8, matMug = 9, matCoffee = 10, matMouse = 11;

// What a ray passes close enough to touch. Each hand has seven bits: palm, forearm, then its five digits.
constant uint nearBoard = 1, nearMug = 2, nearMouse = 4, nearStand = 8;
constant uint handShift = 8, handBits = 0x7f, palmBit = 1, armBit = 2;

constant int keyStride = 5;      // x, width, row from the near edge, travel, light
constant int handStride = 218, digitBase = 43, digitStride = 35;   // see KeyRepeatHandPose
constant float boardWidth = 16.0, boardDepth = 5.0;
constant float matTop = 0.08;
constant float3 mugPlace = float3(-4.1, 0.0, 4.5);
constant float3 mousePlace = float3(19.2, matTop, 1.0);

struct Scene {
    float time;
    int rig;             // 0 custom, 1 gamer, 2 low profile, 3 laptop, 4 retro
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
    float spectrum;      // 1 sweeps the lighting through the spectrum
    device const float *keys, *lookup, *hands;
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

static float smax(float a, float b, float k) { return -smin(-a, -b, k); }

static float box(float3 p, float3 b) {
    float3 q = abs(p) - b;
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0);
}

static float roundBox(float3 p, float3 b, float r) { return box(p, b - r) - r; }

static float roundRect(float2 p, float2 b, float r) {
    float2 q = abs(p) - (b - r);
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

/// A rod whose thickness runs from one radius to another.
static float limb(float3 p, float3 a, float3 b, float r1, float r2) {
    float3 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
    return length(pa - ba * h) - mix(r1, r2, h);
}

static float hash1(float n) { return fract(sin(n) * 43758.5453); }

static float noise2(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float n = i.x + i.y * 57.0;
    return mix(mix(hash1(n), hash1(n + 1.0), f.x), mix(hash1(n + 57.0), hash1(n + 58.0), f.x), f.y);
}

static float noise3(float3 p) {
    float3 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float n = i.x + i.y * 57.0 + i.z * 113.0;
    return mix(mix(mix(hash1(n), hash1(n + 1.0), f.x), mix(hash1(n + 57.0), hash1(n + 58.0), f.x), f.y),
               mix(mix(hash1(n + 113.0), hash1(n + 114.0), f.x), mix(hash1(n + 170.0), hash1(n + 171.0), f.x), f.y), f.z);
}

static float3 toLinear(float3 c) { return pow(max(c, 0.0), 2.2); }
static float3 toEncoded(float3 c) { return pow(max(c, 0.0), 1.0 / 2.2); }

static float3 spectrumColor(float h) {
    float3 c = clamp(abs(fract(h + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
    return c * c;
}

static float3 point(device const float *data, int at) { return float3(data[at], data[at + 1], data[at + 2]); }

// MARK: Board

static float plateY(float z, thread const Scene &s) { return s.plateBase + s.plateSlope * z; }

/// One keycap. `p.y` is height above the plate.
static float cap(float3 p, float row, int key, thread const Scene &s) {
    float x = s.keys[key * keyStride], width = s.keys[key * keyStride + 1], travel = s.keys[key * keyStride + 3];
    float3 q = float3(p.x - (x + width * 0.5), p.y + s.travel * travel, p.z - (row + 0.5));
    float t = clamp(q.y / s.capHeight, 0.0, 1.0);
    float2 extent = float2(width * 0.5 - s.gap, 0.5 - s.gap) - s.taper * t;
    float side = roundRect(q.xz, extent, s.capRadius);
    // The top is dished across the cap, as sculpted caps are.
    float u = q.x / max(extent.x, 0.05);
    float top = s.capHeight + s.dish * (u * u - 0.6);
    float e = min(0.055, s.capHeight * 0.4);
    float2 d = float2(side + e, max(q.y - top, -q.y - 0.4) + e);
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - e;
}

/// The case's outline from above. It runs further toward the sitter than away when it has a palm rest.
static float caseOutline(float2 p, thread const Scene &s) {
    float2 middle = float2(boardWidth, boardDepth + s.back - s.front) * 0.5;
    return roundRect(p - middle, float2(boardWidth * 0.5 + s.border, (boardDepth + s.back + s.front) * 0.5), s.rig == 3 ? 0.7 : 0.42);
}

/// The keyboard: case, plate, caps. Returns the distance and what was nearest.
static float board(float3 p, thread const Scene &s, thread int &mat, thread int &key) {
    float outline = caseOutline(p.xz, s);
    float above = p.y - plateY(p.z, s);
    mat = matCase;
    key = -1;
    float bound = max(outline, above - s.capHeight - 0.2);
    if (bound > 0.5) return bound;

    // The case: a slab from the desk up to a lip around the keys, with a well cut for them.
    float e = 0.09;
    float2 dc = float2(outline + e, max(above - s.lip, -p.y) + e);
    float shell = length(max(dc, 0.0)) + min(max(dc.x, dc.y), 0.0) - e;
    float well = max(roundRect(p.xz - float2(boardWidth, boardDepth) * 0.5, float2(boardWidth * 0.5 + 0.07, boardDepth * 0.5 + 0.07), 0.14), -above);
    float d = smax(shell, -well, 0.05);

    if (well < 0.6) {
        float3 q = float3(p.x, above, p.z);
        float row = clamp(floor(p.z), 0.0, boardDepth - 1.0);
        int column = int(clamp(floor(p.x * 4.0), 0.0, 63.0));
        // The cap under the point, the one beside it, and the one in the next row.
        int here = int(s.lookup[int(row) * 64 + column]);
        float best = cap(q, row, here, s);
        int which = here;
        float within = p.x - s.keys[here * keyStride];
        int beside = within < s.keys[here * keyStride + 1] * 0.5 ? here - 1 : here + 1;
        if (beside >= 0 && s.keys[beside * keyStride + 2] == row) {
            float other = cap(q, row, beside, s);
            if (other < best) { best = other; which = beside; }
        }
        float nextRow = row + (fract(p.z) < 0.5 ? -1.0 : 1.0);
        if (nextRow >= 0.0 && nextRow < boardDepth) {
            int next = int(s.lookup[int(nextRow) * 64 + column]);
            float other = cap(q, nextRow, next, s);
            if (other < best) { best = other; which = next; }
        }
        if (best < d) { d = best; mat = matCap; key = which; }
    }
    return d;
}

// MARK: Hands

/// A bone's own frame: x across it, y out of its back, z from its near joint toward its far one.
static float3 intoBone(float3 p, device const float *bone) {
    float3 r = p - point(bone, 0), back = point(bone, 3), along = point(bone, 6);
    return float3(dot(r, cross(back, along)), dot(r, back), dot(r, along));
}

/// How thick each digit is beside the middle finger, index to pinky and then the thumb.
static float girth(int digit) {
    return digit == 0 ? 1.0 : digit == 1 ? 1.03 : digit == 2 ? 0.98 : digit == 3 ? 0.87 : 1.18;
}

/// The flesh on one bone: a rod that narrows between its joints.
static float phalanx(float3 l, float len, float r0, float r1, float waist) {
    float h = clamp(l.z / len, 0.0, 1.0);
    float r = mix(r0, r1, h) - waist * 4.0 * h * (1.0 - h);
    return length(float3(l.x, l.y * (l.y > 0.0 ? 1.08 : 1.0), l.z - h * len)) - r;
}

/// The nail's outline on the last bone, negative inside it, and how far the point is above the plate.
static float2 nail(float3 l, float len, float g, bool thumb) {
    float w = (thumb ? 0.29 : 0.262) * g, root = len - (thumb ? 0.3 : 0.24) * g, tip = len + (thumb ? 0.25 : 0.3) * g;
    float2 q = float2(l.x, l.z - (root + tip) * 0.5);
    float grow = q.y / (tip - root);
    // Rounded at its root, squarer at its free edge.
    float outline = roundRect(q, float2(w + 0.02 * grow, (tip - root) * 0.5), (grow < 0.0 ? 0.2 : 0.15) * g);
    float height = l.y - (0.288 * g - (thumb ? 1.75 : 1.3) * l.x * l.x / g - 0.42 * q.y * q.y * (q.y > 0.0 ? 1.5 : 0.5));
    return float2(outline, height);
}

static float fingertip(float3 l, float len, float g, bool thumb) {
    float h = clamp(l.z / len, 0.0, 1.0);
    // The pad is fullest past the joint and narrows into the tip.
    float r = (mix(0.375, 0.318, h) + 0.045 * smoothstep(0.1, 0.6, h) * smoothstep(1.25, 0.6, h)) * g;
    float3 q = float3(l.x, l.y * (l.y > 0.0 ? mix(1.08, 1.17, h) : mix(1.0, 1.06, h)), l.z - h * len);
    float d = length(q) - r;
    if (d < 0.12 && l.y > 0.0) {
        float2 plate = nail(l, len, g, thumb);
        // Skin folds up around the plate, and the plate sits in it.
        d -= 0.016 * exp(-(plate.x - 0.03) * (plate.x - 0.03) * 700.0) * smoothstep(0.24, 0.0, l.z - len);
        float2 rim = float2(plate.x + 0.02, (abs(plate.y) - 0.014) * 0.8);
        d = min(d, length(max(rim, 0.0)) + min(max(rim.x, rim.y), 0.0) - 0.008);
    }
    return d;
}

static float digit(float3 p, device const float *data, int which) {
    float g = girth(which);
    device const float *a = data + 4, *b = data + 14, *c = data + 24;
    if (which == 4) {
        float d = phalanx(intoBone(p, b), b[9], 0.44 * g, 0.4 * g, 0.045 * g);
        return smin(d, fingertip(intoBone(p, c), c[9], g * 1.03, true), 0.09);
    }
    float d = phalanx(intoBone(p, a), a[9], 0.44 * g, 0.42 * g, 0.03 * g);
    d = smin(d, phalanx(intoBone(p, b), b[9], 0.418 * g, 0.372 * g, 0.03 * g), 0.08);
    return smin(d, fingertip(intoBone(p, c), c[9], g, false), 0.06);
}

/// How close a point on the back of the hand is to a cord running back from each knuckle to the wrist.
static float tendons(float3 q, device const float *hand) {
    float raised = 0.0;
    for (int finger = 0; finger < 4; finger++) {
        float3 k = point(hand, 25 + finger * 3);
        float t = clamp(q.z / k.z, 0.0, 1.0);
        float off = q.x - mix(k.x * 0.22, k.x, t);
        raised += exp(-off * off * 34.0) * smoothstep(0.25, 0.7, t) * smoothstep(1.04, 0.86, t);
    }
    return raised;
}

/// The palm in its own frame: a fan of bones with muscle around them.
static float palm(float3 q, device const float *hand) {
    float d = 1e5;
    for (int finger = 0; finger < 4; finger++) {
        float3 k = point(hand, 25 + finger * 3);
        float g = girth(finger);
        d = smin(d, limb(q, float3(k.x * 0.52, -0.28, 0.1), k - float3(0.0, 0.16, 0.25), 0.55, 0.46 * g), 0.6);
        // The knuckle itself, under thin skin.
        d = smin(d, length((q - k + float3(0.0, 0.02, 0.0)) * float3(1.0, 1.0, 0.82)) - 0.435 * g, 0.24);
    }
    // The heel and the little finger's side, soft and rounded.
    d = smin(d, limb(q, float3(0.95, -0.55, 0.5), float3(1.5, -0.5, 3.2), 0.62, 0.52), 0.5);
    d = smin(d, roundBox(q - float3(0.0, -0.62, 2.5), float3(1.5, 0.42, 1.9), 0.4), 0.4);
    // The thumb's root, and the muscle between it and the first finger.
    float3 root = point(hand, 37), knuckle = point(hand, 40);
    d = smin(d, limb(q, root, knuckle, 0.62, 0.5), 0.55);
    d = smin(d, limb(q, float3(-1.0, -0.4, 1.5), float3(-1.42, -0.42, 3.3), 0.5, 0.36), 0.7);
    if (d < 0.25) d -= 0.017 * tendons(q, hand) * smoothstep(-0.2, 0.15, q.y);
    return d;
}

/// The skin between two fingers: it fills the space from their knuckles to well along their first bones, sloping down to its edge.
static float web(float3 p, device const float *a, device const float *b) {
    float3 along = (point(a, 10) + point(b, 10)) * 0.5, back = (point(a, 7) + point(b, 7)) * 0.5;
    float3 from = (point(a, 4) + point(b, 4)) * 0.5 - back * 0.07;
    return limb(p, from + along * 0.05, from + along * 0.8 - back * 0.32, 0.38, 0.2);
}

/// The forearm and the knitted cuff over it, in the arm's frame: x across, y out of its back, z toward the elbow.
static float forearm(float3 l, thread float &sleeve) {
    float grow = clamp(l.z / 6.0, -0.2, 1.0);
    float2 half2 = float2(1.2 + 0.5 * grow, 0.82 + 0.5 * grow) * (1.0 - 0.4 * smoothstep(0.0, -1.7, l.z));
    float2 mid = l.xy - float2(0.0, -0.18);
    float ring = (length(mid / half2) - 1.0) * half2.y;
    float d = smax(ring, -l.z - 1.7, 0.5);
    // The knob of bone on the little finger's side of the wrist.
    d = smin(d, length(l - float3(0.72, 0.42, 0.35)) - 0.38, 0.35);

    float2 loose = half2 + 0.24 + 0.1 * smoothstep(1.7, 2.4, l.z);
    float angle = atan2(mid.y / loose.y, mid.x / loose.x);
    float cloth = (length(mid / loose) - 1.0) * loose.y;
    float ribbed = smoothstep(2.0, 1.8, l.z);
    cloth -= 0.045 * ribbed * (0.5 + 0.5 * cos(angle * 44.0));
    // Past the cuff the sleeve hangs in folds.
    cloth -= (1.0 - ribbed) * 0.09 * sin(l.z * 3.4 + 1.3 * sin(angle * 2.0 + 0.7) + l.x);
    // Open at the wrist, and solid further up where nothing sees into it.
    float thick = 0.05 + 0.3 * smoothstep(0.8, 1.6, l.z);
    float2 edge = float2(abs(cloth + thick - 0.03) - thick, 0.62 - l.z);
    sleeve = length(max(edge, 0.0)) + min(max(edge.x, edge.y), 0.0) - 0.05;
    return d;
}

static float hand(float3 p, device const float *data, uint near, thread int &mat) {
    float skin = 1e5, sleeve = 1e5;
    float3 rel = p - point(data, 4);
    if (near & palmBit) skin = palm(float3(dot(rel, point(data, 7)), dot(rel, point(data, 10)), dot(rel, point(data, 13))), data);
    if (near & armBit) {
        float arm = forearm(float3(dot(rel, point(data, 16)), dot(rel, point(data, 19)), dot(rel, point(data, 22))), sleeve);
        skin = smin(skin, arm, 0.6);
    }
    float fingers = 1e5, thumb = 1e5;
    if (near & palmBit) {
        for (int which = 0; which < 3; which++) {
            device const float *at = data + digitBase + which * digitStride;
            skin = smin(skin, web(p, at, at + digitStride), 0.3);
        }
    }
    for (int which = 0; which < 5; which++) {
        if (!(near & (4u << which))) continue;
        device const float *at = data + digitBase + which * digitStride;
        // A finger the point is far from is only a distance.
        float away = length(p - point(at, 0)) - at[3];
        if (away > 0.35) { skin = min(skin, away + 0.1); continue; }
        float d = digit(p, at, which);
        if (which == 4) thumb = d; else fingers = min(fingers, d);
    }
    skin = smin(skin, fingers, 0.26);
    skin = smin(skin, thumb, 0.22);
    mat = sleeve < skin ? matSleeve : matSkin;
    return min(skin, sleeve);
}

// MARK: Screen and props

/// Into the screen panel's own frame: x across, y up the panel, z out of its back.
static float3 panelSpace(float3 p, thread const Scene &s) {
    float3 q = p - s.panelOrigin;
    q.yz = rot(-s.panelTilt) * q.yz;
    return q;
}

static float display(float3 p, thread const Scene &s, thread int &mat) {
    float3 q = panelSpace(p, s);
    mat = matBezel;
    float d = roundBox(q - float3(0.0, s.panelSize.y * 0.5, 0.0), float3(s.panelSize.x * 0.5, s.panelSize.y * 0.5, 0.16), 0.1);
    float stand;
    if (s.rig < 3) {
        // A neck behind the panel, down to a flat foot.
        float neck = roundBox(q - float3(0.0, 2.2, 0.75), float3(1.3, 2.6, 0.18), 0.1);
        float foot = roundBox(p - float3(s.panelOrigin.x, 0.09, s.panelOrigin.z + 1.5), float3(4.3, 0.09, 1.7), 0.08);
        stand = min(neck, foot);
    } else if (s.rig == 3) {
        // The hinge the lid turns on.
        float3 h = p - s.panelOrigin;
        stand = max(length(float2(h.y + 0.1, h.z)) - 0.3, abs(h.x) - s.panelSize.x * 0.36);
    } else {
        // A tube in its shell, on the machine's own case.
        float shell = roundBox(q - float3(0.0, s.panelSize.y * 0.5, 3.3), float3(s.panelSize.x * 0.5 + 1.3, s.panelSize.y * 0.5 + 1.2, 3.4), 0.9);
        float unit = roundBox(p - float3(s.panelOrigin.x, s.panelOrigin.y * 0.5 - 0.1, s.panelOrigin.z + 3.4),
                              float3(s.panelSize.x * 0.5 + 2.6, s.panelOrigin.y * 0.5 - 0.1, 4.6), 0.25);
        stand = min(shell, unit);
    }
    if (stand < d) { d = stand; mat = matStand; }
    return d;
}

static float mug(float3 p, thread int &mat) {
    float3 q = p - mugPlace;
    float radial = length(q.xz);
    // A cup with a wall's thickness, hollowed from the top, on a foot a little narrower than it.
    float wall = 1.3 - 0.12 * smoothstep(0.35, 0.0, q.y);
    float2 outer = float2(radial - wall + 0.06, abs(q.y - 1.45) - 1.39);
    float body = min(max(outer.x, outer.y), 0.0) + length(max(outer, 0.0)) - 0.06;
    float d = smax(body, -max(radial - 1.14, 0.3 - q.y), 0.07);
    float3 h = q - float3(-1.1, 1.5, 1.1);
    float3 hr = float3((h.x - h.z) * 0.7071, h.y, (h.x + h.z) * 0.7071);
    float handle = length(float2(length(hr.xy * float2(1.0, 0.86)) - 0.7, hr.z * 0.8)) - 0.15;
    d = smin(d, max(handle, 1.26 - radial), 0.06);
    mat = matMug;
    float coffee = max(radial - 1.16, abs(q.y - 2.25) - 0.04);
    if (coffee < d - 0.05) mat = matCoffee;
    // It climbs the wall a little.
    return smin(d, coffee, 0.08);
}

/// A mouse beside the board, for the rigs that have one.
static float mouse(float3 p, thread const Scene &s) {
    float3 q = p - mousePlace;
    // A box for the retro machine; otherwise a low dome, highest under the palm and waisted for the thumb.
    if (s.rig == 4) return roundBox(q - float3(0.0, 0.4, 0.0), float3(1.15, 0.42, 1.8), 0.16);
    float waist = 1.28 - 0.12 * exp(-(q.z - 0.2) * (q.z - 0.2) * 1.4) + (s.rig == 2 ? 0.0 : 0.05 * q.x);
    float3 e = float3(q.x / waist, (q.y + 0.1) / (s.rig == 2 ? 0.8 : 1.16), (q.z + 0.25 * max(q.y, 0.0)) / 2.05);
    float body = (pow(pow(abs(e.x), 2.6) + pow(abs(e.y), 2.2) + pow(abs(e.z), 2.6), 1.0 / 2.4) - 1.0) * 0.8;
    return smax(body, 0.03 - q.y, 0.08);
}

static float matOutline(float2 p) { return roundRect(p - float2(9.35, 0.6), float2(12.0, 5.6), 0.35); }

// MARK: Scene

struct Spot {
    int mat;
    int id;      // the key, or the hand
};

/// The nearest surface among the things in `near`. The desk, its mat and the screen's glass are planes, and are not here.
static float map(float3 p, thread const Scene &s, uint near, thread Spot &spot) {
    float d = 1e4;
    int m = 0, k = -1;
    if (near & nearBoard) {
        d = board(p, s, m, k);
        spot.mat = m; spot.id = k;
    }
    for (int index = 0; index < 2; index++) {
        uint bits = (near >> (handShift + index * 7)) & handBits;
        if (!bits) continue;
        float h = hand(p, s.hands + index * handStride, bits, m);
        if (h < d) { d = h; spot.mat = m; spot.id = index; }
    }
    if (near & nearStand) {
        float h = display(p, s, m);
        if (h < d) { d = h; spot.mat = m; spot.id = -1; }
    }
    if (near & nearMug) {
        float h = mug(p, m);
        if (h < d) { d = h; spot.mat = m; spot.id = -1; }
    }
    if (near & nearMouse) {
        float h = mouse(p, s);
        if (h < d) { d = h; spot.mat = matMouse; spot.id = -1; }
    }
    return d;
}

/// Whether a ray passes through a sphere, and where it goes in.
static bool meets(float3 ro, float3 rd, float3 c, float r, thread float &from, thread float &to) {
    float3 oc = c - ro;
    float b = dot(oc, rd);
    float h = r * r - dot(oc, oc) + b * b;
    if (h <= 0.0) return false;
    h = sqrt(h);
    from = min(from, b - h);
    to = max(to, b + h);
    return true;
}

static bool meetsBox(float3 ro, float3 rd, float3 low, float3 high, thread float &from, thread float &to) {
    float3 a = (low - ro) / rd, b = (high - ro) / rd;
    float3 near = min(a, b), far = max(a, b);
    float t0 = max(near.x, max(near.y, near.z)), t1 = min(far.x, min(far.y, far.z));
    if (t1 < max(t0, 0.0)) return false;
    from = min(from, t0);
    to = max(to, t1);
    return true;
}

/// Everything a ray comes near, and the stretch of it worth marching.
static uint along(float3 ro, float3 rd, thread const Scene &s, thread float &from, thread float &to) {
    uint near = 0;
    float tallest = plateY(boardDepth + s.back, s) + s.capHeight + 0.1;
    if (meetsBox(ro, rd, float3(-s.border - 0.05, 0.0, -s.front - 0.05), float3(boardWidth + s.border + 0.05, tallest, boardDepth + s.back + 0.05), from, to)) near |= nearBoard;
    if (meetsBox(ro, rd, mugPlace + float3(-2.3, 0.0, -1.4), mugPlace + float3(1.4, 2.95, 2.3), from, to)) near |= nearMug;
    if (s.rig != 3 && meetsBox(ro, rd, mousePlace + float3(-1.5, 0.0, -2.3), mousePlace + float3(1.5, 1.2, 2.2), from, to)) near |= nearMouse;
    float3 low = float3(s.panelOrigin.x - 4.4, 0.0, s.panelOrigin.z - 0.3), high = float3(s.panelOrigin.x + 4.4, 3.5, s.panelOrigin.z + 3.3);
    if (s.rig >= 3) {
        low = float3(s.panelOrigin.x - s.panelSize.x * 0.5 - 2.7, 0.0, s.panelOrigin.z - 1.5);
        high = float3(s.panelOrigin.x + s.panelSize.x * 0.5 + 2.7, 20.0, s.panelOrigin.z + 12.0);
    }
    if (meetsBox(ro, rd, low, high, from, to)) near |= nearStand;
    for (int index = 0; index < 2; index++) {
        device const float *data = s.hands + index * handStride;
        uint bits = 0;
        float3 wrist = point(data, 4), arm = point(data, 22);
        if (meets(ro, rd, wrist + point(data, 13) * 1.9 - point(data, 7) * 0.2, 3.9, from, to)) bits |= palmBit;
        if (meets(ro, rd, wrist + arm * 0.8, 3.5, from, to) || meets(ro, rd, wrist + arm * 4.5, 3.2, from, to)) bits |= armBit;
        for (int which = 0; which < 5; which++) {
            device const float *at = data + digitBase + which * digitStride;
            if (meets(ro, rd, point(at, 0), at[3] + 0.1, from, to)) bits |= 4u << which;
        }
        near |= bits << (handShift + index * 7);
    }
    return near;
}

static float3 normalAt(float3 p, thread const Scene &s, uint near, float h) {
    const float2 k = float2(1, -1);
    Spot spot;
    return normalize(k.xyy * map(p + k.xyy * h, s, near, spot) + k.yyx * map(p + k.yyx * h, s, near, spot) +
                     k.yxy * map(p + k.yxy * h, s, near, spot) + k.xxx * map(p + k.xxx * h, s, near, spot));
}

// MARK: Light

/// How much of a soft light reaches `ro` past one bone, with nothing to march: the answer is exact for a capsule.
static float boneShadow(float3 ro, float3 rd, float3 a, float3 ba, float r, float k, float ease = 0.0) {
    float3 oa = ro - a;
    float oad = dot(oa, rd), dba = dot(rd, ba), baba = dot(ba, ba), oaba = dot(oa, ba);
    float2 th = float2(-oad * baba + dba * oaba, oaba - oad * dba) / max(baba - dba * dba, 1e-4);
    th.x = max(th.x, 0.0001);
    th.y = clamp(th.y, 0.0, 1.0);
    float d = length((a + ba * th.y) - (ro + rd * th.x)) - r;
    float sh = clamp(k * d / (th.x + ease) + 0.5, 0.0, 1.0);
    return sh * sh * (3.0 - 2.0 * sh);
}

/// The lamp's shadow from the hands. Marching a soft shadow through hands this close to the eye leaves rings,
/// and costs far more. `own` is the hand and part being shaded, which do not shade themselves here.
static float handShadow(float3 ro, float3 rd, thread const Scene &s, int ownHand, int ownPart, float k) {
    float lit = 1.0;
    for (int index = 0; index < 2; index++) {
        device const float *data = s.hands + index * handStride;
        bool own = index == ownHand;
        float3 wrist = point(data, 4), arm = point(data, 22);
        if (!own) lit *= boneShadow(ro, rd, wrist - point(data, 10) * 0.2, arm * 6.0, 1.0, k);
        // Skip a hand the light's ray never comes near.
        float3 oc = point(data, 0) - ro;
        float reach = dot(oc, rd);
        float miss = length(oc - rd * reach) - data[3];
        if (miss > 1.5 || reach < -data[3]) continue;
        if (!own || ownPart != 5) {
            float3 back = point(data, 10);
            for (int finger = 0; finger < 4; finger++) {
                if (own) break;
                float3 k0 = point(data, digitBase + finger * digitStride + 4) - back * 0.35;
                float3 from = wrist + (k0 - wrist) * 0.2;
                lit *= boneShadow(ro, rd, from, k0 - from, 0.45, k);
            }
        }
        for (int which = 0; which < 5; which++) {
            if (own && which == ownPart) continue;
            device const float *at = data + digitBase + which * digitStride;
            float g = girth(which);
            for (int joint = 0; joint < 3; joint++) {
                // Against its own palm only the free part of a finger casts.
                if (own && joint == 0) continue;
                device const float *bone = at + 4 + joint * 10;
                float r = (joint == 0 ? 0.4 : joint == 1 ? 0.37 : 0.31) * g;
                lit *= boneShadow(ro, rd, point(bone, 0), point(bone, 6) * bone[9], own ? r * 0.8 : r, own ? k * 0.6 : k, own ? 0.5 : 0.0);
            }
        }
        if (lit < 0.01) return 0.0;
    }
    return lit;
}

/// Short shadows among the keys and off the case's edge, marched because the caps are too many to solve for.
static float boardShadow(float3 ro, float3 rd, thread const Scene &s, float k) {
    float lit = 1.0, t = 0.03;
    int m, key;
    for (int i = 0; i < 9; i++) {
        float h = board(ro + rd * t, s, m, key);
        lit = min(lit, 0.5 + 0.5 * k * h / t);
        if (lit < 0.02) return 0.0;
        t += clamp(h, 0.04, 0.3);
    }
    lit = clamp(lit, 0.0, 1.0);
    return lit * lit * (3.0 - 2.0 * lit);
}

/// Sky lost to the hands above a point, as spheres.
static float handOcclusion(float3 p, float3 n, thread const Scene &s, int ownHand) {
    float open = 1.0;
    for (int index = 0; index < 2; index++) {
        if (index == ownHand) continue;
        device const float *data = s.hands + index * handStride;
        float3 to = point(data, 0) - p;
        if (dot(to, to) > 60.0) continue;
        float3 wrist = point(data, 4), up = point(data, 10), along = point(data, 13);
        for (int part = 0; part < 7; part++) {
            float3 c;
            float r;
            if (part < 2) { c = wrist + along * (1.3 + 2.0 * float(part)) - up * 0.4; r = 1.35; }
            else {
                device const float *at = data + digitBase + (part - 2) * digitStride;
                c = point(at, 14) + point(at, 20) * 0.2;
                r = 0.55 * girth(part - 2);
            }
            float3 d = c - p;
            float l2 = dot(d, d);
            open *= 1.0 - 0.85 * clamp(dot(n, d) / sqrt(l2) + 0.25, 0.0, 1.0) * min(r * r / l2, 1.0);
        }
    }
    return open;
}

static float occlusion(float3 p, float3 n, thread const Scene &s, uint near) {
    float occ = 0.0, w = 1.0;
    Spot spot;
    for (int i = 1; i <= 4; i++) {
        float h = 0.1 * float(i);
        occ += (h - min(map(p + n * h, s, near, spot), h)) * w;
        w *= 0.6;
    }
    return clamp(1.0 - 1.5 * occ, 0.0, 1.0);
}

/// What the window lets through: soft bars between its panes, and leaves outside it that move a little.
static float window(float3 p, float3 dir, float time) {
    float2 g = p.xz - dir.xz * (p.y / dir.y);
    float2 q = rot(0.32) * (g - float2(3.0, 1.0));
    float2 pane = abs(fract(q / float2(9.5, 8.0)) - 0.5) * float2(9.5, 8.0);
    float bars = smoothstep(0.1, 0.75, min(4.75 - pane.x, 4.0 - pane.y));
    float2 sway = float2(sin(time * 0.5) + 0.5 * sin(time * 0.83), cos(time * 0.41)) * 0.12;
    float leaves = noise2(rot(0.7) * (g * float2(0.42, 0.3)) + 31.0 + sway) * 0.65 + noise2(rot(-0.4) * g * 0.9 + 9.0 + sway * 1.7) * 0.35;
    return mix(0.24, 1.0, bars) * mix(0.42, 1.0, smoothstep(0.34, 0.56, leaves));
}

struct Lamp { float3 dir; float3 color; };

/// The key light: a window past the left end of the desk by day, a lamp standing there by night.
static Lamp lampAt(float3 p, thread const Scene &s) {
    Lamp lamp;
    if (s.night) {
        float3 to = float3(-12.0, 15.0, -1.5) - p;
        float d2 = dot(to, to);
        lamp.dir = to / sqrt(d2);
        lamp.color = float3(1.0, 0.8, 0.6) * (s.rig == 1 ? 0.55 : 1.0) * 1650.0 / (d2 + 260.0);
    } else {
        lamp.dir = normalize(float3(-0.62, 0.72, 0.34));
        lamp.color = float3(1.0, 0.9, 0.76) * 3.3 * window(p, lamp.dir, s.time);
    }
    return lamp;
}

/// The room in a reflection: darker below, with the window or lamp as a soft patch.
static float3 room(float3 r, float rough, thread const Scene &s, Lamp lamp) {
    float3 sky = s.night ? s.wall * 0.35 + 0.01 : float3(0.62, 0.68, 0.78);
    float3 ground = s.night ? s.wood * 0.04 : s.wood * 0.22 + 0.03;
    float3 c = mix(ground, sky, smoothstep(-0.25, 0.55, r.y));
    float patch = max(dot(r, normalize(lamp.dir + float3(0.0, -0.1, 0.1))), 0.0);
    return c + lamp.color * pow(patch, mix(60.0, 5.0, rough)) * (s.night ? 0.1 : 0.35) * (1.0 - 0.6 * rough);
}

struct Surface {
    float3 n;
    float3 albedo;
    float3 emit;
    float rough;
    float metal;
    float skin;      // how much light travels through it
    float gloss;     // scales its reflections
};

// MARK: Surfaces

/// A walnut top with its grain running along the desk. Returns the colour, and in w how open the pores are.
static float4 walnut(float2 p, float3 tint, float detail) {
    float2 q = p + float2(7.0, 3.0);
    float bend = noise2(q * float2(0.09, 0.22)) * 2.4 + noise2(q * float2(0.24, 0.6)) * 0.5;
    float rings = 0.5 + 0.5 * sin((q.y * 1.15 + bend * 2.1) * 3.2);
    rings = mix(rings * rings, smoothstep(0.2, 1.0, rings), 0.5);
    float fibre = noise2(float2(q.x * 0.8, q.y * 19.0 + bend * 4.0)) * 0.6 + noise2(float2(q.x * 2.1, q.y * 47.0)) * 0.4;
    float pores = smoothstep(0.66, 0.9, noise2(float2(q.x * 1.6, q.y * 34.0 + bend * 7.0))) * detail;
    float broad = noise2(q * float2(0.05, 0.3) + 11.0);
    tint = mix(tint, dot(tint, float3(0.3, 0.6, 0.1)) * float3(1.35, 0.98, 0.72), 0.55);
    float3 deep = tint * float3(0.36, 0.31, 0.28), fair = tint * float3(0.98, 0.9, 0.84);
    float3 c = mix(fair, deep, 0.62 * rings + 0.22 * broad);
    c *= 0.84 + 0.3 * mix(0.5, fibre, detail);
    return float4(c * (1.0 - 0.45 * pores), pores);
}

static void skin(float3 p, int index, thread const Scene &s, float pixel, thread Surface &out, thread int &part) {
    device const float *data = s.hands + index * handStride;
    float3 rel = p - point(data, 4);
    float3 back = point(data, 10);
    float3 q = float3(dot(rel, point(data, 7)), dot(rel, back), dot(rel, point(data, 13)));

    // Which digit the point is on, if any, and which of its bones.
    float best = 1e5;
    int digitIndex = -1, joint = 0;
    float3 l = q;
    float len = 1.0;
    for (int which = 0; which < 5; which++) {
        device const float *at = data + digitBase + which * digitStride;
        if (length(p - point(at, 0)) > at[3] + 0.1) continue;
        for (int bone = which == 4 ? 1 : 0; bone < 3; bone++) {
            device const float *b = at + 4 + bone * 10;
            float3 here = intoBone(p, b);
            float d = length(here - float3(0.0, 0.0, clamp(here.z, 0.0, b[9]))) - 0.4 * girth(which);
            if (d < best) { best = d; digitIndex = which; joint = bone; l = here; len = b[9]; }
        }
    }
    bool thumb = digitIndex == 4;
    float g = girth(max(digitIndex, 0));
    // The first bone starts inside the palm: the change from one to the other is gradual.
    float finger = digitIndex < 0 ? 0.0 : (joint == 0 || (thumb && joint == 1) ? smoothstep(0.1, 0.9, l.z) : 1.0) * smoothstep(0.35, 0.1, best);
    part = finger > 0.5 ? digitIndex : 5;
    float press = digitIndex < 0 ? 0.0 : data[digitBase + digitIndex * digitStride + 34];

    float3 base = float3(0.59, 0.315, 0.205), blood = float3(0.62, 0.2, 0.155), vein = float3(0.36, 0.27, 0.23), pale = float3(0.7, 0.45, 0.32);
    float up = clamp(dot(out.n, back), 0.0, 1.0);
    float3 bump = float3(0.0);
    float crease = 0.0, flush = 0.0;

    // The back of the hand: paler over the cords, bluish along the veins, pink at the knuckles.
    float dorsum = (1.0 - finger) * smoothstep(0.25, 0.75, up);
    float3 c = base;
    float mottle = noise3(l * 2.3 + float(index) * 9.0) * 0.6 + noise3(l * 6.1) * 0.4;
    c *= 0.9 + 0.2 * mottle;
    if (dorsum > 0.0) {
        float2 w = q.xz + 0.22 * (float2(noise2(q.xz * 1.3 + 3.0), noise2(q.xz * 1.3 + 17.0)) - 0.5);
        // Two veins that meet between the middle and ring knuckles, and one off to the thumb.
        float v1 = abs(w.x - mix(0.55, 0.12, smoothstep(0.8, 4.0, w.y)));
        float v2 = abs(w.x - mix(0.75, 1.08, smoothstep(1.2, 4.0, w.y)));
        float v3 = abs(w.x - mix(0.1, -0.95, smoothstep(0.6, 3.6, w.y)));
        float veins = max(exp(-v1 * v1 * 48.0), max(exp(-v2 * v2 * 60.0), exp(-v3 * v3 * 48.0)));
        veins *= smoothstep(4.3, 3.2, w.y) * dorsum;
        c = mix(c, vein, 0.2 * veins);
        c = mix(c, pale, 0.06 * tendons(q, data) * dorsum);
        for (int knuckle = 0; knuckle < 4; knuckle++) {
            float3 k = q - point(data, 25 + knuckle * 3);
            flush = max(flush, 0.55 * exp(-dot(k, k) * 3.6));
        }
    }
    if (finger > 0.0) {
        // Creases over the two joints: a sheaf of fine arcs on the back of each.
        device const float *at = data + digitBase + digitIndex * digitStride;
        for (int which = 1; which <= 2; which++) {
            float3 m = intoBone(p, at + 4 + which * 10), b = intoBone(p, at + 4 + (which - 1) * 10);
            b.z -= at[4 + (which - 1) * 10 + 9];
            // Halfway between the two bones' frames is the joint's own.
            float along = 0.5 * (m.z + b.z), out2 = 0.5 * (m.y + b.y), side = m.x;
            if (thumb && which == 1) continue;
            float size = (which == 1 ? 1.0 : 0.7) * g;
            float reach = exp(-along * along / (0.05 * size * size)) * smoothstep(0.4 * g, 0.12 * g, abs(side)) * smoothstep(0.05, 0.3, out2);
            float bowed = along * (1.0 - 0.7 * side * side / (g * g)) + 0.05 * (noise2(float2(side * 7.0 + 20.0, along * 9.0 + 20.0)) - 0.5);
            float spacing = (which == 1 ? 0.13 : 0.1) * g;
            float wave = bowed / spacing;
            float line = pow(0.5 + 0.5 * cos(wave * 6.2832), 5.0);
            crease = max(crease, line * reach);
            bump += point(at, 4 + which * 10 + 6) * sin(wave * 6.2832) * reach * 0.16;
            flush = max(flush, (which == 1 ? 0.6 : 0.35) * exp(-dot(m, m) * 5.0));
        }
        if (joint == 2) flush = max(flush, 0.75 * smoothstep(0.1, 0.9, l.z / len) * smoothstep(0.32, -0.1, l.y));
    }
    c = mix(c, blood, flush * 0.42);
    c *= 1.0 - 0.42 * crease;

    // Fine crossed lines, faded out where they would be smaller than a pixel.
    float fine = clamp(1.6 - pixel * 45.0, 0.0, 1.0);
    if (fine > 0.0) {
        float a = sin(l.z * 48.0 + l.x * 31.0 + 5.0 * mottle), b = sin(l.z * 45.0 - l.x * 35.0 + 4.0 * mottle);
        float net = pow(max(abs(a), abs(b)), 3.0);
        c *= 1.0 - 0.04 * fine * net;
        bump += float3(a * b, 0.0, a - b) * 0.012 * fine;
    }
    out.albedo = c;
    out.rough = 0.44 + 0.12 * mottle;
    out.skin = 1.0;
    out.gloss = 0.85;
    out.n = normalize(out.n + bump);

    if (joint == 2 && digitIndex >= 0 && l.y > 0.0) {
        float scale = thumb ? g * 1.03 : g;
        float2 plate = nail(l, len, scale, thumb);
        float on = smoothstep(0.012, -0.012, plate.x) * smoothstep(-0.05, -0.02, plate.y);
        // The fold around it is a shade darker and pinker.
        float fold = exp(-plate.x * plate.x * 900.0) * (1.0 - on);
        out.albedo = mix(out.albedo, out.albedo * float3(0.72, 0.55, 0.52), fold);
        if (on > 0.0) {
            float grow = (l.z - (len - 0.24 * scale)) / (0.56 * scale);
            float moon = smoothstep(0.24, 0.1, grow + 1.6 * l.x * l.x) * 0.55;
            float free = smoothstep(0.86, 0.93, grow - 0.7 * l.x * l.x);
            float3 bed = mix(float3(0.74, 0.39, 0.33), float3(0.8, 0.6, 0.52), moon);
            // Pressing pushes the blood back from the tip.
            bed = mix(bed, float3(0.82, 0.64, 0.55), press * 0.75 * smoothstep(0.35, 0.8, grow));
            bed = mix(bed, float3(0.84, 0.74, 0.66), free);
            out.albedo = mix(out.albedo, bed, on);
            out.rough = mix(out.rough, 0.2, on);
            out.skin = mix(out.skin, 0.4, on);
            out.gloss = mix(out.gloss, 1.5, on);
        }
    }
}

/// The terminal on the glass at a point in the panel's frame. Its artwork covers a strip across the bottom.
static float3 shown(float2 q, thread const Scene &s, SwiftUI::Layer layer, float4 art) {
    float2 uv = float2((q.x + s.terminalSize.x * 0.5) / s.terminalSize.x, 1.0 - (q.y - 0.3) / s.terminalSize.y);
    if (uv.y <= 0.0 || uv.y >= 1.0) return s.background;
    // Past the artwork's sides its edge repeats, so the status bar runs the panel's width.
    float across = clamp(uv.x, 0.004, 0.996);
    return toLinear(float3(layer.sample(float2(art.x + across * art.z, art.y + uv.y * art.w)).rgb));
}

static float3 filmic(float3 x) { return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0); }

static float3 dithered(float3 c, float2 position) {
    float2 q = floor(position * 3.0);
    float n = fract(sin(dot(q, float2(12.9898, 78.233))) * 43758.5453)
            + fract(sin(dot(q, float2(39.346, 11.135))) * 24634.6345) - 1.0;
    return c + n / 255.0;
}

} // namespace keyrepeat

/// - position: points, as SwiftUI passes them. size: the card.
/// - frame: (time, rig, 1 for a dark theme, 1 to sweep the lighting through the spectrum).
/// - eye, view: the camera; view is (yaw, pitch, focal length in points, pixels per point).
/// - centre: where the camera's axis meets the card, in points.
/// - shape: (cap height, taper, gap, travel) then (border, cap radius, plate base, plate slope) then (lip, dish, backlight, front margin).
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
    Scene s;
    s.keys = (device const float *)keyData;
    s.lookup = (device const float *)lookupData;
    s.hands = (device const float *)handData;
    s.time = frame.x;
    s.rig = int(frame.y);
    s.night = frame.z > 0.5;
    s.spectrum = frame.w;
    s.capHeight = shapeA.x; s.taper = shapeA.y; s.gap = shapeA.z; s.travel = shapeA.w;
    s.border = shapeB.x; s.capRadius = shapeB.y; s.plateBase = shapeB.z; s.plateSlope = shapeB.w;
    s.lip = shapeC.x; s.dish = shapeC.y; s.backlight = shapeC.z;
    s.front = shapeC.w;
    s.back = s.rig == 3 ? 0.9 : s.border;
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
    // How wide a pixel is, a unit down the ray.
    float spread = 1.0 / (view.z * view.w);

    // The planes: the desk, the mat on it, and the screen's glass.
    float tEnd = 200.0;
    int farMat = matWall;
    if (rd.y < -0.001) {
        tEnd = -ro.y / rd.y;
        farMat = matDesk;
        if (s.rig < 3) {
            float tMat = (matTop - ro.y) / rd.y;
            if (matOutline((ro + rd * tMat).xz) < 0.0) { tEnd = tMat; farMat = matMat; }
        }
    }
    float3 g0 = panelSpace(ro, s), gd = rd;
    gd.yz = rot(-s.panelTilt) * gd.yz;
    float tGlass = (-0.165 - g0.z) / gd.z;
    float2 onPanel = (g0 + gd * tGlass).xy;
    if (gd.z > 0.0 && tGlass < tEnd && abs(onPanel.x) < s.panelSize.x * 0.5 && onPanel.y > 0.0 && onPanel.y < s.panelSize.y) {
        tEnd = tGlass;
        farMat = matBezel;
    }

    // March whatever stands in front of them, keeping the closest near miss: a pixel an edge only partly covers.
    float from = 1e5, to = 0.0;
    uint near = along(ro, rd, s, from, to);
    // The panel and its stand are all behind the glass.
    if (farMat == matBezel) near &= ~nearStand;
    float t = max(from, 1.0), tHit = tEnd, last = 1e5;
    Spot spot = { farMat, -1 };
    float tEdge = 0.0, cover = 0.0;
    if (near) {
        Spot seen = spot;
        float stop = min(to, tEnd);
        for (int i = 0; i < 90 && t < stop; i++) {
            float h = map(ro + rd * t, s, near, seen);
            if (h < 0.0004 * t) { tHit = t; spot = seen; break; }
            float pixel = spread * t;
            if (h > last && last < pixel * 6.0) {
                // Moving away again: it was closest somewhere in the last step, about here.
                float nearest = t - min(h * h / (2.0 * last), last * 0.88);
                float miss = map(ro + rd * nearest, s, near, seen) / pixel;
                if (1.0 - miss > cover) { tEdge = nearest; cover = saturate(1.0 - miss); }
            }
            last = h;
            t += h * 0.88;
        }
        if (tHit < tEnd) for (int i = 0; i < 2; i++) tHit += map(ro + rd * tHit, s, near, seen);
        // An edge just in front of its own surface is not an edge.
        if (tHit - tEdge < 0.12) cover = 0.0;
    }

    float3 result = float3(0.0);
    float weight = 1.0, tSolid = tHit;
    for (int layerIndex = 0; layerIndex < 2; layerIndex++) {
        // What was hit, then the edge in front of it.
        if (layerIndex == 1) {
            if (cover < 0.02) break;
            weight = cover;
            tHit = tEdge;
            map(ro + rd * tHit, s, near, spot);
        }
        float3 p = ro + rd * tHit;
        float3 v = -rd;
        float pixel = spread * tHit;
        Lamp lamp = lampAt(p, s);
        float3 screenColor = mix(s.background, s.foreground, 0.14) * (s.night ? 17.0 : 1.0) + (s.night ? 0.2 : 0.0);
        float3 colour;
        int mat = spot.mat;

        if (mat == matWall) {
            // The wall behind the desk, washed by the screen.
            float3 at = ro + rd * ((16.0 - ro.z) / max(rd.z, 0.001));
            float glow = exp(-length((at - s.panelOrigin).xy - float2(0.0, 6.0)) * 0.11);
            colour = toEncoded(filmic(s.wall * (s.night ? 0.3 : 0.85) + screenColor * glow * 0.04));
        } else {
            Surface f;
            f.n = float3(0.0, 1.0, 0.0);
            f.albedo = float3(0.5);
            f.emit = float3(0.0);
            f.rough = 0.6;
            f.metal = 0.0;
            f.skin = 0.0;
            f.gloss = 1.0;
            bool plane = mat == matDesk || mat == matMat || (mat == matBezel && layerIndex == 0 && tHit == tGlass);
            int ownHand = -1, part = -1;
            float3 glass = float3(-1.0);
            if (!plane) f.n = normalAt(p, s, near, mat == matSkin ? 0.012 : 0.006);
            float3 shape = f.n;

            float detail = clamp(1.5 - pixel * 18.0, 0.0, 1.0);
            if (mat == matDesk) {
                float4 wood = walnut(p.xz, s.wood, detail);
                f.albedo = wood.rgb;
                f.rough = 0.4 + 0.25 * wood.w;
                f.gloss = 0.7;
                f.n = normalize(float3(0.0, 1.0, (noise2(float2(p.x * 0.8, p.z * 21.0)) - 0.5) * 0.05 * detail));
            } else if (mat == matMat) {
                // Felt: short fibres, and a turned, stitched edge.
                float nap = noise2(p.xz * 31.0) * 0.5 + noise2(p.xz * float2(73.0, 61.0)) * 0.5;
                f.albedo = s.matColor * (0.78 + 0.4 * nap);
                f.rough = 0.95;
                f.gloss = 0.25;
                f.n = normalize(float3(noise2(p.xz * 27.0) - 0.5, 3.2, noise2(p.xz * 27.0 + 40.0) - 0.5));
                float inside = -matOutline(p.xz);
                f.n = normalize(f.n + float3(sign(p.x - 9.35), 0.0, 0.0) * 0.7 * smoothstep(0.09, 0.0, inside) * step(abs(p.z - 0.6), 5.5)
                                    + float3(0.0, 0.0, sign(p.z - 0.6)) * 0.7 * smoothstep(0.09, 0.0, inside) * step(abs(p.x - 9.35), 11.9));
                float runs = abs(p.z - 0.6) - 5.6 > abs(p.x - 9.35) - 12.0 ? p.x : p.z;
                float stitch = smoothstep(0.045, 0.015, abs(inside - 0.36)) * smoothstep(0.5, 0.4, abs(fract(runs * 2.2) - 0.5) + 0.12);
                f.albedo = mix(f.albedo * (1.0 - 0.35 * smoothstep(0.12, 0.0, abs(inside - 0.36))), s.accent * 0.75, stitch * 0.85);
                // Its edge shares a pixel with the wood.
                if (inside < pixel * 1.5) f.albedo = mix(walnut(p.xz, s.wood, detail).rgb * 0.5, f.albedo, clamp(inside / (pixel * 1.5), 0.0, 1.0));
            } else if (mat == matCase) {
                f.albedo = s.caseColor;
                bool plastic = s.rig == 1 || s.rig == 4;
                f.rough = plastic ? 0.5 : 0.36;
                f.metal = plastic ? 0.0 : 0.8;
                float above = p.y - plateY(p.z, s);
                bool inWell = abs(p.x - 8.0) < 8.13 && abs(p.z - 2.5) < 2.63 && above < 0.08;
                if (s.rig == 3 && !inWell && f.n.y > 0.9) {
                    // The trackpad: glass set flush into the palm rest.
                    float pad = roundRect(p.xz - float2(8.0, -2.95), float2(3.5, 2.1), 0.3);
                    f.albedo *= 1.0 - 0.07 * smoothstep(0.02, -0.02, pad) - 0.35 * smoothstep(0.035, 0.0, abs(pad));
                    f.rough = mix(f.rough, 0.2, smoothstep(0.02, -0.02, pad));
                }
                if (inWell) {
                    // The plate under the caps, lit by whatever is under each key.
                    f.albedo = s.caseColor * 0.2;
                    f.metal = 0.0;
                    f.rough = 0.7;
                    int row = int(clamp(floor(p.z), 0.0, 4.0));
                    int here = int(s.lookup[row * 64 + int(clamp(floor(p.x * 4.0), 0.0, 63.0))]);
                    float level = s.keys[here * keyStride + 4];
                    float3 light = mix(s.accent, spectrumColor(p.x / 16.0 + p.z * 0.05 - s.time * 0.1), s.spectrum);
                    f.emit = light * s.backlight * (0.3 + 1.5 * level);
                } else {
                    f.n = normalize(f.n + (noise3(p * 60.0) - 0.5) * 0.03);
                }
            } else if (mat == matCap) {
                int at = spot.id * keyStride;
                float x = s.keys[at], width = s.keys[at + 1], row = s.keys[at + 2], level = s.keys[at + 4];
                // The cap's face and its legend come from the artwork.
                float2 uv = float2(p.x / boardWidth, 1.0 - p.z / boardDepth);
                float2 face = capArt.xy + uv * capArt.zw;
                float2 middle = capArt.xy + float2((x + width * 0.5) / boardWidth, 1.0 - (row + 0.82) / boardDepth) * capArt.zw;
                // Its top faces up and is high: the crease along its foot faces up too.
                float above = p.y - plateY(p.z, s) + s.travel * s.keys[at + 3];
                float top = smoothstep(0.55, 0.75, f.n.y) * smoothstep(0.4, 0.6, above / s.capHeight);
                f.albedo = mix(toLinear(float3(layer.sample(middle).rgb)), toLinear(float3(layer.sample(face).rgb)), top);
                f.rough = 0.5;
                f.n = normalize(f.n + (float3(noise3(p * 34.0), 0.5, noise3(p * 34.0 + 7.0)) - 0.5) * 0.05 * clamp(1.6 - pixel * 45.0, 0.25, 1.0));
                float3 light = mix(s.accent, spectrumColor((x + width * 0.5) / 16.0 + row * 0.05 - s.time * 0.1), s.spectrum);
                float legend = float(layer.sample(legendArt.xy + uv * legendArt.zw).r);
                // Legends shine through, and light from the plate climbs the cap's skirt.
                f.emit = light * s.backlight * (legend * top * (0.8 + 2.4 * level) * mix(0.25, 1.2, s.spectrum)
                                                + (1.0 - top) * (0.14 + 1.1 * level) * exp(-(p.y - plateY(p.z, s)) * 4.6));
                f.albedo *= 1.0 + 0.25 * level * s.backlight;
                // Little light finds its way down between the caps.
                f.albedo *= mix(0.12, 1.0, smoothstep(0.0, 0.85, (p.y - plateY(p.z, s)) / s.capHeight));
            } else if (mat == matSkin) {
                ownHand = spot.id;
                skin(p, ownHand, s, pixel, f, part);
            } else if (mat == matSleeve) {
                ownHand = spot.id;
                part = 6;
                f.albedo = s.sleeve * (0.8 + 0.3 * noise3(p * 38.0));
                f.rough = 0.95;
                f.gloss = 0.2;
            } else if (mat == matBezel || mat == matStand) {
                f.albedo = s.rig == 1 ? float3(0.012) : (s.night ? float3(0.07, 0.072, 0.08) : float3(0.6, 0.61, 0.64));
                f.rough = 0.4;
                f.metal = mat == matStand && s.rig != 1 ? 0.8 : 0.0;
                if (s.rig == 3) { f.albedo = mat == matStand ? s.caseColor * 0.5 : float3(0.02); f.metal = mat == matStand ? 0.75 : 0.0; }
                if (s.rig == 4) { f.albedo = mat == matStand ? s.caseColor : s.caseColor * 0.3; f.metal = 0.0; f.rough = 0.6; }
                if (s.rig == 4 && mat == matStand && f.n.z < -0.8 && p.y < s.panelOrigin.y) {
                    // The machine under the tube: a floppy slot, its light, and vents.
                    float2 q = p.xy - float2(s.panelOrigin.x, s.panelOrigin.y * 0.55);
                    float slot = roundRect(q - float2(6.4, 0.1), float2(2.6, 0.13), 0.06);
                    float bay = roundRect(q - float2(6.4, 0.05), float2(3.1, 0.62), 0.1);
                    float vents = max(abs(fract(q.x * 2.4) - 0.5) / 2.4 - 0.075, roundRect(q + float2(7.0, 0.0), float2(2.6, 0.62), 0.05));
                    f.albedo *= 1.0 - 0.3 * smoothstep(0.05, 0.0, abs(bay)) - 0.65 * smoothstep(0.03, -0.03, vents);
                    f.albedo = mix(f.albedo, float3(0.012), smoothstep(0.03, -0.03, slot));
                    f.emit = float3(0.1, 0.9, 0.25) * 1.6 * smoothstep(0.03, -0.03, roundRect(q - float2(8.9, -0.34), float2(0.17, 0.06), 0.03));
                }
                if (plane) {
                    f.n = float3(0.0, sin(s.panelTilt), -cos(s.panelTilt));
                    float2 q = onPanel;
                    float2 inset = float2(s.panelSize.x * 0.5 - 0.22 - abs(q.x), min(q.y - 0.3, s.panelSize.y - 0.22 - q.y));
                    if (min(inset.x, inset.y) > 0.0) {
                        float3 c = shown(q, s, layer, terminalArt);
                        if (s.rig == 4) {
                            // A tube: scan lines, and dimmer toward its corners.
                            float2 fromMiddle = float2(q.x / (s.panelSize.x * 0.5), (q.y - s.panelSize.y * 0.5) / (s.panelSize.y * 0.5));
                            c *= (0.82 + 0.18 * sin(q.y * 38.0)) * (1.0 - 0.3 * dot(fromMiddle, fromMiddle));
                            c += s.foreground * 0.012;
                        }
                        glass = c;
                    }
                }
            } else if (mat == matMug) {
                float3 inCup = p - mugPlace;
                float wet = smoothstep(2.4, 2.32, inCup.y) * step(length(inCup.xz), 1.2);
                f.albedo = mix(s.mug, float3(0.05, 0.022, 0.012), wet);
                f.rough = 0.3;
                // The rootshell hash, glazed onto the side that faces the chair.
                float3 q = p - mugPlace - float3(0.0, 1.45, 0.0);
                if (q.z < 0.0 && length(q.xz) > 1.2) {
                    float2 m = float2(atan2(q.x, -q.z) * 1.3, q.y);
                    float lean = 0.16;
                    float bars = min(abs(abs(m.y) - 0.27), abs(abs(m.x - m.y * lean) - 0.27));
                    float inside = max(abs(m.x - m.y * lean) - 0.74, abs(m.y) - 0.7);
                    float mark = smoothstep(0.1, 0.07, bars) * smoothstep(0.02, -0.02, inside);
                    f.albedo = mix(f.albedo, float3(0.92, 0.9, 0.87), mark);
                }
            } else if (mat == matCoffee) {
                f.albedo = float3(0.05, 0.022, 0.012);
                f.rough = 0.08;
            } else if (mat == matMouse) {
                float3 q = p - mousePlace;
                f.albedo = s.rig == 1 ? float3(0.022) : (s.rig == 4 ? s.caseColor : (s.rig == 2 ? float3(0.75) : s.caseColor * 0.9));
                f.rough = s.rig == 4 ? 0.6 : 0.34;
                // The seam between its two buttons, and the wheel in it.
                float seam = smoothstep(0.035, 0.0, abs(q.x)) * step(0.3, q.z);
                float split = smoothstep(0.03, 0.0, abs(q.z - 0.3));
                f.albedo *= 1.0 - 0.6 * max(seam, split);
                float wheel = smoothstep(0.02, -0.02, max(abs(q.x) - 0.1, abs(q.z - 1.1) - 0.3));
                f.albedo = mix(f.albedo, float3(0.03), wheel);
                if (s.rig == 1) f.emit = spectrumColor(0.6 - s.time * 0.1) * (wheel * 1.2 + smoothstep(0.25, 0.0, q.y) * 0.5);
            }

            if (glass.x >= 0.0) {
                // The glass keeps the theme's own colours, under a faint reflection of the room.
                float3 r = reflect(rd, f.n);
                float sheen = pow(1.0 - max(dot(f.n, v), 0.0), 5.0) * 0.5 + 0.02;
                colour = toEncoded(glass * (s.night ? 1.12 : 1.0) + room(r, 0.35, s, lamp) * sheen * (s.night ? 0.5 : 0.2));
            } else {
                float ao = plane && !near ? 1.0 : occlusion(p, shape, s, near);
                if (mat != matSkin && mat != matSleeve) ao *= handOcclusion(p, shape, s, -1);
                float soft = s.night ? 4.0 : 2.8;
                float3 start = p + shape * 0.05;
                float shadow = handShadow(start, lamp.dir, s, ownHand, part, soft);
                bool onBoard = mat == matCap || mat == matCase;
                if (shadow > 0.0 && (onBoard || ((mat == matMat || mat == matDesk) && caseOutline(p.xz, s) < 1.6))) shadow *= boardShadow(start, lamp.dir, s, soft * 1.6);
                if (mat != matMug && mat != matCoffee) shadow *= boneShadow(start, lamp.dir, mugPlace + float3(0.0, 0.5, 0.0), float3(0.0, 1.9, 0.0), 1.25, soft);
                if (s.rig != 3 && mat != matMouse) shadow *= boneShadow(start, lamp.dir, mousePlace + float3(0.0, 0.05, -0.9), float3(0.0, 0.0, 1.8), 0.85, soft);

                // The lamp. Skin takes light around its edges, red furthest.
                float nl = dot(f.n, lamp.dir), nlSoft = dot(shape, lamp.dir);
                float3 wrap = f.skin * float3(0.34, 0.17, 0.11);
                float3 lampDiffuse = clamp((mix(nl, nlSoft, f.skin * float3(0.75, 0.35, 0.2)) + wrap) / (1.0 + wrap), 0.0, 1.0);
                float3 lampShade = mix(float3(shadow), pow(float3(shadow), float3(0.7, 0.95, 1.05)), f.skin);
                float3 light = lamp.color * lampDiffuse * lampShade;

                // The screen, a wide light close by: aim for the part of it nearest the point.
                float3 q0 = panelSpace(p, s), qn = f.n;
                qn.yz = rot(-s.panelTilt) * qn.yz;
                float3 aim = float3(clamp(q0.x, -s.panelSize.x * 0.4, s.panelSize.x * 0.4), s.panelSize.y * 0.36, -0.2) - q0;
                float aim2 = dot(aim, aim);
                aim /= sqrt(aim2);
                float facing = clamp((dot(qn, aim) + 0.25 + 0.2 * f.skin) / (1.25 + 0.2 * f.skin), 0.0, 1.0);
                light += screenColor * facing * clamp(aim.z + 0.25, 0.0, 1.0) * 30.0 / (aim2 + 30.0) * mix(0.35, 1.0, ao);

                // The room itself, and light off the desk from below.
                float3 sky = s.night ? s.wall * 1.1 + float3(0.025, 0.028, 0.042) : float3(0.5, 0.57, 0.68) * 0.78;
                float3 bounce = s.night ? s.wood * 0.1 + 0.01 : s.wood * 0.34 + 0.05;
                float3 ambient = mix(bounce, sky, f.n.y * 0.5 + 0.5);
                // Skin beside skin is lit by it, and light between fingers has been through them.
                ambient += f.skin * (s.night ? float3(0.05, 0.026, 0.018) : float3(0.12, 0.07, 0.05));
                light += ambient * mix(float3(ao), pow(float3(ao), float3(0.6, 0.95, 1.05)), f.skin);
                float3 diffuse = f.albedo * (1.0 - f.metal) * light;

                // Reflections: the room, the lamp, and the screen where the surface can see it.
                float3 r = reflect(rd, f.n);
                float nv = max(dot(f.n, v), 0.001);
                float3 f0 = mix(float3(f.skin > 0.0 ? 0.028 : 0.04), f.albedo, f.metal);
                float3 fresnel = f0 + (max(float3(1.0 - f.rough), f0) - f0) * pow(1.0 - nv, 5.0);
                float3 h = normalize(lamp.dir + v);
                float a = f.rough * f.rough, a2 = a * a, nh = max(dot(f.n, h), 0.0);
                float dn = nh * nh * (a2 - 1.0) + 1.0;
                float spec = a2 / (3.1416 * dn * dn) * clamp(nl, 0.0, 1.0) * shadow * 0.25 / max(0.25 * (nv + 0.3), 0.06);
                float3 qd = r;
                qd.yz = rot(-s.panelTilt) * qd.yz;
                float reach = qd.z > 0.001 ? (-0.2 - q0.z) / qd.z : -1.0;
                float3 mirror = float3(0.0);
                if (reach > 0.0) {
                    float3 at = q0 + qd * reach;
                    float2 inside = float2(s.panelSize.x * 0.5 - abs(at.x), min(at.y, s.panelSize.y - at.y));
                    float blur = 0.3 + f.rough * reach * 0.6;
                    mirror = screenColor * smoothstep(-blur, blur, inside.x) * smoothstep(-blur, blur, inside.y) * (1.0 - 0.7 * f.rough);
                }
                float3 reflected = room(r, f.rough, s, lamp) * mix(0.25, 1.0, ao) * (1.0 - 0.6 * f.rough) + lamp.color * spec + mirror * ao;
                float3 c = diffuse + fresnel * reflected * f.gloss + f.emit;

                // The keys' light on what is above and around the board.
                if (s.backlight > 0.0 && !onBoard) {
                    float3 glow = mix(s.accent, spectrumColor(p.x / 16.0 - s.time * 0.1), s.spectrum);
                    float away = length(max(abs(p.xz - float2(8.0, 2.5)) - float2(8.0, 2.5), 0.0));
                    float under = ownHand >= 0 ? clamp(0.45 - shape.y, 0.0, 1.0) * exp(-max(p.y - 1.4, 0.0) * 1.1) * exp(-away * 0.9) * 0.9
                                               : exp(-away * 1.5) * clamp(1.2 - p.y, 0.0, 1.0) * 0.35;
                    c += f.albedo * glow * s.backlight * under;
                }
                colour = toEncoded(filmic(c * (s.night ? 0.62 : 0.46)));
            }
        }
        result = mix(result, colour, weight);
    }

    // Steam off the coffee, drawn on an upright sheet through the cup.
    float tSteam = (mugPlace.z - ro.z) / rd.z;
    float3 wisp = ro + rd * tSteam - mugPlace - float3(0.0, 2.6, 0.0);
    if (tSteam > 0.0 && tSteam < tSolid && wisp.y > 0.0 && wisp.y < 7.0 && abs(wisp.x) < 2.5) {
        float x = wisp.x + sin(wisp.y * 0.95 - s.time * 0.9) * 0.14 * wisp.y * 0.6 - 0.05 * wisp.y;
        float curl = noise2(float2(x * 1.9 + 40.0, wisp.y * 0.75 - s.time * 0.85 + 40.0)) * noise2(float2(x * 3.6 + 9.0, wisp.y * 1.3 - s.time * 1.2 + 300.0));
        float body = exp(-x * x / (0.35 + 0.12 * wisp.y)) * smoothstep(0.0, 1.1, wisp.y) * smoothstep(7.0, 1.5, wisp.y);
        result = mix(result, s.night ? float3(0.86, 0.8, 0.76) : float3(1.0), saturate(smoothstep(0.08, 0.5, curl) * body * (s.night ? 0.34 : 0.5)));
    }

    // Darker corners, as a lens leaves them.
    float2 fromCentre = (position - size * 0.5) / size.y;
    result *= 1.0 - 0.16 * dot(fromCentre, fromCentre) * (s.night ? 1.6 : 0.6);
    return half4(half3(dithered(result, position)), 1);
}
