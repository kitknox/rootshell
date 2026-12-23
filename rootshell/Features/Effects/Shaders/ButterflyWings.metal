// ButterflyWings.metal
// rootshell
// Paints one butterfly's wings into pictures when it is invited, so a frame
// only has to read them. The first pass measures distances to the outline and
// veins; the second lays pigment by species on both faces.

#include "ButterflyShared.h"

/// Distance from p to a segment, and how far along it the nearest point lies.
static float2 bfSegment(float2 p, float2 a, float2 b) {
    float2 d = b - a;
    float t = saturate(dot(p - a, d) / max(dot(d, d), 1e-9));
    return float2(length(p - a - d * t), t);
}

kernel void butterflyWingFields(texture2d<float, access::write> fieldA [[texture(0)]],
                                texture2d<float, access::write> fieldB [[texture(1)]],
                                constant BFPlan &plan [[buffer(0)]],
                                constant float2 *outline [[buffer(1)]],
                                constant float4 *veins [[buffer(2)]],
                                constant float2 *veinWidths [[buffer(3)]],
                                uint2 id [[thread_position_in_grid]]) {
    float2 size = float2(fieldA.get_width(), fieldA.get_height());
    float2 p = plan.origin + (float2(id) + 0.5) / size * plan.extent;

    float edge = 1e3, margin = 1e3, costa = 1e3, trail = 1e3, along = 0, run = 0;
    bool inside = false;
    for (int i = 0; i < plan.outlineCount; i++) {
        float2 a = outline[i], b = outline[(i + 1) % plan.outlineCount];
        float2 d = bfSegment(p, a, b);
        edge = min(edge, d.x);
        if (i < plan.marginStart) {
            costa = min(costa, d.x);
        } else if (i < plan.marginEnd) {
            float piece = length(b - a);
            if (d.x < margin) { margin = d.x; along = run + piece * d.y; }
            run += piece;
        } else {
            trail = min(trail, d.x);
        }
        if ((a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) { inside = !inside; }
    }
    float vein = 1e3;
    for (int i = 0; i < plan.veinCount; i++) {
        float2 d = bfSegment(p, veins[i].xy, veins[i].zw);
        vein = min(vein, d.x - mix(veinWidths[i].x, veinWidths[i].y, d.y));
    }
    int cell = 0;
    while (cell < 6 && along > plan.ends[cell + 1]) { cell++; }
    float width = plan.ends[cell + 1] - plan.ends[cell];
    float across = saturate((along - plan.ends[cell]) / max(width, 1e-4));
    fieldA.write(float4(inside ? -edge : edge, vein, margin, costa), id);
    fieldB.write(float4(float(cell) + min(across, 0.999), width, trail, along / plan.marginLength), id);
}

// MARK: - Pigment

/// Everything known about one spot on a wing.
struct BFSpot {
    float2 p;        // wing coordinates
    float edge, vein, margin, costa, trail;
    int cell;        // space between two veins, counted from the wingtip
    float across;    // 0...1 between them
    float width;
    float along;     // 0...1 down the outer edge
    float aa;
};

struct BFPaint {
    float3 color;
    float sheen;     // share of structural colour
    float opacity;
};

static float bfBelow(BFSpot s, float d, float w) { return smoothstep(w + s.aa, w - s.aa, d); }
static float bfSoft(float d, float w, float softness) { return smoothstep(w + softness, w - softness, d); }

/// Dots centred between the veins, `depth` in from the outer edge.
static float bfDots(BFSpot s, float depth, float radius, float offset) {
    float2 q = float2((abs(s.across - 0.5) - offset) * s.width, s.margin - depth);
    return bfBelow(s, length(q), radius);
}

/// Crescents between the veins, opening toward the edge.
static float bfLunules(BFSpot s, float depth, float thick, float bow) {
    float x = (s.across - 0.5) * 2;
    float d = abs(s.margin - depth - bow * (1 - x * x)) - thick * (1 - x * x * x * x);
    return bfBelow(s, d, 0) * bfBelow(s, abs(x), 0.86);
}

static float bfEllipse(float2 p, float2 c, float2 r, float turn) {
    float2 d = p - c;
    float cs = cos(turn), sn = sin(turn);
    d = float2(cs * d.x + sn * d.y, -sn * d.x + cs * d.y);
    return (length(d / r) - 1) * min(r.x, r.y);
}

/// An eyespot: pale ring, dark ring, coloured iris, black pupil and its glint.
static void bfOcellus(thread BFPaint &o, BFSpot s, float2 c, float r, float3 ring, float3 iris, float3 dark, float3 glint) {
    float d = length((s.p - c) * float2(1.0, 0.92));
    o.color = mix(o.color, dark * 0.6, bfSoft(d, r, 0.010));
    o.color = mix(o.color, ring, bfSoft(d, r * 0.86, 0.005));
    o.color = mix(o.color, dark, bfSoft(d, r * 0.66, 0.005));
    o.color = mix(o.color, iris, bfSoft(d, r * 0.46, 0.008) * 0.55);
    o.color = mix(o.color, dark * 0.5, bfSoft(d, r * 0.33, 0.006));
    o.color = mix(o.color, glint, bfSoft(length(s.p - c - float2(-0.10, 0.10) * r), r * 0.13, 0.004));
    o.sheen = mix(o.sheen, 0, bfSoft(d, r, 0.01));
}

static BFPaint bfMonarch(BFSpot s, constant BFPigments &c, bool ventral) {
    BFPaint o = {c.ground.rgb, 0, 1};
    bool hind = c.hind != 0;
    float root = length(s.p);
    float3 pale = mix(c.ground.rgb, c.second.rgb, 0.75);
    if (ventral && hind) { o.color = pale; }
    else { o.color = mix(c.ground.rgb * 0.80, c.ground.rgb * 1.08, smoothstep(0.05, 0.6, root)); }
    // The long cells run lighter through their middles.
    o.color *= mix(0.90, 1.10, smoothstep(0.0, 0.05, s.vein));

    float black = bfBelow(s, s.vein, mix(0.0075, 0.013, smoothstep(0.30, 0.02, s.margin)) + (ventral ? 0.002 : 0));
    float band = hind ? 0.098 : mix(0.105, 0.085, s.along);
    band += 0.018 * pow(abs(s.across * 2 - 1), 3); // Black runs a little way up each vein.
    black = max(black, bfBelow(s, s.margin, band));
    black = max(black, bfBelow(s, s.costa, hind ? 0.0 : 0.022));
    black = max(black, bfBelow(s, s.trail, hind ? 0.006 : 0.024));
    if (!hind) {
        // The dark tip, with long windows let into it.
        float tip = dot(s.p - float2(0.565, 0.44), normalize(float2(0.72, 0.52)));
        float cap = smoothstep(-s.aa, s.aa, tip - 0.03 + 0.02 * sin(s.across * 6.28));
        black = max(black, cap);
        float window = 0;
        window = max(window, bfSoft(bfEllipse(s.p, float2(0.655, 0.555), float2(0.052, 0.016), 0.62), 0, 0.003));
        window = max(window, bfSoft(bfEllipse(s.p, float2(0.715, 0.515), float2(0.050, 0.017), 0.42), 0, 0.003));
        window = max(window, bfSoft(bfEllipse(s.p, float2(0.735, 0.455), float2(0.046, 0.018), 0.16), 0, 0.003));
        window = max(window, bfSoft(bfEllipse(s.p, float2(0.585, 0.565), float2(0.030, 0.010), 0.72), 0, 0.003));
        o.color = mix(o.color, mix(c.ground.rgb, c.second.rgb, 0.45), window);
        black *= 1 - window;
    }
    o.color = mix(o.color, c.dark.rgb, black);
    float dots = max(bfDots(s, 0.025, 0.0085, 0.24), bfDots(s, 0.058, 0.0105, 0.23));
    if (!hind) { dots = max(dots * smoothstep(0.0, 0.03, s.along), bfDots(s, 0.088, 0.013, 0.0) * step(s.along, 0.38)); }
    o.color = mix(o.color, c.light.rgb, dots);
    if (ventral && hind) {
        // White scales edge the black veins underneath.
        float frost = bfBelow(s, abs(s.vein - 0.019), 0.0035) * smoothstep(0.08, 0.16, s.margin);
        o.color = mix(o.color, c.light.rgb, frost * 0.55);
    }
    return o;
}

static BFPaint bfMorpho(BFSpot s, constant BFPigments &c, bool ventral) {
    BFPaint o;
    bool hind = c.hind != 0;
    float root = length(s.p);
    if (!ventral) {
        o.color = mix(c.ground.rgb * 0.45, c.ground.rgb, smoothstep(0.04, 0.40, root));
        o.color = mix(o.color, c.second.rgb, 0.55 * smoothstep(0.34, 0.72, root) * smoothstep(0.02, 0.16, s.margin));
        o.sheen = 1;
        o.opacity = 1;
        float dark = bfBelow(s, s.vein, 0.0015) * 0.45;
        float band;
        if (hind) {
            band = 0.052 + 0.020 * cos(s.across * 6.283);
            dark = max(dark, bfSoft(s.trail, 0.045, 0.03) * 0.9);
        } else {
            band = mix(0.150, 0.045, smoothstep(0.0, 0.62, s.along)) + 0.010 * cos(s.across * 6.283);
            dark = max(dark, bfSoft(s.costa, mix(0.012, 0.055, smoothstep(0.30, 0.85, s.p.x)), 0.008));
        }
        dark = max(dark, bfSoft(s.margin, band, 0.007));
        o.color = mix(o.color, c.dark.rgb, dark);
        o.sheen *= 1 - dark;
        float dots = bfDots(s, 0.020, 0.0065, 0.0);
        if (!hind) {
            dots = max(dots, bfSoft(bfEllipse(s.p, float2(0.835, 0.596), float2(0.026, 0.012), 0.1), 0, 0.004));
            dots = max(dots, bfDots(s, 0.070, 0.011, 0.0) * step(s.along, 0.40));
        }
        o.color = mix(o.color, c.light.rgb, dots * 0.92);
        return o;
    }
    // The underside is bark brown with wavy lines and a row of eyes.
    float grain = bfFbm(s.p * 26 + 3);
    o.color = c.accent.rgb * mix(0.72, 1.18, grain);
    o.sheen = 0;
    o.opacity = 1;
    float wave = s.margin + 0.010 * sin(s.across * 6.283) + 0.008 * (bfNoise(s.p * 20) - 0.5);
    o.color = mix(o.color, c.light.rgb * 0.62, bfSoft(abs(wave - 0.040), 0.0055, 0.004) * 0.8);
    o.color = mix(o.color, c.light.rgb * 0.50, bfSoft(abs(wave - 0.075), 0.004, 0.004) * 0.6);
    float swing = root - 0.34 - 0.022 * sin(atan2(s.p.y, s.p.x) * 11) - 0.05 * (bfNoise(s.p * 7) - 0.5);
    o.color = mix(o.color, c.light.rgb * 0.42, bfSoft(abs(swing), 0.007, 0.009) * 0.6 * smoothstep(0.2, 0.6, bfNoise(s.p * 16 + 9)));
    o.color = mix(o.color, c.dark.rgb, bfSoft(abs(swing + 0.026), 0.010, 0.014) * 0.35);
    o.color = mix(o.color, c.dark.rgb, bfSoft(abs(s.margin - 0.115 - 0.02 * sin(s.across * 6.283)), 0.010, 0.016) * 0.35);
    o.color *= mix(0.65, 1.0, smoothstep(0.0, 0.010, s.vein));
    float3 ring = float3(0.72, 0.47, 0.12), iris = float3(0.10, 0.13, 0.22);
    if (hind) {
        bfOcellus(o, s, float2(0.560, -0.115), 0.088, ring, iris, c.dark.rgb, c.light.rgb);
        bfOcellus(o, s, float2(0.500, -0.430), 0.068, ring, iris, c.dark.rgb, c.light.rgb);
        bfOcellus(o, s, float2(0.375, -0.530), 0.074, ring, iris, c.dark.rgb, c.light.rgb);
        bfOcellus(o, s, float2(0.255, -0.555), 0.050, ring, iris, c.dark.rgb, c.light.rgb);
    } else {
        bfOcellus(o, s, float2(0.735, 0.470), 0.058, ring, iris, c.dark.rgb, c.light.rgb);
        bfOcellus(o, s, float2(0.715, 0.225), 0.078, ring, iris, c.dark.rgb, c.light.rgb);
        bfOcellus(o, s, float2(0.690, 0.070), 0.055, ring, iris, c.dark.rgb, c.light.rgb);
    }
    return o;
}

static BFPaint bfGlasswing(BFSpot s, constant BFPigments &c, bool ventral) {
    BFPaint o = {c.sheen.rgb, 0.35, 0.10};
    bool hind = c.hind != 0;
    float dark = bfBelow(s, s.vein, 0.0010);
    float band = hind ? 0.052 : mix(0.090, 0.050, s.along);
    float rim = bfSoft(s.margin, band, 0.006);
    rim = max(rim, bfSoft(s.costa, hind ? 0.010 : 0.024, 0.005));
    rim = max(rim, bfSoft(s.trail, hind ? 0.012 : 0.026, 0.006));
    float root = bfSoft(length(s.p), 0.075, 0.03);
    float3 brown = mix(c.dark.rgb, c.ground.rgb, 0.06 + 0.20 * smoothstep(0.012, 0.045, s.margin));
    if (ventral) { brown = mix(brown, c.ground.rgb, 0.45); }
    o.color = mix(o.color, brown, max(max(dark, rim), root));
    o.opacity = max(o.opacity, max(max(dark * 0.94, rim), root));
    // A rust thread runs inside the dark edge.
    float rust = bfSoft(abs(s.margin - band * 0.56), 0.0085, 0.004) * bfSoft(abs(s.across - 0.5), 0.44, 0.05);
    o.color = mix(o.color, c.accent.rgb, rust * rim);
    if (!hind) {
        // The white sash across the tip.
        float sash = bfEllipse(s.p, float2(0.700, 0.360), float2(0.032, 0.155), 0.40);
        float white = bfSoft(sash, 0, 0.010) * (1 - bfSoft(s.margin, 0.07, 0.01));
        float around = bfSoft(sash, 0.028, 0.012);
        o.color = mix(o.color, mix(c.dark.rgb, c.ground.rgb, 0.35), around * (1 - white) * 0.95);
        o.opacity = max(o.opacity, around * 0.93);
        o.color = mix(o.color, c.light.rgb, white);
        o.opacity = max(o.opacity, white * 0.88);
        float tip = bfSoft(dot(float2(0.815, 0.44) - s.p, normalize(float2(0.80, 0.35))), 0.0, 0.02);
        o.color = mix(o.color, brown, tip * (1 - white) * 0.85);
        o.opacity = max(o.opacity, tip * 0.9);
        o.color = mix(o.color, c.light.rgb, bfDots(s, 0.034, 0.008, 0.0) * step(s.along, 0.55));
    }
    o.sheen = 0.35 * (1 - saturate(max(rim, dark)));
    return o;
}

static BFPaint bfSwallowtail(BFSpot s, constant BFPigments &c, bool ventral) {
    BFPaint o = {c.ground.rgb, 0, 1};
    bool hind = c.hind != 0;
    float3 pale = mix(c.ground.rgb, c.second.rgb, ventral ? 0.75 : 0.30);
    o.color = mix(c.ground.rgb * 0.86, pale, smoothstep(0.02, 0.6, length(s.p)));
    o.color *= mix(0.94, 1.05, smoothstep(0, 0.06, s.vein));
    float black = bfBelow(s, s.vein, 0.0012) * smoothstep(0.24, 0.12, s.margin);
    if (hind) {
        // One stripe carries on from the forewing down to the corner.
        float x = s.p.x - mix(0.155, 0.255, saturate(-s.p.y / 0.55));
        black = max(black, bfSoft(abs(x), mix(0.030, 0.012, saturate(-s.p.y / 0.5)), 0.004) * step(-0.56, s.p.y));
        black = max(black, bfSoft(s.trail, 0.030, 0.008));
        float band = 0.150 + 0.018 * cos(s.across * 6.283);
        float tail = bfSoft(s.p.y, -0.62, 0.02);
        float dark = max(max(bfSoft(s.margin, band, 0.006), tail), bfSoft(length((s.p - float2(0.46, -0.60)) * float2(1, 0.8)), 0.085, 0.01));
        black = max(black, dark);
        o.color = mix(o.color, c.dark.rgb, black);
        // Blue dust, then the pale crescents, then the corner's orange.
        float dust = bfSoft(abs(s.margin - 0.105), 0.030, 0.022) * bfSoft(abs(s.across - 0.5), 0.33, 0.14) * (1 - tail);
        dust *= mix(0.45, 1.0, bfNoise(s.p * 110)) * smoothstep(0.05, 0.30, s.along);
        o.color = mix(o.color, c.sheen.rgb, dust * 0.9);
        o.sheen = dust * 0.7;
        o.color = mix(o.color, c.second.rgb, bfLunules(s, 0.026, 0.0145, 0.016) * (1 - tail));
        o.color = mix(o.color, c.accent.rgb, bfSoft(bfEllipse(s.p, float2(0.215, -0.585), float2(0.042, 0.026), -0.25), 0, 0.008));
        o.color = mix(o.color, c.accent.rgb, bfSoft(bfEllipse(s.p, float2(0.505, -0.045), float2(0.040, 0.020), -0.75), 0, 0.008) * 0.85);
        return o;
    }
    // Four stripes hang from the front edge, each shorter than the last.
    float2 q = s.p;
    float lean = q.x - 0.34 * q.y;
    float4 at = float4(0.085, 0.265, 0.420, 0.560);
    float4 reach = float4(1.0, 0.44, 0.25, 0.15);
    for (int i = 0; i < 4; i++) {
        float down = s.costa / reach[i];
        float w = mix(0.030, 0.006, saturate(down)) * (i == 0 ? 1.15 : 1.0);
        float line = abs(lean - at[i] - 0.012 * sin(q.y * 9 + float(i)));
        black = max(black, bfSoft(line, w, 0.004) * bfSoft(down, 0.97, 0.05));
    }
    black = max(black, bfSoft(s.costa, 0.020, 0.004));
    float band = mix(0.118, 0.098, s.along) + 0.014 * cos(s.across * 6.283);
    black = max(black, bfSoft(s.margin, band, 0.005));
    o.color = mix(o.color, c.dark.rgb, black);
    float row = bfSoft(length(float2((s.across - 0.5) * s.width * 0.52, s.margin - 0.044)), 0.0155, 0.003);
    o.color = mix(o.color, c.second.rgb, row * smoothstep(0.0, 0.05, s.along));
    return o;
}

static BFPaint bfPeacock(BFSpot s, constant BFPigments &c, bool ventral) {
    BFPaint o = {c.ground.rgb, 0, 1};
    bool hind = c.hind != 0;
    if (ventral) {
        // Folded, it is a dead leaf: near black with fine ripples.
        float ripple = sin(s.margin * 150 + 9 * bfFbm(s.p * 11)) * 0.5 + 0.5;
        o.color = mix(c.dark.rgb * 1.5, c.accent.rgb * 0.30, ripple * 0.6 * bfFbm(s.p * 18 + 2));
        o.color = mix(o.color, c.accent.rgb * 0.45, bfSoft(abs(length(s.p) - 0.47 - 0.07 * (bfFbm(s.p * 9) - 0.5)), 0.005, 0.012) * 0.55);
        o.color *= mix(0.6, 1.0, smoothstep(0, 0.012, s.vein));
        return o;
    }
    float3 smoke = mix(c.dark.rgb, c.accent.rgb, 0.42);
    o.color = mix(c.ground.rgb * 0.62, c.ground.rgb, smoothstep(0.05, 0.38, length(s.p)));
    o.color *= mix(0.80, 1.06, smoothstep(0, 0.035, s.vein));
    float edge = bfSoft(s.margin, 0.058 + 0.010 * cos(s.across * 6.283), 0.014);
    o.color = mix(o.color, smoke * mix(0.8, 1.2, bfNoise(s.p * 60)), edge);
    if (hind) {
        o.color = mix(o.color, smoke, bfSoft(s.trail, 0.10, 0.07) * 0.9);
        float2 e = s.p - float2(0.490, -0.150);
        float d = length(e * float2(1.04, 1.12));
        o.color = mix(o.color, c.light.rgb * 0.62, bfSoft(d, 0.142, 0.016));
        o.color = mix(o.color, c.dark.rgb, bfSoft(length(e * float2(1, 1.05) - float2(0.006, 0.004)), 0.104, 0.010));
        float iris = bfSoft(bfEllipse(e, float2(0.020, 0.030), float2(0.052, 0.034), 0.5), 0, 0.012);
        iris = max(iris, bfSoft(bfEllipse(e, float2(-0.022, -0.036), float2(0.034, 0.026), 0.2), 0, 0.012));
        o.color = mix(o.color, c.sheen.rgb, iris);
        o.sheen = iris;
        return o;
    }
    // Dark and cream blocks along the front edge.
    float front = bfSoft(s.costa, 0.13, 0.012);
    float block = max(bfSoft(abs(s.p.x - 0.27 - 0.2 * s.costa), 0.052, 0.007), bfSoft(abs(s.p.x - 0.485 - 0.35 * s.costa), 0.064, 0.007));
    o.color = mix(o.color, c.dark.rgb, front * block);
    o.color = mix(o.color, c.second.rgb, bfSoft(s.costa, 0.115, 0.010) * bfSoft(abs(s.p.x - 0.378 - 0.25 * s.costa), 0.040, 0.008) * 0.95);
    o.color = mix(o.color, c.second.rgb, bfSoft(s.costa, 0.115, 0.010) * bfSoft(abs(s.p.x - 0.592 - 0.30 * s.costa), 0.030, 0.008) * 0.95);
    o.color = mix(o.color, c.dark.rgb, bfSoft(s.costa, 0.010, 0.003));
    // The great eye.
    float2 e = s.p - float2(0.676, 0.462);
    float d = length(e * float2(1.24, 1.02));
    o.color = mix(o.color, c.second.rgb, bfSoft(d, 0.138, 0.010) * smoothstep(0.05, -0.04, e.x + 0.4 * e.y));
    o.color = mix(o.color, c.sheen.rgb * 0.75, bfSoft(d, 0.138, 0.010) * smoothstep(-0.02, 0.06, e.x + 0.4 * e.y));
    float heart = bfSoft(length((e - float2(-0.010, 0.0)) * float2(1.18, 1.0)), 0.092, 0.012);
    o.color = mix(o.color, mix(c.dark.rgb, c.ground.rgb * 0.55, smoothstep(0.02, 0.09, length(e))), heart);
    float iris = bfSoft(bfEllipse(e, float2(0.020, 0.006), float2(0.026, 0.048), 0.2), 0, 0.020);
    o.color = mix(o.color, c.sheen.rgb, iris * 0.9);
    o.sheen = iris;
    // White beads trail down from it.
    float2 beads[4] = {float2(0.725, 0.300), float2(0.715, 0.222), float2(0.705, 0.150), float2(0.690, 0.082)};
    for (int i = 0; i < 4; i++) { o.color = mix(o.color, c.light.rgb, bfSoft(length(s.p - beads[i]), 0.0125 - 0.0012 * float(i), 0.003)); }
    return o;
}

static BFPaint bfAdmiral(BFSpot s, constant BFPigments &c, bool ventral) {
    BFPaint o = {c.dark.rgb, 0, 1};
    bool hind = c.hind != 0;
    float bronze = smoothstep(0.42, 0.05, length(s.p)) * (0.6 + 0.4 * bfNoise(s.p * 40));
    o.color = mix(c.dark.rgb, c.accent.rgb * 0.40, bronze);
    float3 mottle = mix(c.dark.rgb * 1.6, c.accent.rgb * 0.62, bfFbm(s.p * 22 + 5));
    if (ventral) { o.color = mix(mottle, o.color, hind ? 0.0 : 0.45); }
    o.color *= mix(0.72, 1.0, smoothstep(0, 0.010, s.vein));
    if (hind) {
        float band = bfSoft(abs(s.margin - 0.062), 0.046, 0.005) * smoothstep(0.03, 0.14, s.along);
        o.color = mix(o.color, ventral ? mix(mottle, c.second.rgb, 0.35) : c.ground.rgb, band);
        o.color = mix(o.color, c.dark.rgb, bfDots(s, 0.068, 0.0165, 0.0) * band);
        float blue = bfSoft(length((s.p - float2(0.225, -0.565)) * float2(0.8, 1.3)), 0.026, 0.008);
        o.color = mix(o.color, c.sheen.rgb, blue);
        o.sheen = blue;
        o.color = mix(o.color, c.light.rgb, bfBelow(s, s.margin, 0.007) * bfSoft(abs(s.across - 0.5), 0.27, 0.05) * 0.85);
        return o;
    }
    // The red sash from the middle of the front edge to the corner.
    float2 a = float2(0.365, 0.360), b = float2(0.735, 0.060), d = b - a;
    float t = dot(s.p - a, d) / dot(d, d);
    float bow = 0.055 * (1 - pow(2 * saturate(t) - 1, 2));
    float off = dot(s.p - a, normalize(float2(-d.y, d.x))) - bow;
    float ragged = 0.010 * (bfNoise(s.p * 34) - 0.5) + 0.006 * sin(s.across * 6.28);
    float sash = bfSoft(abs(off), 0.047 + ragged, 0.005) * smoothstep(-0.06, 0.0, t) * smoothstep(1.06, 1.0, t);
    o.color = mix(o.color, c.ground.rgb * mix(0.92, 1.08, bfNoise(s.p * 45)), sash);
    float white = bfSoft(bfEllipse(s.p, float2(0.605, 0.505), float2(0.022, 0.060), -0.62), 0, 0.005);
    white = max(white, bfSoft(length(s.p - float2(0.735, 0.560)), 0.0185, 0.004));
    white = max(white, bfSoft(length(s.p - float2(0.785, 0.510)), 0.0155, 0.004));
    white = max(white, bfSoft(length(s.p - float2(0.785, 0.445)), 0.0120, 0.004));
    white = max(white, bfSoft(length(s.p - float2(0.755, 0.390)), 0.0165, 0.004));
    o.color = mix(o.color, c.light.rgb, white);
    float hint = bfSoft(abs(s.margin - 0.030), 0.006, 0.004) * bfSoft(abs(s.across - 0.5), 0.36, 0.05) * step(s.along, 0.45);
    o.color = mix(o.color, c.sheen.rgb, hint * 0.8);
    o.color = mix(o.color, c.light.rgb, bfBelow(s, s.margin, 0.007) * bfSoft(abs(s.across - 0.5), 0.25, 0.05) * 0.85);
    return o;
}

static BFPaint bfBlue(BFSpot s, constant BFPigments &c, bool ventral) {
    BFPaint o = {c.ground.rgb, 0.55, 1};
    bool hind = c.hind != 0;
    float fringe = bfSoft(s.margin, 0.017, 0.004) * mix(0.72, 1.0, smoothstep(0.25, 0.6, abs(s.across * 2 - 1)));
    if (!ventral) {
        o.color = mix(c.ground.rgb * 0.82, c.second.rgb, 0.35 * smoothstep(0.1, 0.7, length(s.p)));
        o.color *= mix(0.86, 1.03, smoothstep(-0.002, 0.006, s.vein));
        float line = bfSoft(s.margin, 0.034, 0.006);
        o.color = mix(o.color, c.dark.rgb, line);
        o.color = mix(o.color, c.dark.rgb, bfSoft(s.costa, 0.008, 0.003) * 0.8);
        if (hind) { o.color = mix(o.color, c.dark.rgb, bfDots(s, 0.048, 0.0135, 0.0) * 0.75); }
        o.color = mix(o.color, c.light.rgb, fringe * 0.95);
        o.sheen *= 1 - max(line, fringe);
        return o;
    }
    // Underneath: soft grey-brown, ringed dots, orange crescents.
    o.sheen = 0;
    o.color = mix(c.light.rgb * 0.62, c.accent.rgb, 0.22) * mix(0.93, 1.05, bfNoise(s.p * 70));
    o.color = mix(o.color, mix(o.color, c.ground.rgb, 0.55), smoothstep(0.26, 0.04, length(s.p)));
    float ring = 0, dot = 0;
    ring = max(ring, bfDots(s, 0.170 + 0.025 * sin(float(s.cell) * 2.1), 0.0285, 0.0));
    dot = max(dot, bfDots(s, 0.170 + 0.025 * sin(float(s.cell) * 2.1), 0.0165, 0.0));
    float2 spots[4] = {float2(0.42, 0.29), float2(0.26, 0.10), float2(0.24, -0.04), float2(0.19, -0.23)};
    for (int i = hind ? 2 : 0; i < (hind ? 4 : 2); i++) {
        ring = max(ring, bfBelow(s, length(s.p - spots[i]), 0.030));
        dot = max(dot, bfBelow(s, length(s.p - spots[i]), 0.0175));
    }
    o.color = mix(o.color, c.light.rgb, ring);
    o.color = mix(o.color, c.dark.rgb, dot);
    float strength = hind ? 1.0 : 0.65;
    o.color = mix(o.color, c.dark.rgb, bfLunules(s, 0.078, 0.0065, 0.012) * strength);
    o.color = mix(o.color, float3(0.80, 0.20, 0.03), bfLunules(s, 0.058, 0.0145, 0.012) * strength);
    o.color = mix(o.color, c.dark.rgb, bfDots(s, 0.040, 0.0105, 0.0) * strength);
    o.color = mix(o.color, c.dark.rgb, bfSoft(abs(s.margin - 0.019), 0.0022, 0.002) * 0.8);
    o.color = mix(o.color, c.light.rgb, fringe);
    return o;
}

kernel void butterflyWingPaint(texture2d<float, access::read> fieldA [[texture(0)]],
                               texture2d<float, access::read> fieldB [[texture(1)]],
                               texture2d_array<float, access::write> pigment [[texture(2)]],
                               texture2d_array<float, access::write> relief [[texture(3)]],
                               constant BFPlan &plan [[buffer(0)]],
                               constant BFPigments &c [[buffer(1)]],
                               uint2 id [[thread_position_in_grid]]) {
    int2 size = int2(fieldA.get_width(), fieldA.get_height()), at = int2(id);
    float2 texel = plan.extent / float2(size);
    float4 a = fieldA.read(id), b = fieldB.read(id);
    BFSpot s;
    s.p = plan.origin + (float2(id) + 0.5) * texel;
    s.edge = a.x; s.vein = a.y; s.margin = a.z; s.costa = a.w;
    s.cell = int(b.x); s.across = fract(b.x); s.width = b.y; s.trail = b.z; s.along = b.w;
    s.aa = 0.75 * max(texel.x, texel.y);
    // Outside, keep the edge's colour so blurred copies don't darken.
    if (s.edge > 0) { s.margin = max(0.0, s.margin - s.edge); s.costa = max(0.0, s.costa - s.edge); s.trail = max(0.0, s.trail - s.edge); }

    // Veins stand proud of a membrane that buckles between them.
    auto height = [&](int2 q) {
        float v = fieldA.read(uint2(clamp(q, int2(0), size - 1))).y;
        return 0.0026 * exp(-pow(max(v, 0.0) / 0.007, 2)) + 0.0050 * (1 - exp(-max(v, 0.0) / 0.028));
    };
    float2 slope = float2(height(at + int2(1, 0)) - height(at - int2(1, 0)), height(at + int2(0, 1)) - height(at - int2(0, 1))) / (2 * texel);

    // Rows of scales: a fine shingle across the wing, plus stray worn ones.
    float2 radial = normalize(s.p + float2(0.02, 0.0));
    float rows = 0.5 + 0.5 * sin(dot(s.p, radial) * 620 + 5 * bfNoise(s.p * 45));
    float worn = bfNoise(s.p * 170 + float(c.seed & 63));
    float dust = 1 + 0.06 * (rows - 0.5) + 0.13 * (worn - 0.5) + 0.10 * (bfFbm(s.p * 9 + float(c.seed & 31)) - 0.47);

    for (int face = 0; face < 2; face++) {
        bool ventral = face == 1;
        BFPaint o;
        switch (c.species) {
            case 0: o = bfMonarch(s, c, ventral); break;
            case 1: o = bfMorpho(s, c, ventral); break;
            case 2: o = bfGlasswing(s, c, ventral); break;
            case 3: o = bfSwallowtail(s, c, ventral); break;
            case 4: o = bfPeacock(s, c, ventral); break;
            case 5: o = bfAdmiral(s, c, ventral); break;
            default: o = bfBlue(s, c, ventral); break;
        }
        // Soft hair near the body.
        float hair = smoothstep(0.24, 0.02, length(s.p)) * mix(0.35, 1.0, bfNoise(float2(atan2(s.p.y, s.p.x) * 24, length(s.p) * 11)));
        o.color = mix(o.color, o.color * 0.60, hair * 0.75);
        o.color *= dust;
        uint slice = uint(c.hind * 2 + face);
        pigment.write(float4(bfEncode(o.color), saturate(0.5 - 0.5 * s.edge / bfEdgeRange)), id, slice);
        relief.write(float4(saturate(0.5 + 0.5 * slope * 1.6), o.sheen, o.opacity), id, slice);
    }
}
