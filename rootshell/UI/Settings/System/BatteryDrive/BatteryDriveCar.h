//
//  BatteryDriveCar.h
//  rootshell
//
//  The cars in the Battery preview as solids, in metres: x toward the nose,
//  y up from the road, z toward the viewer. A body is lofted from four smooth
//  curves along its length, so its reflections flow the way pressed metal's do.
//

#ifndef BatteryDriveCar_h
#define BatteryDriveCar_h

#include <metal_stdlib>
using namespace metal;

/// Kept as one copy. Inlined at every call, these took the card's first compile from under a second to many.
#define SHARED __attribute__((noinline))

namespace drive {

constant int sport = 0;
constant int sedan = 1;
constant int eco = 2;

/// The fixed measurements of one car.
struct Frame {
    float start, step;   // where the curves begin, and the distance between their control points
    float rear, front;   // axles
    float tire, rim;     // radii
    float arch;          // radius of the wheel openings
    float track;         // the wheels' outer face
    float tread;         // half a tire's width
    float belt;          // where the windows begin
    float cabin;         // the cabin's half width at the belt
    float lean;          // how far the cabin's sides lean in per metre of height
    float nose, tail;    // the ends of the body
    float top;           // the highest point
};

constant Frame frames[3] = {
    { -2.56, 0.34, -1.30, 1.36, 0.355, 0.268, 0.402, 0.985, 0.150, 0.76, 0.80, 0.62, 2.26, -2.20, 1.17 },
    { -2.72, 0.36, -1.36, 1.46, 0.335, 0.236, 0.380, 0.920, 0.115, 0.93, 0.80, 0.42, 2.36, -2.36, 1.45 },
    { -1.80, 0.24, -0.98, 1.00, 0.290, 0.185, 0.330, 0.780, 0.090, 0.92, 0.70, 0.26, 1.50, -1.46, 1.55 },
};

/// Control points along each car: body top, half width, roof, and underside.
constant float4 curves[3][16] = {
    {   // A mid-engined sports car: wedge nose, cabin well forward, long engine deck.
        float4(0.82, 0.90, 0.30, 0.34), float4(0.86, 0.95, 0.62, 0.30), float4(0.885, 0.985, 0.84, 0.22), float4(0.90, 1.005, 0.93, 0.17),
        float4(0.885, 1.005, 0.99, 0.15), float4(0.845, 0.975, 1.06, 0.14), float4(0.80, 0.945, 1.13, 0.14), float4(0.77, 0.93, 1.175, 0.14),
        float4(0.76, 0.93, 1.165, 0.14), float4(0.765, 0.94, 1.06, 0.14), float4(0.775, 0.965, 0.90, 0.14), float4(0.775, 0.985, 0.70, 0.14),
        float4(0.735, 0.985, 0.45, 0.14), float4(0.655, 0.95, 0.2, 0.15), float4(0.55, 0.88, 0.0, 0.16), float4(0.44, 0.78, 0.0, 0.18),
    },
    {   // A sedan: upright cabin between a real hood and a real trunk.
        float4(0.93, 0.80, 0.30, 0.34), float4(0.97, 0.87, 0.55, 0.30), float4(1.00, 0.905, 0.86, 0.24), float4(1.01, 0.92, 1.08, 0.20),
        float4(1.00, 0.925, 1.27, 0.18), float4(0.98, 0.92, 1.40, 0.17), float4(0.965, 0.92, 1.455, 0.17), float4(0.955, 0.92, 1.465, 0.17),
        float4(0.95, 0.92, 1.44, 0.17), float4(0.95, 0.92, 1.34, 0.17), float4(0.95, 0.92, 1.15, 0.17), float4(0.94, 0.92, 0.94, 0.17),
        float4(0.905, 0.915, 0.70, 0.18), float4(0.85, 0.89, 0.4, 0.20), float4(0.77, 0.84, 0.1, 0.22), float4(0.68, 0.76, 0.0, 0.26),
    },
    {   // A microcar: nearly all cabin, on tiny wheels.
        float4(0.95, 0.66, 0.70, 0.34), float4(0.98, 0.72, 1.12, 0.30), float4(0.99, 0.765, 1.36, 0.24), float4(0.985, 0.78, 1.48, 0.20),
        float4(0.975, 0.785, 1.54, 0.18), float4(0.965, 0.785, 1.565, 0.18), float4(0.955, 0.785, 1.57, 0.18), float4(0.95, 0.785, 1.56, 0.18),
        float4(0.95, 0.785, 1.52, 0.18), float4(0.95, 0.785, 1.42, 0.18), float4(0.95, 0.785, 1.24, 0.18), float4(0.935, 0.78, 1.02, 0.19),
        float4(0.895, 0.765, 0.78, 0.21), float4(0.82, 0.73, 0.4, 0.24), float4(0.72, 0.66, 0.0, 0.28), float4(0.60, 0.56, 0.0, 0.32),
    },
};

static inline float square(float x) { return x * x; }

/// A bell of unit height, near enough to exp(-x²) and much cheaper.
static inline float bell(float x) {
    float t = max(1.0 - 0.21 * x * x, 0.0);
    return square(square(t));
}

/// The larger of two distances, with the edge between them rounded by `k`.
static inline float smax(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return max(a, b) + h * h * k * 0.25;
}

static inline float smin(float a, float b, float k) { return -smax(-a, -b, k); }

static inline float2 turned(float2 p, float angle) {
    float c = cos(angle), s = sin(angle);
    return float2(c * p.x + s * p.y, c * p.y - s * p.x);
}

static inline float box(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

static inline float box(float3 p, float3 b, float r) {
    float3 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0) - r;
}

/// A car's four curves at `x` and their slopes: a uniform cubic B-spline, smooth to its second derivative.
static float4 loft(int kind, float x, thread float4 &slope) {
    constant Frame &f = frames[kind];
    float u = clamp((x - f.start) / f.step, 1.0, 13.999);
    int i = int(u);
    float t = u - float(i), s = 1.0 - t;
    constant float4 *p = curves[kind] + i - 1;
    slope = (-0.5 * s * s * p[0] + (1.5 * t * t - 2.0 * t) * p[1] + (-1.5 * t * t + t + 0.5) * p[2] + 0.5 * t * t * p[3]) / f.step;
    return (s * s * s * p[0] + (3.0 * t * t * t - 6.0 * t * t + 4.0) * p[1] + (-3.0 * t * t * t + 3.0 * t * t + 3.0 * t + 1.0) * p[2] + t * t * t * p[3]) / 6.0;
}

/// The cabin alone, from the belt up.
static float cabin(int kind, float3 q, float4 v, float4 slope) {
    constant Frame &f = frames[kind];
    float az = abs(q.z);
    // Screens wrap around toward the sides.
    float roof = v.z + slope.z * (q.x > 0.0 ? 1.0 : -1.0) * 0.16 * az * az;
    float top = (q.y - (roof - 0.09 * az * az)) / sqrt(1.0 + slope.z * slope.z);
    float side = (az - (f.cabin - f.lean * (q.y - f.belt) - 0.25 * square(q.y - f.belt))) / sqrt(1.0 + f.lean * f.lean);
    return max(smax(top, side, kind == eco ? 0.26 : 0.17), f.belt - 0.25 - q.y);
}

/// Everything pressed from sheet metal, cabin included.
static float shell(int kind, float3 q) {
    constant Frame &f = frames[kind];
    float4 slope, v = loft(kind, q.x, slope);
    float az = abs(q.z);
    float2 wheel = q.xy - float2(q.x > 0.5 * (f.rear + f.front) ? f.front : f.rear, f.tire);
    float around = length(wheel);

    // Fenders stand above the hood, and the openings carry a rolled lip.
    float bulge = bell(wheel.x / (f.arch * 1.15));
    float fender = (kind == sport ? 0.085 : kind == sedan ? 0.02 : 0.03) * bulge * smoothstep(0.35, 0.8, az / v.y);
    float lip = (kind == sport ? 0.028 : 0.022) * bell((around - f.arch) / 0.055);

    // Below the shoulder the flank tucks under; a hollow along the doors catches the light.
    float shoulder = kind == sport ? 0.62 : kind == sedan ? 0.74 : 0.70;
    float drop = q.y - shoulder;
    float tuck = drop < 0.0 ? 0.32 * drop * drop : (kind == eco ? 0.45 : 0.9) * drop * drop;
    float between = smoothstep(f.rear + 0.25, f.rear + 0.75, q.x) * (1.0 - smoothstep(f.front - 0.75, f.front - 0.3, q.x));
    float hollow = (kind == sport ? 0.075 : kind == sedan ? 0.03 : 0.012) * between * bell((q.y - (kind == sport ? 0.43 : 0.47)) / 0.13);

    float top = (q.y - (v.x + fender - (kind == sport ? 0.07 : 0.1) * az * az)) / sqrt(1.0 + slope.x * slope.x);
    float side = (az - (v.y - tuck - hollow + lip)) / sqrt(1.0 + slope.y * slope.y);
    float bottom = v.w - q.y;

    // Rounded in plan and in profile.
    float reach = kind == sport ? 0.34 : 0.26;
    float nose, tail;
    if (kind == sport) {
        nose = q.x - (f.nose - reach * az * az - 0.9 * square(max(q.y - 0.30, 0.0)) - 0.35 * max(q.y - 0.34, 0.0));
        tail = (f.tail + 0.16 * az * az + 0.22 * max(0.5 - q.y, 0.0)) - q.x;
    } else if (kind == sedan) {
        nose = q.x - (f.nose - reach * az * az - 0.55 * square(q.y - 0.48));
        tail = (f.tail + 0.17 * az * az + 0.4 * square(q.y - 0.62)) - q.x;
    } else {
        nose = q.x - (f.nose - 0.34 * az * az - 0.55 * square(q.y - 0.50));
        tail = (f.tail + 0.26 * az * az + 0.22 * square(q.y - 0.62)) - q.x;
    }
    float round = kind == sport ? 0.11 : kind == sedan ? 0.13 : 0.2;
    float d = smax(top, side, round);
    d = smax(d, smax(nose, tail, 0.05), kind == eco ? 0.24 : 0.16);
    d = smax(d, bottom, 0.07);

    if (q.y > f.belt - 0.30) {
        float glass = max(cabin(kind, q, v, slope), tail * 0.9);
        d = smin(d, glass, kind == sport ? 0.05 : 0.035);
    }

    // Wheel openings, open to the outside only.
    float well = max(around - f.arch, (f.track - 0.42) - az);
    d = smax(d, -well, 0.018);

    if (q.y > 0.75) return d;
    if (kind == sport) {
        // Side intakes ahead of the rear wheels, and the mouth under the nose.
        float2 in = turned(q.xy - float2(-0.66, 0.52), -0.12);
        float duct = box(float3(in.x - 0.35 * in.y, in.y, az - 1.0), float3(0.17, 0.12, 0.26), 0.05);
        d = smax(d, -duct, 0.03);
        float mouth = box(float3(q.x - 2.22, q.y - 0.27, az - 0.5), float3(0.2, 0.05, 0.27), 0.03);
        d = smax(d, -mouth, 0.02);
    } else if (kind == sedan) {
        float mouth = box(float3(q.x - 2.38, q.y - 0.34, q.z), float3(0.12, 0.075, 0.56), 0.04);
        d = smax(d, -mouth, 0.02);
    }
    return d;
}

/// Tires, rims, and dished faces. The spokes are painted on, since a turning wheel is mostly blur.
static float wheels(int kind, float3 q) {
    constant Frame &f = frames[kind];
    float2 w = q.xy - float2(q.x > 0.5 * (f.rear + f.front) ? f.front : f.rear, f.tire);
    float r = length(w), z = abs(q.z) - (f.track - f.tread);
    float tire = box(float2(r - 0.5 * (f.tire + f.rim), z), float2(0.5 * (f.tire - f.rim), f.tread), 0.045);
    if (r > f.rim + 0.03) return tire;
    float lip = max(abs(r - f.rim + 0.008) - 0.014, abs(z) - f.tread * 0.98);
    float face = max(r - f.rim, z - (f.tread * 0.80 - 0.045 * smoothstep(1.0, 0.25, r / f.rim)));
    float hub = max(r - 0.042, abs(z - f.tread * 0.78) - 0.012);
    return min(min(tire, lip), min(face, hub));
}

/// How much of a wheel's face is metal at `w`, averaged over the angle it turns through while the shutter is open.
static float spokes(int kind, float2 w, float roll, float sweep, float pixel) {
    constant Frame &f = frames[kind];
    float r = length(w), a = atan2(w.y, w.x) + roll, total = 0.0;
    const float sector = 2.0 * M_PI_F / (kind == eco ? 8.0 : 5.0);
    for (int i = 0; i < 6; i++) {
        float b = a + sweep * (float(i) + 0.5) / 6.0;
        b -= sector * round(b / sector);
        float2 s = r * float2(cos(b), abs(sin(b)));
        float d;
        if (kind == sport) {
            // Five spokes, each splitting in two before the rim.
            d = box(turned(s - float2(0.56 * f.rim, 0.034), 0.19), float2(0.52 * f.rim, 0.0155), 0.006);
        } else if (kind == sedan) {
            d = s.y - 0.021 - 0.10 * s.x;
        } else {
            // A pressed steel wheel, pierced around its edge.
            d = 0.020 - length(s - float2(0.74 * f.rim, 0.0));
        }
        total += 1.0 - smoothstep(-0.6 * pixel, 0.9 * pixel, d);
    }
    return total / 6.0;
}

/// Mirrors, wing, and whatever else is bolted on. `pace` adds the light bar of a pace car.
static float fittings(int kind, float3 q, float pace) {
    float az = abs(q.z);
    float d;
    if (kind == sport) {
        float3 m = float3(q.x - 0.72 + 0.12 * (az - 0.9), q.y - 0.90, az - 0.93);
        d = (length(m / float3(0.09, 0.052, 0.115)) - 1.0) * 0.05;
        d = min(d, box(float3(q.x - 0.78 - 0.3 * (az - 0.8), q.y - 0.845, az - 0.82), float3(0.028, 0.012, 0.09), 0.01));
        // The wing on two swan necks.
        float2 blade = turned(q.xy - float2(-2.02, 1.105), 0.10);
        float foil = max(box(float2(blade.x, blade.y + 0.5 * blade.x * blade.x), float2(0.17, 0.014), 0.012), az - 0.86);
        d = min(d, foil * 0.95);
        d = min(d, box(float3(blade.x + 0.03 + 0.5 * blade.y, blade.y + 0.012, az - 0.862), float3(0.165, 0.052, 0.007), 0.006));
        d = min(d, box(float3(q.x + 1.98 - 0.25 * (q.y - 0.9), q.y - 0.97, az - 0.5), float3(0.05, 0.13, 0.010), 0.008));
        // Splitter and sills in bare carbon.
        d = min(d, box(float3(q.x - 2.02 + 0.30 * az * az, q.y - 0.125, q.z), float3(0.24, 0.012, 0.90), 0.01));
    } else if (kind == sedan) {
        float3 m = float3(q.x - 0.80 + 0.15 * (az - 0.95), q.y - 1.01, az - 0.97);
        d = (length(m / float3(0.075, 0.062, 0.105)) - 1.0) * 0.06;
        d = min(d, box(float3(q.x - 0.84, q.y - 0.965, az - 0.88), float3(0.03, 0.014, 0.07), 0.01));
    } else {
        float3 m = float3(q.x - 0.66, q.y - 1.03, az - 0.84);
        d = (length(m / float3(0.06, 0.07, 0.085)) - 1.0) * 0.06;
        d = min(d, box(float3(q.x - 0.68, q.y - 0.985, az - 0.76), float3(0.02, 0.012, 0.07), 0.01));
        if (pace > 0.0) {
            d = min(d, box(q - float3(-0.10, 1.665, 0.0), float3(0.17, 0.058, 0.46), 0.045));
            d = min(d, box(float3(abs(q.x + 0.10) - 0.10, q.y - 1.58, az - 0.3), float3(0.02, 0.05, 0.03), 0.01));
        }
    }
    return d;
}

constant int partShell = 0;
constant int partWheels = 1;
constant int partFittings = 2;

/// How far `q` is from anything the fittings could reach, so most steps can skip them.
static float fittingsBound(int kind, float3 q, float pace) {
    float az = abs(q.z);
    float mirrors = box(float3(q.x - 0.74, q.y - (kind == sport ? 0.88 : 1.01), az - 0.90), float3(0.17, 0.11, 0.18), 0.0);
    if (kind == sport) {
        float wing = box(q - float3(-2.0, 0.98, 0.0), float3(0.26, 0.24, 0.90), 0.0);
        float splitter = box(q - float3(1.90, 0.125, 0.0), float3(0.42, 0.03, 0.93), 0.0);
        return min(mirrors, min(wing, splitter));
    }
    return pace > 0.0 ? min(mirrors, box(q - float3(-0.10, 1.63, 0.0), float3(0.19, 0.11, 0.48), 0.0)) : mirrors;
}

SHARED static float part(int which, int kind, float3 q, float pace) {
    return which == partShell ? shell(kind, q) : which == partWheels ? wheels(kind, q) : fittings(kind, q, pace);
}

static float carDistance(int kind, float3 q, float pace, thread int &which) {
    constant Frame &f = frames[kind];
    float d = shell(kind, q);
    which = partShell;
    float2 w = q.xy - float2(q.x > 0.5 * (f.rear + f.front) ? f.front : f.rear, f.tire);
    if (max(length(w) - f.tire, abs(abs(q.z) - (f.track - f.tread)) - f.tread) < d) {
        float wheel = wheels(kind, q);
        if (wheel < d) { d = wheel; which = partWheels; }
    }
    if (fittingsBound(kind, q, pace) < d) {
        float extra = fittings(kind, q, pace);
        if (extra < d) { d = extra; which = partFittings; }
    }
    return d;
}

// MARK: Truck

/// The box truck that overtakes when the car changes. Its front bumper is at x = 0, its lane at z = 0.
constant float truckLength = 12.1;
constant float truckLane = 3.75;
constant float truckAxles[4] = { -0.95, -3.75, -10.3, -11.25 };

/// The nearest axle's wheels.
static float truckWheel(float3 q) {
    float x = q.x > -2.35 ? truckAxles[0] : q.x > -7.0 ? truckAxles[1] : q.x > -10.78 ? truckAxles[2] : truckAxles[3];
    float r = length(q.xy - float2(x, 0.5));
    float tire = box(float2(r - 0.38, abs(q.z) - 1.08), float2(0.12, 0.15), 0.05);
    return min(tire, max(r - 0.29, abs(abs(q.z) - 1.10) - 0.09 + 0.10 * smoothstep(0.05, 0.27, r)));
}

static float truckBody(float3 q) {
    float az = abs(q.z);
    float trailer = box(q - float3(-7.5, 2.35, 0.0), float3(4.6, 1.70, 1.23), 0.05);
    float skirt = box(float3(q.x + 7.05, q.y - 0.42, az - 1.17), float3(2.65, 0.25, 0.025), 0.02);
    float cab = box(q - float3(-1.15, 1.85, 0.0), float3(1.13, 1.42, 1.16), 0.20);
    cab = smax(cab, (q.x + 0.18 + 0.30 * (q.y - 1.5)) * 0.95, 0.15);
    cab = max(cab, min(0.575 - length(q.xy - float2(truckAxles[0], 0.5)), az - 0.86));
    float frame = box(q - float3(-6.2, 0.72, 0.0), float3(5.8, 0.12, 0.8), 0.03);
    float mirror = box(float3(q.x + 0.42, q.y - 1.85, az - 1.36), float3(0.05, 0.24, 0.09), 0.04);
    return min(min(trailer, skirt), min(min(cab, frame), mirror));
}

} // namespace drive

#endif
