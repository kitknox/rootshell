//
//  BatteryDrive.metal
//  rootshell
//
//  The road at the top of Settings → Battery: a raymarched car driving through
//  the world outside the theme's room. Its paint mirrors the sky, the skyline,
//  and each street lamp as it passes. Scenery comes from strips that
//  BatteryDriveScenery paints once per theme, standing at real depths beside
//  the road, so one camera gives every layer its parallax.
//

#include <metal_stdlib>
#include "BatteryDriveCar.h"
using namespace metal;

namespace drive {

// MARK: Frame values

/// One frame, unpacked from the array `BatteryDriveFrame.uniforms` packs. The order must match.
struct Scene {
    float2 size;
    float time, distance;
    float speed, blur;           // metres per second, and metres travelled while the shutter is open
    float light, plugged;        // day 1 or night 0; the charging lane
    float wet, rain, snow, still;
    int hero, partner;
    float roll, partnerRoll;
    float partnerX, partnerZ, pace, bob;
    float truck, zoom, lights, sky;
    float3 skyTop, skyLow, haze, sun;
    float3 paint, partnerPaint, accent, lamp;
    float3 asphalt, verge, tail, truckPaint;
    int rider;                   // 0 nobody, 1 a dog with their head out, 2 someone looking out
    float shift;                 // how far ahead of the car the camera has moved
    float flash;                 // extra headlight, for a moment
};

static float3 linear(float3 c) { return c * (c * (c * 0.305306011 + 0.682171111) + 0.012522878); }
static float3 encoded(float3 c) { return max(1.055 * pow(max(c, 0.0), 0.416666667) - 0.055, 0.0); }

static Scene unpack(device const float *u) {
    Scene s;
    s.size = float2(u[0], u[1]);
    s.time = u[2]; s.distance = u[3]; s.speed = u[4]; s.blur = u[5]; s.light = u[6]; s.plugged = u[7];
    s.wet = u[8]; s.rain = u[9]; s.snow = u[10]; s.still = u[11];
    s.hero = int(u[12]); s.partner = int(u[13]);
    s.roll = u[14]; s.partnerRoll = u[15]; s.partnerX = u[16]; s.partnerZ = u[17]; s.pace = u[18]; s.bob = u[19];
    s.truck = u[20]; s.zoom = u[21]; s.lights = u[22]; s.sky = u[23];
    device const float *c = u + 24;
    s.skyTop = linear(float3(c[0], c[1], c[2]));
    s.skyLow = linear(float3(c[3], c[4], c[5]));
    s.haze = linear(float3(c[6], c[7], c[8]));
    s.sun = linear(float3(c[9], c[10], c[11]));
    s.paint = linear(float3(c[12], c[13], c[14]));
    s.partnerPaint = linear(float3(c[15], c[16], c[17]));
    s.accent = linear(float3(c[18], c[19], c[20]));
    s.lamp = linear(float3(c[21], c[22], c[23]));
    s.asphalt = linear(float3(c[24], c[25], c[26]));
    s.verge = linear(float3(c[27], c[28], c[29]));
    s.tail = linear(float3(c[30], c[31], c[32]));
    s.truckPaint = linear(float3(c[33], c[34], c[35]));
    s.rider = int(u[60]); s.shift = u[61]; s.flash = u[62];
    return s;
}

// MARK: Noise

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

/// The share of a run of dashes that lies within `width` of `x`: exact blur, however fast they pass.
static float dashes(float x, float period, float length, float width) {
    float a = (x - 0.5 * width) / period, b = (x + 0.5 * width) / period, duty = length / period;
    float covered = (floor(b) * duty + min(fract(b), duty)) - (floor(a) * duty + min(fract(a), duty));
    return covered / (b - a);
}

// MARK: World

constant float lampSpacing = 16.0;
constant float lampHeight = 3.55;
constant float farLampZ = -4.7;
constant float nearLampZ = 7.6;
constant float3 daylight = float3(-0.38, 0.87, 0.31);

static float toLamp(float x, float distance, float shift) {
    float cell = (x + distance + shift) / lampSpacing;
    return (cell - round(cell)) * lampSpacing;
}

/// What a surface at `p` mirrors in direction `r`. `rough` widens the lights.
SHARED static float3 surroundings(float3 p, float3 r, float rough, thread const Scene &s) {
    float up = r.y;
    float3 night = mix(s.skyLow, s.skyTop, smoothstep(0.0, 0.55, up));
    float3 sky = mix(s.skyLow, s.skyTop, smoothstep(0.02, 0.75, up)) * mix(1.0, 1.25, s.light);
    if (s.light < 0.5) sky = night;
    // A broad overcast glow keeps the tops of cars legible at night.
    sky += (1.0 - s.light) * s.haze * 0.35 * smoothstep(0.35, 1.0, up);

    // The skyline runs all the way around, dark against its own haze.
    float angle = atan2(r.x, abs(r.z) + 0.15);
    float along = angle * 9.0 + s.distance * 0.06;
    float ridge = 0.055 + 0.075 * noise(float2(along, r.z > 0.0 ? 3.0 : 9.0)) + 0.045 * noise(float2(along * 3.1, 5.0));
    float soft = 0.02 + 0.25 * rough;
    float land = 1.0 - smoothstep(ridge - soft, ridge + soft, up);
    float3 hill = mix(s.verge, s.haze, 0.35) * mix(0.35, 0.5, s.light);
    float3 color = mix(sky, hill, land);
    if (s.light < 0.5) {
        // Lit windows and signs across the road, sliding down the car's flank as it passes them.
        float x = p.x + r.x / max(abs(r.z), 0.25) * 9.0 + s.distance + (r.z > 0.0 ? 0.0 : 37.0);
        float y = p.y + up / max(abs(r.z), 0.25) * 9.0;
        for (int i = 0; i < 2; i++) {
            float wide = i == 0 ? 6.0 : 3.7, cell = floor(x / wide), seed = hash(float2(cell, float(i) + 2.0));
            float2 at = float2((fract(x / wide) - 0.5) * wide, y - mix(1.0, 3.4, seed));
            float2 half_ = float2(wide * mix(0.12, 0.34, fract(seed * 7.0)), mix(0.25, 0.9, fract(seed * 13.0)));
            float soft_ = 0.18 + 3.0 * rough;
            float2 in = 1.0 - smoothstep(half_ - soft_, half_ + soft_, abs(at));
            float3 tint = mix(s.lamp, i == 0 ? s.accent : s.haze * 2.5, step(0.6, fract(seed * 29.0)));
            color += tint * in.x * in.y * mix(0.35, 2.3, s.lights) * step(0.3, seed) / (1.0 + 3.0 * rough);
        }
        // The far glow of town along the horizon.
        color += (s.haze * 1.2 + s.lamp * 0.10) * exp(-abs(up - 0.03) * mix(16.0, 5.0, rough));
    }

    // The road below, brightest under the lamps.
    float ground = smoothstep(0.02 + 0.2 * rough, -0.02 - 0.2 * rough, up);
    float reach = p.y / max(-r.y, 0.03);
    float3 hit = p + r * min(reach, 30.0);
    float pool = exp(-square(toLamp(hit.x, s.distance, 0.0) / 4.2)) * exp(-square((hit.z + 2.5) / 3.6))
               + exp(-square(toLamp(hit.x, s.distance, 8.0) / 4.2)) * exp(-square((hit.z - 5.2) / 3.6));
    float3 road = s.asphalt * mix(0.4 + 2.6 * pool, 0.95, s.light);
    if (s.light < 0.5) road *= mix(float3(1.0), s.lamp * 1.6, 0.7 * pool);
    // Dark right beneath, where the car keeps the light off.
    road *= mix(0.25, 1.0, smoothstep(0.75, 1.9, max(abs(hit.z), abs(hit.x) - 1.3)));
    float lane = exp(-square((abs(hit.z) - 1.32) / (0.07 + 0.3 * rough)));
    float pulse = 0.55 + 0.45 * sin(hit.x * 2.2 - s.time * 9.0);
    road += s.accent * s.plugged * lane * pulse * 2.2 * exp(-reach * 0.12);
    color = mix(color, road, ground);

    if (s.light < 0.5) {
        // Both rows of lamps, as the long bright heads they are.
        if (up > 0.02) {
            float3 at = p + r * ((lampHeight - p.y) / up);
            float spread = 0.2 + 2.2 * rough;
            for (int row = 0; row < 2; row++) {
                float2 off = float2(toLamp(at.x, s.distance, row == 0 ? 0.0 : 8.0), at.z - (row == 0 ? farLampZ + 1.3 : nearLampZ - 2.2));
                float size = 0.95 + 2.2 * rough + s.blur * 0.5;
                color += s.lamp * (row == 0 ? 5.5 : 6.5) * exp(-square(off.x / size) - square(off.y / spread)) / (1.0 + 9.0 * rough) * 1.0;
            }
        }
    } else {
        float sun = max(dot(r, daylight), 0.0);
        color += s.sun * (pow(sun, mix(900.0, 14.0, sqrt(rough))) * mix(14.0, 0.7, sqrt(rough)));
    }
    return color;
}

/// Soft shade a car lays on the road around it; 1 is open sky.
static float roadShade(float2 p, constant Frame &f) {
    float half_ = 0.5 * (f.nose - f.tail);
    float2 q = abs(p - float2(0.5 * (f.nose + f.tail), 0.0)) - float2(half_ - 0.35, f.track - 0.35);
    float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - 0.3;
    return mix(0.10, 1.0, smoothstep(-0.25, 0.75, d));
}

// MARK: Car surface

/// Cells of the atlas's last band, in metres from the cell's lower left corner.
static float4 sprite(texture2d<half> art, float2 at, float left, float width) {
    // Stops a texel short of the cell, or filtering would pick up its neighbour.
    const float band = 0.56, across = 10.24, texel = 0.004;
    at.x += 0.5 * width;
    if (at.x < texel || at.x > width - texel || at.y < 0.0 || at.y > band - texel) return float4(0);
    constexpr sampler smooth_(address::clamp_to_edge, filter::linear);
    return float4(art.sample(smooth_, float2((left + at.x) / across, 1.0 - at.y / band * 0.10)));
}

struct Surface {
    float3 albedo;
    float metal;      // how much of the body color tints broad reflections
    float coat;       // mirror strength head on
    float rough;
    float3 glow;
    float glass = 0.0;   // see-through, and how much of the pixel
};

/// `b` over `a`, covering `share` of the pixel.
static Surface over(Surface a, Surface b, float share) {
    a.albedo = mix(a.albedo, b.albedo, share);
    a.metal = mix(a.metal, b.metal, share);
    a.coat = mix(a.coat, b.coat, share);
    a.rough = mix(a.rough, b.rough, share);
    a.glow = mix(a.glow, b.glow, share);
    a.glass = mix(a.glass, b.glass, share);
    return a;
}

/// The share of a pixel on the inner side of an edge at distance `d`.
static float inside(float d, float pixel) { return 1.0 - smoothstep(-0.7 * pixel, 0.7 * pixel, d); }

/// 1 on a line of `width` at zero distance.
static float seam(float d, float width, float pixel) {
    return 1.0 - smoothstep(width, width + 1.5 * pixel, abs(d));
}

static Surface surfaceOf(int which, int kind, float3 q, float3 n, float pixel, float roll, float pace, float3 paint, thread const Scene &s) {
    constant Frame &f = frames[kind];
    float az = abs(q.z);
    float4 slope, v = loft(kind, q.x, slope);
    Surface m = { paint, 0.70, 0.10, 0.09, float3(0) };
    const Surface carbon = { float3(0.018, 0.018, 0.021), 0.2, 0.05, 0.28, float3(0) };
    const Surface chrome = { float3(0.75, 0.76, 0.79), 1.0, 0.7, 0.05, float3(0) };
    float night = 1.0 - s.light;

    if (which == partWheels) {
        float2 w = q.xy - float2(q.x > 0.5 * (f.rear + f.front) ? f.front : f.rear, f.tire);
        float r = length(w);
        Surface rubber = { float3(0.016, 0.016, 0.018), 0.0, 0.03, 0.55, float3(0) };
        rubber.albedo *= 1.0 + 0.7 * seam(r - 0.5 * (f.rim + f.tire), 0.006, pixel);
        float rimmed = inside(r - f.rim - 0.004, pixel);
        if (rimmed <= 0.0) return rubber;
        // Behind the spokes, the brake disc, and a caliper that stays put.
        Surface face = { float3(0.030, 0.030, 0.034) * (1.0 + 1.4 * inside(abs(r - f.rim * 0.52) - f.rim * 0.26, pixel)), 0.4, 0.06, 0.4, float3(0) };
        float a = atan2(w.y, w.x);
        if (kind != eco) face = over(face, { linear(float3(0.98, 0.78, 0.22)), 0.0, 0.05, 0.3, float3(0) }, inside(abs(r - f.rim * 0.70) - f.rim * 0.17, pixel) * inside((abs(a - 2.4) - 0.40) * r, pixel));
        Surface alloy = { kind == sport ? float3(0.40, 0.405, 0.42) : kind == sedan ? float3(0.55, 0.56, 0.59) : float3(0.80, 0.79, 0.75), kind == eco ? 0.15 : 0.9, 0.12, 0.22, float3(0) };
        float turn = s.still > 0.5 ? 0.0 : s.blur / f.tire;
        // Darker toward their edges, as if they had sides.
        float metal = spokes(kind, w, roll, turn, pixel);
        alloy.albedo *= mix(0.62, 1.0, smoothstep(0.35, 1.0, metal)) * (0.80 + 0.35 * smoothstep(0.2, 1.0, r / f.rim));
        face = over(face, alloy, metal);
        if (kind == eco) face = over(face, chrome, inside(r - f.rim * 0.46, pixel));
        Surface lip = { float3(0.66, 0.67, 0.70), 0.9, 0.2, 0.15, float3(0) };
        face = over(face, lip, max(inside(abs(r - f.rim + 0.006) - 0.012, pixel), inside(r - 0.040, pixel)));
        return over(rubber, face, rimmed);
    }
    if (which == partFittings) {
        if (kind == eco && pace > 0.0 && q.y > 1.6) {
            // The light bar's two halves flash in turn.
            float beat = fract(s.time * 1.6 + (q.z > 0.0 ? 0.0 : 0.5));
            float flash = s.still > 0.5 ? 0.8 : smoothstep(0.0, 0.06, beat) * (1.0 - smoothstep(0.24, 0.5, beat));
            float3 amber = linear(float3(1.0, 0.62, 0.12));
            return { amber * 0.5, 0.0, 0.08, 0.15, amber * (0.5 + 6.0 * flash) };
        }
        if (kind == sport && (q.y < 0.2 || q.x < -1.5)) return carbon;
        if (kind == sport) return q.y < 0.86 ? carbon : m;
        return m;
    }

    float2 hub = q.xy - float2(q.x > 0.5 * (f.rear + f.front) ? f.front : f.rear, f.tire);
    if (length(hub) < f.arch + 0.012 && abs(n.z) < 0.55 && az < v.y - 0.03) return { float3(0.008), 0.0, 0.0, 0.9, float3(0) };

    // Glass, held in black trim.
    float overBelt = q.y - (v.x - 0.10 * az * az);
    float sideways = abs(n.z);
    bool aboveBelt = overBelt > 0.012 && q.y > f.belt;
    if (aboveBelt) {
        float roof = v.z - 0.09 * az * az - q.y;
        bool windscreen = q.x > 0.0 && n.x > 0.2 && sideways < 0.72;
        bool rearScreen = q.x < 0.0 && n.x < -0.13 && sideways < 0.62;
        Surface glass = { float3(0.012, 0.014, 0.019), 0.0, 0.17, 0.02, float3(0), 1.0 };
        if (kind == sport) {
            float a = 0.70 - 1.75 * (q.y - 0.80) - q.x;            // windscreen pillar
            float b = q.x + 0.98 - 1.65 * (q.y - 0.80);            // swept quarter
            float edge = min(min(a, b) * 0.6, min(roof - 0.075, overBelt - 0.012));
            if (windscreen && a < -0.05 && roof > 0.0) return over(m, glass, inside(a + 0.05, pixel));
            if (sideways > 0.3 && edge > -pixel) {
                Surface pane = over(glass, carbon, max(inside(edge - 0.013, pixel), inside(abs(q.x + 0.42 - 0.5 * (q.y - 0.8)) - 0.018, pixel)));
                return over(m, pane, inside(-edge, pixel));
            }
            if (rearScreen && q.x < -0.70 && q.x > -1.62 && az < 0.46) {
                // Slats over the engine.
                return fract((q.x + 0.62) * 5.5) < 0.3 ? carbon : glass;
            }
            return m;
        }
        float a, b, c;
        if (kind == sedan) {
            a = q.x - 1.02 + 1.28 * (q.y - 0.95);      // windscreen pillar
            b = q.x + 0.04;                            // between the doors
            c = q.x + 1.36 - 0.85 * (q.y - 0.95);      // rear pillar
        } else {
            a = q.x - 0.92 + 0.72 * (q.y - 0.95);
            b = q.x + 0.32;
            c = q.x + 1.18 - 0.28 * (q.y - 0.95);
        }
        float line = roof - (kind == eco ? 0.10 : 0.075);
        if (windscreen && line > -0.01) return glass;
        if (rearScreen && line > 0.0 && q.x < (kind == eco ? -1.1 : -1.0)) return glass;
        if (kind == eco) m.albedo = mix(m.albedo, float3(0.80, 0.77, 0.69), inside(roof - 0.16, pixel) * smoothstep(0.05, 0.15, n.y));
        float edge = min(min(-a - 0.035, c - 0.05), min(line, overBelt - 0.012));
        if (sideways > 0.45 && edge > -pixel) {
            Surface trim = kind == sedan ? chrome : carbon;
            Surface pane = over(over(glass, carbon, inside(abs(b) - 0.03, pixel)), trim, inside(edge - 0.016, pixel));
            return over(m, pane, inside(-edge, pixel));
        }
        return m;
    }
    // Lamps.
    float white = 1.0 + 5.0 * night;
    if (kind == sport) {
        float2 lamp = turned(q.xy - float2(1.92, 0.595), -0.30);
        if (q.x > 1.5 && az > 0.42) {
            float housing = box(lamp, float2(0.24, 0.044), 0.03);
            if (housing < pixel) {
                float strip = min(abs(lamp.y - 0.018) - 0.010, box(lamp - float2(0.12, -0.012), float2(0.05, 0.014), 0.008));
                Surface unit = over({ float3(0.02), 0.0, 0.08, 0.04, float3(0) }, { float3(0.9), 0.0, 0.05, 0.1, float3(0.92, 0.96, 1.0) * white }, inside(strip, pixel));
                return over(m, unit, inside(housing, pixel));
            }
        }
        if (q.x < -2.02 && abs(q.y - 0.70) < 0.075) {
            bool strip = abs(q.y - 0.715) < 0.016 || (az > 0.5 && abs(q.y - 0.67) < 0.012);
            return strip ? Surface{ s.tail * 0.6, 0.0, 0.06, 0.1, s.tail * (0.9 + 3.0 * night) } : Surface{ float3(0.03, 0.005, 0.006), 0.0, 0.08, 0.05, float3(0) };
        }
    } else if (kind == sedan) {
        if (q.x > 1.85 && az > 0.42) {
            float2 lamp = turned(q.xy - float2(2.16, 0.70), -0.12);
            float housing = box(lamp, float2(0.24, 0.062), 0.03);
            if (housing < pixel) {
                float strip = min(abs(lamp.y + 0.040) - 0.010, length(lamp - float2(0.10, 0.012)) - 0.034);
                Surface unit = over({ float3(0.10, 0.105, 0.115), 0.4, 0.09, 0.05, float3(0) }, { float3(0.9), 0.0, 0.05, 0.1, float3(1.0, 0.95, 0.86) * white }, inside(strip, pixel));
                return over(m, unit, inside(housing, pixel));
            }
        }
        if (q.x < -1.98 && box(float2(q.x + 2.25, q.y - 0.80), float2(0.26, 0.072), 0.03) < 0.0 && az > 0.35)
            return { s.tail * 0.6, 0.0, 0.08, 0.06, s.tail * (0.35 + 1.9 * night) * (abs(q.y - 0.80) < 0.03 ? 1.6 : 0.5) };
        if (q.x > 2.05 && abs(q.y - 0.565) < 0.05 && az < 0.40) {
            float bar = abs(fract(q.y * 42.0) - 0.5);
            return bar < 0.24 ? chrome : carbon;
        }
        m = over(m, carbon, inside(q.y - 0.245, pixel));
        if ((q.x > 2.1 && q.y < 0.43 && q.y > 0.25 && az < 0.58)) return carbon;
    } else {
        float2 at = float2(az - 0.50, q.y - 0.72);
        float r = length(float2(at.x, at.y));
        if (q.x > 1.05) {
            if (r < 0.118 + pixel) return over(m, over(chrome, Surface{ float3(0.85), 0.0, 0.07, 0.04, float3(1.0, 0.93, 0.80) * white * (0.35 + 0.65 * smoothstep(0.085, 0.02, r)) }, inside(r - 0.094, pixel)), inside(r - 0.118, pixel));
        }
        if (q.x < -1.05 && box(float2(q.x + 1.32, q.y - 0.80), float2(0.16, 0.10), 0.05) < 0.0 && az > 0.45)
            return { s.tail * 0.6, 0.0, 0.08, 0.06, s.tail * (0.35 + 1.8 * night) };
        m = over(m, carbon, inside(q.y - 0.31, pixel));
    }
    if (kind == sport) {
        float skirt = 0.235 + 0.03 * smoothstep(-0.9, 0.9, q.x);
        m = over(m, carbon, inside(q.y - skirt, pixel));
        float2 in = turned(q.xy - float2(-0.66, 0.52), -0.12);
        if (az < v.y - 0.055 && box(float2(in.x - 0.35 * in.y, in.y), float2(0.175, 0.13), 0.05) < 0.0) return over(m, { float3(0.010), 0.0, 0.03, 0.5, float3(0) }, inside(box(float2(in.x - 0.35 * in.y, in.y), float2(0.172, 0.127), 0.05), pixel));
        if (q.x > 1.9 && q.y < 0.33 && az < 0.80 && q.y > 0.2) return carbon;
    }

    // Shut lines, and handles on the doors.
    float gap = 1.0;
    if (kind == sport) {
        float2 e = q.xy - float2(0.72, 0.5);
        gap = min(gap, abs(e.x + 0.10 * sin((q.y - 0.2) * 5.0)) + (q.y > 0.27 ? 0.0 : 1.0));
        gap = min(gap, abs(q.x + 0.42 + 0.35 * (q.y - 0.4)) + (q.y > 0.27 ? 0.0 : 1.0));
    } else if (kind == sedan) {
        gap = min(abs(q.x - 0.96 - 0.03 * sin(q.y * 6.0)), abs(q.x + 0.04));
        float back = length(float2(q.x + 1.36, q.y - 0.36) / float2(1.0, 1.1)) - 0.48;
        gap = min(gap, q.y > 0.36 ? (q.x > -1.36 ? abs(back) : (abs(q.x + 0.98) + 1.0)) : 1.0);
        if (q.y < 0.27) gap = 1.0;
        if (sideways < 0.4) gap = 1.0;
        if (n.y > 0.7 && q.x > 1.0) gap = min(gap, abs(az - 0.70));
    } else {
        gap = min(abs(q.x - 0.80 - 0.04 * sin(q.y * 5.0)), abs(q.x + 0.34));
        if (q.y < 0.33 || sideways < 0.4) gap = 1.0;
    }
    m.albedo *= 1.0 - 0.72 * seam(gap, 0.0035, pixel);
    if (kind != sport && sideways > 0.5) {
        float y = kind == sedan ? 0.845 : 0.835;
        float h = box(float2(q.x - (kind == sedan ? 0.12 : -0.18), q.y - y), float2(0.085, 0.014), 0.012);
        if (kind == sedan) h = min(h, box(float2(q.x + 0.86, q.y - y), float2(0.085, 0.014), 0.012));
        if (h < 0.0) return chrome;
    }
    return m;
}

// MARK: Car

struct Hit {
    float t;          // distance along the ray, or a large number
    float cover;      // how much of the pixel the car fills
    float3 q;
    int part;
};

static float2 bounds(float3 ro, float3 rd, float3 low, float3 high) {
    float3 a = (low - ro) / rd, b = (high - ro) / rd;
    float3 lo = min(a, b), hi = max(a, b);
    return float2(max(max(lo.x, lo.y), lo.z), min(min(hi.x, hi.y), hi.z));
}

/// Marches one car standing at the origin. A ray that just misses reports how close it came, for soft edges.
SHARED static Hit march(int kind, float3 ro, float3 rd, float pace, float pixel, int steps) {
    constant Frame &f = frames[kind];
    Hit hit = { 1e5, 0.0, float3(0), partShell };
    float2 span = bounds(ro, rd, float3(f.tail - 0.12, 0.0, -f.track - 0.16), float3(f.nose + 0.06, pace > 0.0 ? 1.74 : f.top + (kind == eco ? 0.05 : 0.06), f.track + 0.16));
    if (span.y < max(span.x, 0.0)) return hit;
    float t = max(span.x, 0.0), nearest = 1e5, nearestT = t;
    int which = partShell, nearestPart = partShell;
    for (int i = 0; i < steps && t < span.y; i++) {
        float d = carDistance(kind, ro + rd * t, pace, which);
        float edge = d / (t * pixel);
        if (edge < nearest) { nearest = edge; nearestT = t; nearestPart = which; }
        if (d < 0.0004 + 0.12 * t * pixel) {
            hit.t = t;
            hit.cover = 1.0;
            hit.q = ro + rd * t;
            hit.part = which;
            return hit;
        }
        t += max(d * 0.86, 0.35 * t * pixel);
    }
    if (nearest < 1.0) {
        hit.t = nearestT;
        hit.cover = 1.0 - nearest;
        hit.q = ro + rd * nearestT;
        hit.part = nearestPart;
    }
    return hit;
}

static float3 normalOf(int which, int kind, float3 q, float pace, float h) {
    const float2 e = float2(1, -1);
    return normalize(e.xyy * part(which, kind, q + e.xyy * h, pace) + e.yyx * part(which, kind, q + e.yyx * h, pace) +
                     e.yxy * part(which, kind, q + e.yxy * h, pace) + e.xxx * part(which, kind, q + e.xxx * h, pace));
}

/// What shows through a side window: seats against the far glass, the glow of the dash, and in the lead car a passenger.
static float3 interior(texture2d<half> art, int kind, float3 q, float3 rd, bool leads, thread const Scene &s) {
    float3 low = s.skyLow * mix(0.10, 0.22, s.light) + s.lamp * 0.015;
    float3 color = low * smoothstep(0.55, 1.5, q.y);
    float2 far = (q + rd * ((q.z + 0.55) / max(-rd.z, 0.2))).xy;
    color += mix(s.haze, s.skyLow, 0.5) * mix(0.16, 0.30, s.light) * smoothstep(0.02, 0.10, far.y - frames[kind].belt) * smoothstep(0.02, 0.12, frames[kind].top - 0.10 - far.y);
    float2 near = (q + rd * ((q.z - 0.34) / max(-rd.z, 0.2))).xy;
    float seats = 1e3;
    float base = kind == sport ? 0.80 : kind == sedan ? 1.03 : 1.05;
    for (int i = 0; i < (kind == sedan ? 2 : 1); i++) {
        float2 at = turned(near - float2((kind == sport ? -0.30 : kind == sedan ? 0.05 : -0.22) - 0.92 * float(i), base), -0.22);
        seats = min(seats, min(box(at + float2(0.0, 0.25), float2(0.10, 0.27), 0.08), box(at - float2(0.0, 0.10), float2(0.06, 0.075), 0.05)));
    }
    color *= smoothstep(-0.01, 0.02, seats);
    float2 dash = near - float2(kind == sport ? 0.42 : kind == sedan ? 0.86 : 0.62, base - 0.06);
    color += s.accent * exp(-dot(dash, dash) * 60.0) * mix(0.5, 0.05, s.light);
    if (leads && s.rider == 2) {
        float2 seat = (q + rd * ((q.z - 0.55) / max(-rd.z, 0.2))).xy - float2(kind == sport ? 0.10 : kind == sedan ? -0.62 : 0.14, kind == sport ? 0.605 : 0.88);
        float4 who = sprite(art, seat, 0.0, 0.60);
        color = mix(color, linear(who.rgb / max(who.a, 1e-3)) * mix(s.skyLow * 0.9 + s.lamp * 0.22 + 0.05, float3(0.75), s.light), who.a);
    }
    return color;
}

/// A dog with their head out of the window, ears and tongue streaming in the wind the car makes.
static float4 headOut(texture2d<half> art, float3 ro, float3 rd, thread const Scene &s) {
    float t = (frames[s.hero].cabin + 0.16 - ro.z) / rd.z;
    // Scaled to a female golden, 23 cm from nose to nape, with the neck ending at the window line.
    float2 at = 1.28 * ((ro + rd * t).xy - (s.hero == sport ? float2(0.18, 0.755) : s.hero == sedan ? float2(-0.48, 0.925) : float2(0.28, 0.915)));
    float4 slope;
    float sill = loft(s.hero, (ro + rd * t).x, slope).x - (s.hero == sport ? -0.008 : 0.020) - (ro + rd * t).y;
    if (abs(at.x) > 0.6 || at.y < -0.05 || at.y > 0.65) return float4(0);
    float wind = clamp(s.speed / 15.0, 0.12, 1.0), t0 = s.still > 0.5 ? 0.6 : s.time;
    at.y -= 0.006 * sin(t0 * 3.1) + 0.003 * sin(t0 * 17.0) * wind;
    at = turned(at, 0.03 * sin(t0 * 1.3));
    float4 head = sprite(art, at, 0.0, 0.60);
    // The ear swings from its root, lifting higher and beating faster with speed.
    float2 ear = at - float2(-0.100, 0.351);
    ear = turned(ear, mix(1.05, -0.06, wind) + 0.13 * sin(t0 * (5.0 + 12.0 * wind)));
    float along = max(-ear.x, 0.0);
    ear.y += along * 0.34 * sin(along * 17.0 - t0 * (9.0 + 17.0 * wind)) * (0.35 + 0.65 * wind);
    float4 flap = sprite(art, ear + float2(0.13, 0.20), 0.60, 0.40);
    float2 lick = at - float2(0.110, 0.187);
    lick = turned(lick, mix(1.75, 1.05, wind) + 0.10 * sin(t0 * 11.0));
    lick.y += max(-lick.x, 0.0) * 0.30 * sin(-lick.x * 22.0 - t0 * 19.0);
    float4 tongue = sprite(art, lick + float2(0.07, 0.10), 1.00, 0.24);
    float4 out = head * (1.0 - tongue.a) + tongue;
    out = out * (1.0 - flap.a) + flap;
    out *= smoothstep(0.012, 0.0, sill);
    if (out.a < 0.003) return float4(0);
    float pool = exp(-square(toLamp(at.x, s.distance, 8.0) / 4.0)) + 0.6 * exp(-square(toLamp(at.x, s.distance, 0.0) / 4.0));
    float3 light = mix(s.skyLow * 1.0 + s.haze * 0.5 + 0.10 + s.lamp * (0.16 + 0.34 * pool), float3(0.92), s.light);
    return float4(linear(out.rgb / out.a) * light * out.a, out.a);
}

/// Lights the point `q` of a car whose place on the road is `origin`.
SHARED static float3 shade(texture2d<half> art, int kind, Hit hit, float3 origin, float3 rd, float roll, float pace, float3 paint, float pixel, bool leads, bool brief, thread const Scene &s) {
    float3 q = hit.q;
    float3 n = normalOf(hit.part, kind, q, pace, max(0.002, 1.1 * pixel));
    float facing = dot(n, rd);
    if (facing > 0.0) n = normalize(n - rd * facing * 1.02);
    Surface m = surfaceOf(hit.part, kind, q, n, pixel, roll, pace, paint, s);
    if (pace > 0.0 && n.z > 0.6 && q.y < 0.92) {
        float4 limit = sprite(art, q.xy - float2(0.225, 0.345), 1.24, 0.52);
        m.albedo = mix(m.albedo, linear(limit.rgb / max(limit.a, 1e-3)), limit.a);
        m.metal *= 1.0 - limit.a;
        m.glow += m.albedo * limit.a * 0.35 * (1.0 - s.light);
    }
    float3 p = q + origin;

    // Creases and wells, from two taps along the normal.
    float open = 1.0;
    if (!brief) {
        int ignored;
        float a = carDistance(kind, q + n * 0.05, pace, ignored) / 0.05, b = carDistance(kind, q + n * 0.16, pace, ignored) / 0.16;
        open = clamp(0.35 * a + 0.65 * b, 0.0, 1.0);
        open = mix(0.12, 1.0, open);
    }
    float grounded = mix(0.35, 1.0, smoothstep(0.0, 0.65, q.y));

    // Broad light: the sky, the lamps going by, or the sun.
    float3 light = mix(s.skyLow, s.skyTop, 0.5 + 0.5 * n.y) * (0.45 + 0.55 * n.y) * mix(1.1, 1.0, s.light);
    if (s.light > 0.5) {
        light += s.sun * max(dot(n, daylight), 0.0) * 1.25;
        light += s.asphalt * 0.35 * max(-n.y, 0.0);
    } else {
        for (int row = 0; row < 2; row++) {
            float shift = row == 0 ? 0.0 : 8.0;
            float3 at = float3(-toLamp(p.x, s.distance, shift), lampHeight - p.y, (row == 0 ? farLampZ + 1.3 : nearLampZ - 2.2) - p.z);
            float gap = dot(at, at);
            light += s.lamp * max(dot(n, at) / sqrt(gap), 0.0) * 14.0 / (6.0 + gap);
        }
        light += s.haze * 0.8 + s.skyLow * 0.5;
    }
    // Charging lane light, from below.
    float3 under = s.accent * s.plugged * (0.6 - 0.4 * n.y) * exp(-q.y * 2.6) * 1.3;
    light += under;
    float3 color = m.albedo * light * (1.0 - 0.7 * m.metal) * open * grounded;
    if (m.glass > 0.0 && !brief && abs(n.z) > 0.3) {
        color += m.glass * interior(art, kind, q, rd, leads, s);
        // The same slanting sheen the room's window has.
        float slant = q.x - 0.75 * q.y;
        color += m.glass * (s.skyLow + 0.04) * mix(0.14, 0.22, s.light) * (smoothstep(-0.03, 0.0, 0.15 - abs(slant + 0.62)) + 0.6 * smoothstep(-0.03, 0.0, 0.05 - abs(slant + 0.32)));
    }

    // Lacquer over metal: a broad tinted reflection under a sharp clear one.
    float3 r = reflect(rd, n);
    float cosine = clamp(-dot(rd, n), 0.0, 1.0);
    float fresnel = m.coat + (1.0 - m.coat) * pow(1.0 - cosine, 5.0) * (1.0 - 0.6 * m.rough);
    float3 broad = surroundings(p, r, 0.35 + 0.5 * m.rough, s);
    float3 sharp = min(surroundings(p, r, m.rough * 0.25, s), 6.0);
    float hidden = mix(open, 1.0, 0.25) * mix(0.55, 1.0, grounded);
    color += m.albedo * broad * m.metal * 1.15 * hidden;
    color += sharp * fresnel * (1.35 - m.rough) * hidden;
    return color + m.glow;
}

// MARK: Sky and scenery

/// The strips, as `BatteryDriveScenery` lays them out: distance, metres per repeat, metres tall, rows in
/// the atlas, and how fast each goes by. The far ones stand in for things much farther off, so they lag.
struct Strip { float z, period, height, top, bottom, pace; };
constant Strip strips[3] = {
    { -92.0, 144.0, 30.0, 0.00, 0.36, 0.3 },
    { -34.0,  96.0, 15.0, 0.36, 0.64, 0.6 },
    { -11.5,  48.0,  7.5, 0.64, 0.90, 1.0 },
};

static float4 strip(texture2d<half> art, int index, float3 ro, float3 rd, float smear, thread const Scene &s) {
    constant Strip &layer = strips[index];
    float t = (layer.z - ro.z) / rd.z;
    if (t <= 0.0) return float4(0);
    float3 p = ro + rd * t;
    if (p.y < -0.6 || p.y > layer.height) return float4(0);
    constexpr sampler across(address::repeat, filter::linear);
    float rows = layer.bottom - layer.top, texel = 1.0 / float(art.get_height());
    float x = (p.x + s.distance * layer.pace) / layer.period;
    float y = clamp(layer.bottom - max(p.y, 0.0) / layer.height * rows, layer.top + texel, layer.bottom - texel);
    float2 step = float2(s.blur * layer.pace / layer.period, smear / layer.height * rows) * 0.25;
    if (smear <= 0.0 && s.blur < 0.02) return float4(art.sample(across, float2(x, y)));
    float4 sum = float4(0);
    for (int i = -2; i <= 2; i++) {
        float2 at = float2(x, y) + step * float(i);
        at.y = clamp(at.y, layer.top + texel, layer.bottom - texel);
        sum += float4(art.sample(across, at));
    }
    return sum / 5.0;
}

/// A fair-weather cloud, in units of its own height.
static float cloud(float2 p) {
    float d = box(p + float2(0.0, 0.28), float2(1.75, 0.30), 0.30);
    d = smin(d, length(p - float2(-0.62, 0.02)) - 0.55, 0.10);
    d = smin(d, length(p - float2(0.28, 0.26)) - 0.72, 0.10);
    return smin(d, length(p - float2(1.08, -0.06)) - 0.42, 0.10);
}

static float3 skyAt(float3 rd, thread const Scene &s) {
    float up = max(rd.y, 0.0);
    float3 color = mix(s.skyLow, s.skyTop, smoothstep(0.0, 0.26, up));
    color += s.haze * 0.6 * exp(-up * 14.0);
    float2 at = float2(rd.x, rd.y) / max(-rd.z, 0.2);
    if (s.rain > 0.0) {
        // Low cloud, torn along the bottom.
        float2 q = float2(at.x * 5.0 + s.time * 0.02 + s.distance * 0.002, at.y * 16.0);
        float n = noise(q) * 0.55 + noise(q * 2.1 + 4.0) * 0.3 + noise(q * 4.3) * 0.15;
        float deck = smoothstep(0.10, 0.24, up + (n - 0.5) * 0.16);
        return mix(color, mix(s.skyTop, s.skyLow, 0.45 * n) * mix(0.75, 0.95, s.light), 0.85 * deck);
    }
    if (s.light > 0.5) {
        // The sun is out of frame up and to the left.
        color += s.sun * 0.55 * exp(-length(at - float2(-0.86, 0.34)) * 4.4);
        for (int i = 0; i < 4; i++) {
            float size = float4(0.020, 0.027, 0.015, 0.023)[i];
            float x = 0.45 - fract(float4(0.10, 0.42, 0.66, 0.88)[i] + s.time * 0.0014) * 1.5;
            float2 q = (at - float2(x, float4(0.150, 0.118, 0.186, 0.092)[i])) / size;
            float d = cloud(q);
            float body = 1.0 - smoothstep(-0.02, 0.06, d);
            float3 white = mix(mix(s.skyTop, float3(1.0), 0.62), float3(1.0), smoothstep(-0.5, 0.35, q.y - 0.25 * q.x));
            color = mix(color, white, 0.94 * body);
        }
        return color;
    }
    float2 g = float2(atan2(rd.x, -rd.z), rd.y) * 62.0;
    float2 cell = floor(g), f = fract(g) - 0.5;
    float2 jitter = (float2(hash(cell + 3.1), hash(cell + 7.7)) - 0.5) * 0.7;
    float seed = hash(cell);
    if (seed > 0.62) {
        float size = mix(0.035, 0.085, square(square(hash(cell + 1.3))));
        float twinkle = s.still > 0.5 ? 0.9 : 0.7 + 0.3 * sin(s.time * (1.0 + 2.0 * seed) + seed * 40.0);
        color += float3(0.85, 0.9, 1.0) * twinkle * smoothstep(size, size * 0.3, length(f - jitter)) * smoothstep(0.03, 0.16, up);
    }
    if (s.snow > 0.0) {
        // Northern lights, in folds.
        for (int i = 0; i < 2; i++) {
            float fold = at.x * (3.4 + 1.3 * float(i)) + s.time * 0.05 * (i == 0 ? 1.0 : -0.8) + 2.0 * float(i);
            float hem = 0.105 + 0.04 * float(i) + 0.026 * sin(fold * 1.7) + 0.014 * sin(fold * 4.1 + s.time * 0.13);
            float ray = 0.62 + 0.38 * noise(float2(fold * 13.0, s.time * 0.25));
            float veil = smoothstep(-0.004, 0.010, at.y - hem) * exp(-max(at.y - hem, 0.0) * 15.0) * ray;
            color += (i == 0 ? float3(0.10, 0.62, 0.38) : float3(0.20, 0.30, 0.72)) * veil * 0.42;
        }
    }
    const float2 high = float2(-0.085, 0.150);
    float2 q = at - high;
    if (s.sky > 0.0) {
        float r = length(q) / s.sky;
        color += s.sun * (0.34 * exp(-r * 0.9) + 0.05 * exp(-r * 0.25));
        float disc = 1.0 - smoothstep(0.96, 1.04, r);
        if (disc > 0.0) {
            float2 p = q / s.sky;
            float sea = 0.0;
            sea = max(sea, 1.0 - smoothstep(0.18, 0.26, length(p - float2(-0.30, 0.24))));
            sea = max(sea, 1.0 - smoothstep(0.13, 0.20, length(p - float2(0.30, -0.16))));
            sea = max(sea, 1.0 - smoothstep(0.09, 0.15, length(p - float2(-0.10, -0.46))));
            sea = max(sea, 1.0 - smoothstep(0.07, 0.12, length(p - float2(0.42, 0.40))));
            float3 face = s.sun * (1.0 - 0.24 * sea) * (0.92 + 0.12 * (p.y - p.x));
            color = mix(color, face, disc);
        }
    } else if (s.sky < 0.0) {
        // A ringed planet: the far half of the ring, the globe, the near half.
        float2 p = turned(q / -s.sky, 0.26);
        float ring = length(float2(p.x, p.y * 4.2));
        float band = smoothstep(1.35, 1.40, ring) * (1.0 - smoothstep(1.92, 1.98, ring)) * (1.0 - 0.8 * smoothstep(0.03, 0.0, abs(ring - 1.68)));
        float r = length(p);
        float disc = 1.0 - smoothstep(0.97, 1.02, r);
        color += s.haze * 0.5 * exp(-r * 1.1);
        float3 ice = mix(s.lamp, float3(1.0), 0.25) * 0.62;
        if (p.y > 0.0) color = mix(color, ice, band * 0.8);
        if (disc > 0.0) {
            float3 n = float3(p, sqrt(max(1.0 - r * r, 0.0)));
            float lit = clamp(dot(n, normalize(float3(-0.6, 0.55, 0.6))), 0.0, 1.0);
            float belts = 0.5 + 0.5 * sin(p.y * 13.0 + 0.8 * sin(p.x * 3.0));
            color = mix(color, mix(s.sun, s.accent * 0.7, belts * 0.55) * (0.03 + lit), disc);
        }
        if (p.y <= 0.0) color = mix(color, ice, band * 0.95);
        // Clouds of gas behind it all.
        color += (s.haze * 0.40 * exp(-square((at.x + 0.22) / 0.26) - square((at.y - 0.13) / 0.08)) + s.accent * 0.10 * exp(-square((at.x - 0.10) / 0.3) - square((at.y - 0.20) / 0.07))) * (0.5 + noise(at * 22.0));
    }
    return color;
}

static float3 backdrop(texture2d<half> art, float3 ro, float3 rd, float smear, thread const Scene &s) {
    float3 color = skyAt(rd, s);
    for (int i = 0; i < 3; i++) {
        float4 layer = strip(art, i, ro, rd, smear, s);
        color = color * (1.0 - layer.a) + linear(layer.rgb / max(layer.a, 1e-3)) * layer.a;
    }
    return color;
}

// MARK: Road

constant float kerbZ = -4.1;

/// The strip of ground a ray meets, lit, with everything it mirrors.
static float3 road(texture2d<half> art, float3 ro, float3 rd, float t, float pixel, thread const Scene &s) {
    float3 p = ro + rd * t;
    float foot = t * pixel, x = p.x + s.distance;
    float stretch = foot / max(-rd.y, 0.02);
    float night = 1.0 - s.light;

    if (p.z < kerbZ) {
        // Verge, out to where the nearest scenery stands.
        float3 grass = s.verge * (0.9 + 0.25 * noise(float2(x * 1.7, p.z * 2.0)));
        float lamp = exp(-square(toLamp(p.x, s.distance, 0.0) / 3.2)) * exp(-square((p.z - farLampZ) / 3.0));
        grass *= mix(0.55, 1.0, s.light) + night * lamp * 2.4 * s.lamp;
        float kerb = smoothstep(kerbZ - 0.30, kerbZ - 0.26, p.z);
        float3 stone = mix(s.asphalt, float3(0.42, 0.42, 0.45), 0.55) * (mix(0.25, 1.0, s.light) + night * lamp * 2.0 * s.lamp);
        return mix(grass, stone, kerb);
    }

    float grain = noise(float2(x * 38.0, p.z * 38.0)) * smoothstep(0.03, 0.008, foot + s.blur * 0.15);
    float patches = noise(float2(x * 0.35, p.z * 0.9));
    float3 base = s.asphalt * (0.86 + 0.18 * patches + 0.16 * grain);

    // Paint: dashes between the lanes, a solid line at the edge.
    float blur = max(s.blur, foot);
    float soft = stretch + 0.012;
    float edge = 1.0 - smoothstep(0.055, 0.055 + soft, abs(p.z + 3.72));
    float between = max(1.0 - smoothstep(0.06, 0.06 + soft, abs(p.z + 1.86)), 1.0 - smoothstep(0.06, 0.06 + soft, abs(p.z - 1.86)));
    float line = max(edge, between * dashes(x, 6.0, 2.6, blur)) * (0.86 + 0.14 * patches);
    base = mix(base, float3(0.74, 0.74, 0.72), line * 0.85);

    float pool = exp(-square(toLamp(p.x, s.distance, 0.0) / 4.0)) * exp(-square((p.z + 2.6) / 3.4))
               + 0.9 * exp(-square(toLamp(p.x, s.distance, 8.0) / 4.0)) * exp(-square((p.z - 5.0) / 3.4));
    float3 light = mix(s.skyTop * 1.5 + s.haze * 0.5 + s.lamp * pool * 1.5, s.sun * 0.75 + s.skyTop * 0.35, s.light);

    // Shade under the cars; by day the sun throws it toward the viewer's left.
    float cast = roadShade(p.xz, frames[s.hero]);
    if (s.light > 0.5) cast = min(cast, mix(0.42, 1.0, 1.0 - (1.0 - roadShade(p.xz - float2(0.32, -0.42), frames[s.hero]))));
    float2 other = p.xz - float2(s.partnerX, s.partnerZ);
    if (abs(other.x) < 4.0) cast = min(cast, roadShade(other, frames[s.partner]));
    if (s.truck > -90.0) {
        float2 box_ = abs(p.xz - float2(s.truck - 0.5 * truckLength, truckLane)) - float2(0.5 * truckLength, 1.0);
        cast = min(cast, mix(0.12, 1.0, smoothstep(-0.2, 1.3, max(box_.x, box_.y))));
    }
    light *= cast;

    // Headlights ahead, tail lights behind.
    constant Frame &f = frames[s.hero];
    float ahead = p.x - f.nose;
    if (ahead > -0.2) {
        float throw_ = exp(-ahead * 0.34) * smoothstep(0.1, 0.9, ahead);
        if (s.pace > 0.0) throw_ *= 1.0 - smoothstep(-0.5, 0.3, p.x - s.partnerX - frames[s.partner].tail);
        float spread = 0.55 + 0.28 * ahead;
        light += float3(1.0, 0.95, 0.86) * throw_ * (exp(-square((p.z - 0.62) / spread)) + exp(-square((p.z + 0.62) / spread))) * (mix(3.0, 0.12, s.light) + s.flash * 3.0);
    }
    float behind = f.tail - p.x;
    light += s.tail * exp(-square(behind - 0.3) * 0.55) * exp(-square(p.z / 1.1)) * mix(0.9, 0.05, s.light) * step(-0.3, behind);
    float3 color = base * light;

    // The charging lane: two inlaid tracks with current running along them.
    float track = min(abs(abs(p.z) - 1.32), 4.0);
    float core = 1.0 - smoothstep(0.022, 0.022 + soft, track);
    float phase = s.still > 0.5 ? 0.8 : 0.5 + 0.5 * sin(p.x * 2.2 - s.time * 9.0);
    float flow = 0.45 + 0.9 * phase * phase;
    color += s.accent * s.plugged * (core * flow * mix(2.4, 1.5, s.light) + exp(-track * 5.5) * 0.16 * flow * mix(1.0, 0.6, s.light));
    color = mix(color, color * 0.55, core * (1.0 - s.plugged) * 0.6);

    // Wet asphalt mirrors what stands above it, broken up by its texture.
    float puddle = smoothstep(0.42, 0.66, noise(float2(x * 0.23, p.z * 0.75)) * 0.75 + 0.25 * patches);
    float cosine = -rd.y;
    float mirror = (0.03 + 0.97 * pow(1.0 - cosine, 5.0)) * mix(0.10, mix(0.42, 0.9, puddle), s.wet) * mix(0.3, 1.0, cast);
    if (mirror > 0.004) {
        float ripple = (noise(float2(x * 7.0, p.z * 22.0)) - 0.5) * mix(0.05, 0.012, puddle) * (1.0 + 2.0 * s.rain);
        float3 r = normalize(float3(rd.x + ripple * 0.6, -rd.y, rd.z + ripple));
        float3 from = float3(p.x, 0.001, p.z);
        float3 seen = backdrop(art, from, r, mix(3.2, 1.0, puddle), s);
        if (night > 0.5) {
            // Lamps stretch into streaks.
            float reach = (farLampZ - p.z) / min(r.z, -0.02);
            float off = toLamp(p.x + r.x * reach, s.distance, 0.0);
            seen += s.lamp * 2.4 * exp(-square(off / 0.32)) * smoothstep(0.0, 0.05, reach) * smoothstep(1.4, 4.5, p.y + r.y * reach + 2.0);
        }
        Hit own = march(s.hero, from, r, 0.0, pixel * 3.0, 34);
        if (own.cover > 0.0) seen = mix(seen, shade(art, s.hero, own, float3(0), r, s.roll, 0.0, s.paint, pixel * 3.0, true, true, s), own.cover);
        if (s.pace > 0.0) {
            float3 place = float3(s.partnerX, 0.0, s.partnerZ);
            Hit ahead_ = march(s.partner, from - place, r, s.pace, pixel * 3.0, 34);
            if (ahead_.cover > 0.0) seen = mix(seen, shade(art, s.partner, ahead_, place, r, s.partnerRoll, s.pace, s.partnerPaint, pixel * 3.0, false, true, s), ahead_.cover);
        }
        color += seen * mirror * mix(0.85, 1.0, s.light);
    }
    return color;
}

// MARK: Roadside

/// Lamp posts and the guard rail, as flat shapes standing at the kerb. Returns premultiplied color.
static float4 roadside(float3 ro, float3 rd, float pixel, thread const Scene &s) {
    float night = 1.0 - s.light;
    float4 out = float4(0);
    float t = (farLampZ - ro.z) / rd.z;
    float3 p = ro + rd * t;
    float foot = t * pixel + 0.004;
    float off = toLamp(p.x, s.distance, 0.0);
    if (p.y > 0.0 && p.y < 6.5) {
        float post = dashes(p.x + s.distance + 0.045, lampSpacing, 0.09, max(s.blur, foot)) * step(p.y, lampHeight);
        float arm = (1.0 - smoothstep(0.025, 0.025 + foot, abs(p.y - lampHeight + 0.10 * square(off)))) * step(0.0, off) * step(off, 0.9);
        float3 iron = mix(s.verge, float3(0.10, 0.105, 0.12), 0.75) * mix(0.35, 1.1, s.light);
        float solid_ = max(post, arm);
        out = float4(iron * solid_, solid_);
        float2 head = float2(off - 0.95, p.y - lampHeight + 0.14);
        float bar = 1.0 - smoothstep(0.0, foot, box(head, float2(0.26 + 0.3 * s.blur, 0.035), 0.03));
        float3 lit = mix(s.lamp * 5.5, float3(0.6), s.light);
        out = mix(out, float4(lit, 1.0), bar);
        float halo = exp(-length(head * float2(0.8, 1.0)) * 2.1) * 0.55 + exp(-length(head) * 7.0) * 0.9;
        out.rgb += s.lamp * halo * night;
    }
    // The rail, nearer than the posts.
    float u = (kerbZ - 0.12 - ro.z) / rd.z;
    float3 q = ro + rd * u;
    float edge = u * pixel + 0.003;
    float beam = 1.0 - smoothstep(0.0, edge, abs(q.y - 0.52) - 0.115);
    float leg = dashes(q.x + s.distance + 0.05, 2.0, 0.10, max(s.blur, edge)) * step(q.y, 0.45) * step(0.0, q.y);
    float solid_ = max(beam, leg);
    if (solid_ > 0.0) {
        float fold = (q.y - 0.52) / 0.115;
        float lamp = exp(-square(toLamp(q.x, s.distance, 0.0) / 3.0));
        float tone = 0.62 + 0.34 * cos(fold * 6.0) + 0.16 * fold;
        float3 steel = float3(0.42, 0.44, 0.48) * (beam > 0.5 ? tone : 0.4);
        steel *= mix(s.skyTop * 1.2 + s.haze * 0.8 + s.lamp * lamp * 0.8 + 0.01, s.skyTop * 0.5 + s.sun * 0.6, s.light);
        // A reflector on every other post.
        float cat = dashes(q.x + s.distance + 0.09, 8.0, 0.18, max(s.blur, edge)) * (1.0 - smoothstep(0.03, 0.03 + edge, abs(q.y - 0.52)));
        steel += s.lamp * cat * mix(1.6, 0.5, s.light);
        out = mix(out, float4(steel, 1.0), solid_);
    }
    return out;
}

/// Haze lit by the headlights, as a ray passes the two beams.
static float3 beams(float3 ro, float3 rd, float limit, float3 lamp, thread const Scene &s) {
    float3 total = float3(0);
    for (int side = 0; side < 2; side++) {
        float3 from = float3(lamp.x, lamp.y, side == 0 ? lamp.z : -lamp.z);
        const float3 along = float3(0.9965, -0.083, 0.0);
        // Closest approach of the view ray to the beam's axis.
        float3 w = ro - from;
        float b = dot(rd, along), d = dot(rd, w), e = dot(along, w);
        float k = 1.0 - b * b;
        float t = (b * e - d) / k, u = (e - b * d) / k;
        if (u < 0.05 || t < 0.0 || t > limit) continue;
        float gap = length((ro + rd * t) - (from + along * u));
        float width = 0.035 + 0.13 * u;
        total += exp(-square(gap / width)) * exp(-u * 0.42) / (0.9 + u) * smoothstep(0.0, 0.5, u);
    }
    return total * float3(1.0, 0.95, 0.84);
}

// MARK: Truck

/// The rootshell #: two bars across, two leaning up.
static float hashMark(float2 p) {
    float across = box(float2(p.x, abs(p.y) - 0.17), float2(0.50, 0.066), 0.03);
    p.x -= p.y * 0.24;
    return min(across, box(float2(abs(p.x) - 0.17, p.y), float2(0.066, 0.52), 0.03));
}

/// The truck and the spray behind it, as premultiplied color.
static float4 overtaking(float3 ro, float3 rd, float pixel, thread const Scene &s) {
    if (s.truck < -90.0) return float4(0);
    float3 origin = float3(s.truck, 0.0, truckLane);
    float3 from = ro - origin;
    float4 out = float4(0);

    // Water lifted off the road, hanging behind the last axle.
    float side = (1.0 - from.z) / rd.z;
    float2 wake = (from + rd * side).xy;
    float after = -truckLength + 0.9 - wake.x;
    float mist = smoothstep(0.0, 0.8, after) * exp(-max(after, 0.0) * 0.42) * exp(-max(wake.y, 0.0) * 1.15) * mix(0.14, 0.75, s.wet);
    mist *= 0.55 + 0.75 * noise(float2(wake.x * 1.6 + s.time * 7.0, wake.y * 2.4 - s.time));
    out = float4((mix(s.skyLow * 1.3 + s.haze * 0.6 + s.lamp * 0.05, float3(0.86, 0.90, 0.95), s.light)) * mist, mist);

    float2 span = bounds(from, rd, float3(-truckLength, 0.0, -1.3), float3(0.05, 4.1, 1.5));
    if (span.y < max(span.x, 0.0)) return out;
    float t = max(span.x, 0.0), d = 1.0;
    bool hit = false;
    for (int i = 0; i < 56 && t < span.y; i++) {
        float3 q = from + rd * t;
        d = min(truckBody(q), truckWheel(q));
        if (d < 0.0006 * t) { hit = true; break; }
        t += d * 0.95;
    }
    if (!hit) return out;
    float3 q = from + rd * t;
    const float2 e = float2(1, -1) * 0.004;
    #define TRUCK(v) min(truckBody(v), truckWheel(v))
    float3 n = normalize(e.xyy * TRUCK(q + e.xyy) + e.yyx * TRUCK(q + e.yyx) + e.yxy * TRUCK(q + e.yxy) + e.xxx * TRUCK(q + e.xxx));
    #undef TRUCK
    float3 albedo = s.truckPaint, glow = float3(0);
    float coat = 0.07, rough = 0.12, soft = t * pixel;
    if (truckWheel(q) < truckBody(q)) {
        float r = 1e3;
        for (int i = 0; i < 4; i++) r = min(r, length(q.xy - float2(truckAxles[i], 0.5)));
        int axle = 0;
        for (int i = 1; i < 4; i++) if (abs(q.x - truckAxles[i]) < abs(q.x - truckAxles[axle])) axle = i;
        float2 w = turned(q.xy - float2(truckAxles[axle], 0.5), s.distance * 2.0 + s.time * 26.0);
        float a = atan2(w.y, w.x), sector = 2.0 * M_PI_F / 8.0;
        a -= sector * round(a / sector);
        float hole = length(r * float2(cos(a), sin(a)) - float2(0.205, 0.0)) - 0.036;
        albedo = r > 0.29 ? float3(0.016) : mix(float3(0.03), float3(0.50, 0.51, 0.54), smoothstep(0.0, soft + 0.004, hole));
        if (r > 0.29 && r < 0.305) albedo = float3(0.6);
        coat = r > 0.29 ? 0.03 : 0.12;
        rough = r > 0.29 ? 0.6 : 0.35;
        n = normalize(float3(n.xy * 0.3, n.z));
    } else if (q.x < -2.85 && q.y > 0.63) {
        // The trailer: riveted panels, the mark, and a stripe.
        float3 cream = float3(0.86, 0.84, 0.78);
        float mark = hashMark((q.xy - float2(-7.05, 1.66)) / 1.32) * 1.32;
        albedo = mix(albedo, cream, 1.0 - smoothstep(0.0, 1.5 * soft, mark));
        float band = abs(q.y - 0.86);
        albedo = mix(albedo, s.tail, 1.0 - smoothstep(0.055, 0.055 + soft, band));
        albedo = mix(albedo, cream, 1.0 - smoothstep(0.012, 0.012 + soft, abs(q.y - 0.95)));
        float rib = abs(fract(q.x / 1.15) - 0.5) * 1.15;
        albedo *= 1.0 - 0.35 * (1.0 - smoothstep(0.012, 0.012 + soft, rib));
        float2 lampAt = float2((fract((q.x + 0.4) / 1.53) - 0.5) * 1.53, q.y - 0.71);
        float amber = 1.0 - smoothstep(0.0, soft, box(lampAt, float2(0.065, 0.022), 0.015));
        glow = linear(float3(1.0, 0.60, 0.14)) * (amber * 3.6 + 0.10 * exp(-length(lampAt) * 9.0) * (1.0 - s.light));
    } else if (q.x > -2.4 && q.y > 0.6) {
        float door = box(q.xy - float2(-1.02, 2.08), float2(0.52, 0.36), 0.07);
        if (door < 0.0 && abs(n.z) > 0.6) { albedo = float3(0.012, 0.014, 0.018); coat = 0.2; rough = 0.02; }
        else if (door < 0.03) albedo = float3(0.02);
        if (n.x > 0.5 && q.y > 1.55 && q.y < 2.6) { albedo = float3(0.012, 0.014, 0.018); coat = 0.2; rough = 0.02; }
        float eye = box(float2(q.x + 0.21, q.y - 0.90), float2(0.17, 0.075), 0.05);
        if (eye < 0.0 && abs(q.z) > 0.55) { albedo = float3(0.04); glow = float3(1.0, 0.95, 0.85) * mix(4.0, 1.0, s.light) * smoothstep(0.0, -0.035, eye); }
        float seamX = min(abs(q.x + 1.64), abs(q.x + 0.40));
        albedo *= 1.0 - 0.5 * (1.0 - smoothstep(0.006, 0.006 + soft, seamX)) * step(0.75, q.y);
        float2 pull = float2(q.x + 1.46, q.y - 1.52);
        if (box(pull, float2(0.085, 0.018), 0.015) < 0.0) albedo = float3(0.7);
        albedo = mix(albedo, float3(0.86, 0.84, 0.78), 1.0 - smoothstep(0.045, 0.045 + soft, abs(q.y - 1.22 - 0.10 * q.x)));
    } else {
        albedo = float3(0.03, 0.03, 0.035);
    }
    float3 p = q + origin;
    float pool = exp(-square(toLamp(p.x, s.distance, 8.0) / 3.4));
    float3 light = mix(s.skyLow * 1.2 + s.haze * 0.7 + s.lamp * (0.10 + 0.75 * pool), s.sun * (0.25 + 0.55 * max(dot(n, daylight), 0.0)) + s.skyTop * 0.4, s.light);
    float3 r = reflect(rd, n);
    float fresnel = coat + (1.0 - coat) * pow(1.0 - clamp(-dot(rd, n), 0.0, 1.0), 5.0) * 0.6;
    float3 color = albedo * light * mix(0.35, 1.0, smoothstep(0.0, 0.9, q.y)) + min(surroundings(p, r, rough * 0.5, s), 4.0) * fresnel + glow;
    return out * 0.0 + float4(color, 1.0);
}

// MARK: Weather

/// Rain or snow between the camera and the car, driven back by its speed.
static float3 weather(float3 color, float2 at, thread const Scene &s) {
    if (s.rain > 0.0) {
        for (int i = 0; i < 3; i++) {
            float depth = float(i), scale = 7.0 + 5.0 * depth;
            float lean = 0.10 + 0.022 * s.speed;
            float2 p = float2(at.x + at.y * lean, at.y) * scale;
            p.x += depth * 3.7;
            float column = floor(p.x * 2.4), seed = hash(float2(column, depth + 1.0));
            float fall = p.y * 0.30 + (s.still > 0.5 ? seed : s.time * (2.1 - 0.3 * depth) + seed * 9.0);
            float drop = fract(fall), live = step(0.52, hash(float2(column, floor(fall) + 13.0 * depth)));
            float line = smoothstep(0.10 + 0.02 * depth, 0.0, abs(fract(p.x * 2.4) - 0.5)) * smoothstep(0.0, 0.02, drop) * smoothstep(0.13, 0.05, drop);
            color += (s.skyLow * 0.8 + s.lamp * 0.22 + 0.05) * line * live * (0.55 - 0.12 * depth);
        }
    }
    if (s.snow > 0.0) {
        for (int i = 0; i < 3; i++) {
            float depth = float(i), scale = 4.5 + 4.0 * depth;
            float t = s.still > 0.5 ? 3.0 : s.time;
            float2 p = at * scale + float2(s.distance * 0.16 * scale / 4.5 + 0.25 * sin(t * 0.6 + depth), t * (0.75 + 0.2 * depth));
            float2 cell = floor(p);
            float seed = hash(cell + depth * 17.0);
            float2 off = fract(p) - 0.5 - (float2(hash(cell + 4.0), hash(cell + 9.0)) - 0.5) * 0.6;
            off.x /= 1.0 + 0.10 * s.speed;
            float flake = smoothstep(0.062, 0.022, length(off)) * step(0.55, seed);
            color = mix(color, mix(s.skyLow * 1.2 + 0.34, float3(1.0), s.light), flake * (0.75 - 0.15 * depth));
        }
    }
    return color;
}

// MARK: Finish

static float3 tone(float3 c) {
    // Rolls highlights off toward white and leaves everything below them alone.
    float peak = max(c.r, max(c.g, c.b));
    if (peak <= 0.6) return c;
    float mapped = 0.6 + 0.4 * (1.0 - exp(-(peak - 0.6) / 0.4));
    float3 scaled = c * (mapped / peak);
    return mix(scaled, float3(mapped), smoothstep(1.0, 7.0, peak) * 0.85);
}

static float3 render(float2 position, thread const Scene &s, float scale, texture2d<half> art) {
    // The camera stands at the roadside, a little ahead of the car.
    float metres = 3.95 * s.zoom;                       // seen from top to bottom at the car
    float3 target = float3(0.05 + s.shift, 1.18, 0.0);
    float3 eye = float3(2.75 + s.shift, 1.12, 8.4);
    float3 forward = normalize(target - eye);
    float3 right = normalize(cross(forward, float3(0, 1, 0)));
    float3 up = cross(right, forward);
    float reach = length(target - eye);
    float unit = metres / s.size.y / reach;             // radians per point
    float2 at = (position - 0.5 * s.size) * unit;
    float3 ro = eye;
    float3 rd = normalize(forward + right * at.x - up * at.y);
    float pixel = unit / scale;

    // Nearest first, so what they hide is never worked out.
    float4 truck = overtaking(ro, rd, pixel, s);
    float3 color = float3(0);
    float2 screen = (position - 0.5 * s.size) / s.size.y;
    float depth = 1e4;
    if (truck.a < 1.0) {
        float3 lift = float3(0.0, s.bob, 0.0);
        Hit hero = march(s.hero, ro - lift, rd, 0.0, pixel, 64);
        if (hero.cover > 0.5) depth = hero.t;
        if (hero.cover < 1.0) {
            float t = -ro.y / min(rd.y, -1e-5);
            if (rd.y < -1e-4 && (ro + rd * t).z > strips[2].z) {
                color = road(art, ro, rd, t, pixel, s);
                depth = min(depth, t);
            } else {
                color = backdrop(art, ro, rd, 0.0, s);
            }
            float4 side = roadside(ro, rd, pixel, s);
            color = color * (1.0 - side.a) + side.rgb;
            if (s.partnerX > -90.0) {
                float3 place = float3(s.partnerX, 0.0, s.partnerZ);
                Hit hit = march(s.partner, ro - place, rd, s.pace, pixel, 56);
                if (hit.cover > 0.0) color = mix(color, shade(art, s.partner, hit, place, rd, s.partnerRoll, s.pace, s.partnerPaint, pixel * hit.t, false, false, s), hit.cover);
            }
        }
        if (hero.cover > 0.0) color = mix(color, shade(art, s.hero, hero, lift, rd, s.roll, 0.0, s.paint, pixel * hero.t, true, false, s), hero.cover);
        float3 lamp = s.hero == sport ? float3(2.05, 0.58, 0.72) : s.hero == sedan ? float3(2.28, 0.70, 0.66) : float3(1.42, 0.72, 0.50);
        color += beams(ro, rd, depth, lamp, s) * (mix(0.17, 0.0, s.light) * (1.0 + 1.2 * s.rain) + s.flash * mix(1.1, 0.8, s.light));
        if (s.rider == 1) {
            float4 dog = headOut(art, ro - lift, rd, s);
            color = color * (1.0 - dog.a) + dog.rgb;
        }
    }
    color = color * (1.0 - truck.a) + truck.rgb;
    color = weather(color, screen, s);

    // Edges fall away a little, as the theme's room does.
    float2 corner = position / s.size - 0.5;
    color *= 1.0 - mix(0.55, 0.16, s.light) * smoothstep(0.18, 0.62, dot(corner, corner));
    return color;
}

} // namespace drive

/// The whole card. `values` is packed by `BatteryDriveFrame`; `art` holds the scenery strips.
[[ stitchable ]] half4 batteryDrive(float2 position, half4 color, float scale, device const float *values, int count, texture2d<half> art) {
    using namespace drive;
    if (count < 63) return color;
    Scene s = unpack(values);
    float3 c = encoded(tone(render(position, s, scale, art)));
    float2 q = floor(position * scale);
    c += (hash(q) + hash(q + 17.0) - 1.0) / 255.0;
    return half4(half3(c), 1.0h);
}
