//
//  HolidayLights.metal
//  rootshell
//
//  The string of lamps around the Settings logo, raymarched once and relit
//  every frame. Light adds, so what each lamp does to the picture on its own
//  (its glass and filament, the pool it throws on the row, the color it lays
//  on the logo, its neighbors' reflections and shadows) is stored as one HDR
//  tile at full power. A frame is those tiles summed at the lamps' levels
//  over the picture the room's own light makes, then toned for the display.
//

#include <metal_stdlib>
using namespace metal;

namespace holiday {

struct Lamp { float3 anchor; float scale; float3 side; float seed; float3 axis; float power; float3 front; float3 glass; };

struct Scene {
    float pixels, unit, eye, wall;       // stage pixels, pixels per point, viewer and row depth
    int cordCount; float cordLength, cordTurns; bool onLight;
    float3 row; int lamps;
};

// MARK: Proportions, in points along a lamp's axis from the cord

constant float socketBack = -2.7;
constant float socketMouth = 6.3;
constant float glassBase = 7.7;
constant float glassLength = 22.0;
constant float glassRadius = 6.7;
constant float neckRadius = 3.45;
constant float filamentHeight = glassBase + 9.4;
constant float strandRadius = 0.92;
constant float strandOffset = 0.80;
constant float logoHalf = 72.0;
constant float logoCorner = 32.6;
constant float logoRound = 5.0;

/// Toward the room's window: above, a little left, in front.
constant float3 window = float3(-0.3437, -0.6110, 0.7131);

enum Kind { onRow, onLogo, onCord, onSocket, onBrass };

struct Hit {
    float3 p, n, albedo, f0;
    float rough;
    float open;   // how much of the room this point can see
    int kind, lamp;
};

struct Glass { float3 p0, n0, p1, n1, o, d; int lamp; };  // lamp space

// MARK: Small helpers

static float hash(float n) { return fract(sin(n * 12.9898) * 43758.5453); }

static float ripple(float x, float seed) {
    float i = floor(x), f = x - i;
    f = f * f * (3.0 - 2.0 * f);
    return mix(hash(i + seed * 61.0), hash(i + 1.0 + seed * 61.0), f);
}

static float3 toLamp(float3 v, thread const Lamp &l) { return float3(dot(v, l.side), dot(v, l.axis), dot(v, l.front)); }
static float3 fromLamp(float3 v, thread const Lamp &l) { return l.side * v.x + l.axis * v.y + l.front * v.z; }

static Lamp lampAt(constant float4 *data, int index) {
    constant float4 *d = data + index * 5;
    Lamp l;
    l.anchor = d[0].xyz; l.scale = d[0].w;
    l.side = d[1].xyz; l.seed = d[1].w;
    l.axis = d[2].xyz; l.power = d[2].w;
    l.front = d[3].xyz;
    l.glass = d[4].xyz;
    return l;
}

static float2 project(float3 p, float eye) { return p.xy * eye / (eye - p.z); }

static float logoDistance(float2 p) {
    float2 q = abs(p) - (logoHalf - logoCorner);
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - logoCorner;
}

/// Closest approach of the segments ab and cd: parameters along each, and the gap.
static float3 approach(float3 a, float3 b, float3 c, float3 d) {
    float3 u = b - a, v = d - c, w = a - c;
    float uu = dot(u, u), uv = dot(u, v), vv = dot(v, v), uw = dot(u, w), vw = dot(v, w);
    float det = max(uu * vv - uv * uv, 1e-5);
    float s = saturate((uv * vw - vv * uw) / det);
    float t = saturate((uv * s + vw) / max(vv, 1e-5));
    s = saturate((uv * t - uw) / max(uu, 1e-5));
    return float3(s, t, length(w + u * s - v * t));
}

// MARK: Lamp solids

/// Radius of the glass at `y` along the lamp.
static float glassProfile(float y) {
    float along = (y - glassBase) / glassLength;
    if (along <= 0.0) return neckRadius;
    if (along >= 1.0) return 0.0;
    const float widest = 0.36;
    if (along < widest) return mix(neckRadius, glassRadius, pow(sin(M_PI_2_F * along / widest), 0.92));
    float taper = (along - widest) / (1.0 - widest);
    return glassRadius * pow(1.0 - pow(taper, 1.72), 0.62);
}

static float glassField(float3 p) {
    float radial = length(p.xz);
    float d = radial - glassProfile(p.y);
    float tip = length(float3(p.x, p.y - (glassBase + glassLength), p.z));
    return p.y > glassBase + glassLength ? max(d, tip) : max(d, glassBase - p.y);
}

static float3 glassNormal(float3 p) {
    const float e = 0.06;
    float slope = (glassProfile(p.y + e) - glassProfile(p.y - e)) / (2.0 * e);
    slope = clamp(slope, -9.0, 3.0);
    float2 out = p.xz / max(length(p.xz), 1e-4);
    return normalize(float3(out.x, -slope, out.y));
}

/// The molded socket with its ribs and rolled lip, and the brass of the base above it.
static float socketField(float3 p, thread bool &brass) {
    float radial = length(p.xz);
    float around = atan2(p.z, p.x);
    float body = 4.25 + 0.05 * p.y;
    float ribs = smoothstep(-1.6, -0.6, p.y) * (1.0 - smoothstep(3.6, 4.3, p.y));
    body += ribs * 0.20 * smoothstep(-0.55, 0.55, cos(around * 15.0));
    float lip = p.y - 5.1;
    body += 0.62 * sqrt(saturate(1.0 - lip * lip / 1.3));
    float2 q = float2(radial - body + 0.7, abs(p.y - 0.5 * (socketBack + socketMouth)) - 0.5 * (socketMouth - socketBack) + 0.7);
    float plastic = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - 0.7;
    float screw = neckRadius + 0.30 + 0.22 * sin(p.y * 5.2 + around);
    float base = max(radial - screw, max(socketMouth - 1.0 - p.y, p.y - glassBase - 0.45));
    brass = base < plastic;
    return min(plastic, base);
}

static bool marchSocket(float3 o, float3 d, thread float &t, thread float3 &n, thread bool &brass) {
    const float3 center = float3(0, 2.8, 0);
    float mid = dot(center - o, d);
    float gap = length(o + d * mid - center);
    if (gap > 8.4) return false;
    t = mid - 8.4;
    for (int i = 0; i < 56; ++i) {
        float f = socketField(o + d * t, brass);
        if (f < 0.012) {
            float3 p = o + d * t;
            bool ignored;
            const float2 e = float2(0.05, -0.05);
            n = normalize(e.xyy * socketField(p + e.xyy, ignored) + e.yyx * socketField(p + e.yyx, ignored)
                        + e.yxy * socketField(p + e.yxy, ignored) + e.xxx * socketField(p + e.xxx, ignored));
            return true;
        }
        t += f * 0.75;
        if (t > mid + 8.4) break;
    }
    return false;
}

static bool marchGlass(float3 o, float3 d, thread Glass &g, thread float &enter) {
    const float3 center = float3(0, glassBase + 0.5 * glassLength, 0);
    const float bound = 12.4;
    float mid = dot(center - o, d);
    if (length(o + d * mid - center) > bound) return false;
    float t = mid - bound;
    bool found = false;
    for (int i = 0; i < 64; ++i) {
        float f = glassField(o + d * t);
        if (f < 0.008) { found = true; break; }
        t += f * 0.55;
        if (t > mid + bound) break;
    }
    if (!found) return false;
    enter = t;
    g.p0 = o + d * t;
    g.n0 = glassNormal(g.p0);
    t += 0.12;
    for (int i = 0; i < 48; ++i) {
        float f = glassField(o + d * t);
        if (f > -0.01) break;
        t += -f * 0.6;
    }
    g.p1 = o + d * t;
    g.n1 = g.p1.y < glassBase + 0.2 ? float3(0, -1, 0) : glassNormal(g.p1);
    g.o = o; g.d = d;
    return true;
}

// MARK: Cord

struct CordPoint { float across, along, height; float2 tangent, normal; };

static CordPoint cordAt(float2 q, int near, constant float4 *cord, thread const Scene &s) {
    CordPoint best;
    float closest = 1e9;
    for (int step = -4; step <= 4; ++step) {
        int i = (near + step + s.cordCount) % s.cordCount, j = (i + 1) % s.cordCount;
        float4 a = cord[i], b = cord[j];
        float2 ab = b.xy - a.xy;
        float h = saturate(dot(q - a.xy, ab) / dot(ab, ab));
        float2 r = q - a.xy - ab * h;
        float d = dot(r, r);
        if (d < closest) {
            closest = d;
            // Turn the tangent smoothly through the joints.
            float2 before = a.xy - cord[(i + s.cordCount - 1) % s.cordCount].xy, after = cord[(j + 1) % s.cordCount].xy - b.xy;
            float2 smooth = mix(normalize(normalize(before) + normalize(ab)), normalize(normalize(ab) + normalize(after)), h);
            best.tangent = normalize(smooth);
            best.normal = float2(-best.tangent.y, best.tangent.x);
            best.across = sign(dot(r, best.normal)) * sqrt(d);
            float end = j == 0 ? s.cordLength : b.w;
            best.along = mix(a.w, end, h);
            best.height = mix(a.z, b.z, h);
        }
    }
    return best;
}

static int cordNear(float2 q, texture2d<ushort> index, thread const Scene &s) {
    float scale = float(index.get_width()) / s.pixels * s.unit;
    int2 at = int2(q * scale + 0.5 * float(index.get_width()));
    return index.read(uint2(clamp(at, 0, int(index.get_width()) - 1))).r;
}

/// Two strands wound about each other, solved as cylinders along the cord.
static bool hitCord(float2 q, CordPoint c, thread const Scene &s, thread float &z, thread float3 &n, thread float &twist) {
    float rate = 2.0 * M_PI_F * s.cordTurns / s.cordLength;
    bool found = false;
    z = -1e9;
    for (int k = 0; k < 2; ++k) {
        float phase = c.along * rate + float(k) * M_PI_F;
        float swing = strandOffset * cos(phase), rise = strandOffset * sin(phase);
        float slant = -strandOffset * rate * sin(phase), climb = strandOffset * rate * cos(phase);
        float x = (c.across - swing) / sqrt(1.0 + slant * slant);
        if (abs(x) >= strandRadius) continue;
        float up = sqrt(strandRadius * strandRadius - x * x);
        float top = c.height + rise + up;
        if (top > z) {
            z = top;
            float3 t = normalize(float3(c.tangent + c.normal * slant, climb));
            float3 m = float3(c.normal * x, up);
            n = normalize(m - t * dot(m, t));
            twist = rise;
            found = true;
        }
    }
    return found;
}

// MARK: Shadows

/// Light left after a capsule between `p` and `to`, a source about `size` across.
static float past(float3 p, float3 to, float3 a, float3 b, float radius, float size) {
    float3 m = approach(p, to, a, b);
    float spread = clamp(size * m.x / max(1.0 - m.x, 0.08), 0.18, 7.0);
    return smoothstep(-spread, spread, m.z - radius);
}

/// Colored glass passes some of its own color; the socket passes nothing.
static float3 lampShadow(float3 p, float3 to, thread const Lamp &l, float size) {
    float3 a = l.anchor + l.axis * (glassBase + 4.6) * l.scale, b = l.anchor + l.axis * (glassBase + glassLength - 5.0) * l.scale;
    float glass = past(p, to, a, b, 5.9 * l.scale, size);
    float3 c = l.anchor - l.axis * 0.4 * l.scale, d = l.anchor + l.axis * 5.6 * l.scale;
    float socket = past(p, to, c, d, 4.6 * l.scale, size);
    return mix(l.glass * l.glass * 0.55, float3(1), glass) * socket;
}

// MARK: The room

static float3 roomLight(float3 r, bool onLight) {
    float up = -r.y;
    float3 color = mix(float3(0.035, 0.037, 0.045), float3(0.20, 0.215, 0.25), smoothstep(-0.5, 1.0, up)) * (onLight ? 2.6 : 1.0);
    float facing = dot(r, window);
    if (facing > 0.0) {
        float3 across = normalize(cross(window, float3(0, 1, 0))), high = cross(across, window);
        float2 q = float2(dot(r, across), dot(r, high)) / facing;
        float pane = smoothstep(0.34, 0.24, abs(q.x)) * smoothstep(0.56, 0.44, abs(q.y));
        color += pane * float3(11.0, 10.8, 10.4);
    }
    // A dim second source low on the right keeps the far edges legible.
    float fill = saturate(dot(r, normalize(float3(0.85, 0.25, 0.35))));
    color += float3(0.75, 0.8, 0.95) * pow(fill, 18.0) * (onLight ? 1.3 : 0.7);
    return color;
}

static float3 fresnel(float3 f0, float c) { return f0 + (1.0 - f0) * pow(saturate(1.0 - c), 5.0); }

static float lobe(float nh, float rough) {
    float a = rough * rough, d = nh * nh * (a * a - 1.0) + 1.0;
    return a * a / (M_PI_F * d * d);
}

// MARK: What a ray meets

/// `q` is jittered to antialias shapes; the artwork is read at the pixel's own `center`, one texel to a pixel.
static Hit trace(float2 q, float2 center, texture2d<float> logo, texture2d<ushort> index, constant float4 *lamps, constant float4 *cord,
                 thread const Scene &s, thread Glass &glass) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float3 eye = float3(0, 0, s.eye);
    float3 view = normalize(float3(q, 0) - eye);
    Hit h;
    h.lamp = -1;
    h.open = 1.0;
    glass.lamp = -1;

    float2 uv = q / (2.0 * logoHalf) + 0.5;
    float4 texel = float4(0);
    if (all(uv > 0.0) && all(uv < 1.0)) texel = logo.sample(smooth, uv, level(0));
    if (texel.a > 0.5) {
        h.kind = onLogo;
        float edge = logoDistance(q);
        float drop = clamp(edge + logoRound, 0.0, logoRound * 0.985);
        float height = sqrt(logoRound * logoRound - drop * drop);
        h.p = float3(q, height - logoRound);
        float2 out = normalize(float2(logoDistance(q + float2(0.5, 0)) - logoDistance(q - float2(0.5, 0)),
                                      logoDistance(q + float2(0, 0.5)) - logoDistance(q - float2(0, 0.5))) + 1e-5);
        float3 n = float3(out * drop, height) / logoRound;
        // The artwork's own bevels: brighter is taken as higher.
        const float e = 0.55 / (2.0 * logoHalf);
        float mip = max(0.0, log2(s.unit * 0.8));
        const float3 luma = float3(0.23, 0.69, 0.08);
        float2 slope = float2(dot(logo.sample(smooth, uv + float2(e, 0), level(mip)).rgb - logo.sample(smooth, uv - float2(e, 0), level(mip)).rgb, luma),
                              dot(logo.sample(smooth, uv + float2(0, e), level(mip)).rgb - logo.sample(smooth, uv - float2(0, e), level(mip)).rgb, luma));
        n.xy -= clamp(slope * 2.6, -0.85, 0.85);
        h.n = normalize(n);
        float4 art = logo.sample(smooth, center / (2.0 * logoHalf) + 0.5, level(0));
        h.albedo = art.a > 0.9 ? art.rgb / art.a : texel.rgb / texel.a;
        h.f0 = float3(0.16);
        h.rough = 0.46;
    } else {
        h.kind = onRow;
        h.p = float3(q * (s.eye - s.wall) / s.eye, s.wall);
        h.n = float3(0, 0, 1);
        h.albedo = float3(0.30);
        h.f0 = float3(0.0);
        h.rough = 1.0;
    }
    float t = distance(eye, h.p);

    float2 atCord = q * (s.eye - 2.0) / s.eye;
    CordPoint c = cordAt(atCord, cordNear(atCord, index, s), cord, s);
    if (abs(c.across) < 2.4) {
        float z, twist; float3 n;
        if (hitCord(atCord, c, s, z, n, twist) && z > h.p.z) {
            h.kind = onCord;
            h.p = float3(atCord, z);
            h.n = n;
            h.albedo = float3(0.020, 0.074, 0.032);
            h.f0 = float3(0.045);
            h.rough = 0.36;
            h.open = 0.35 + 0.65 * smoothstep(-0.9, 1.6, twist + n.z * strandRadius);
            t = distance(eye, h.p);
        }
    }

    float enter = 1e9;
    for (int i = 0; i < s.lamps; ++i) {
        Lamp l = lampAt(lamps, i);
        float2 middle = project(l.anchor + l.axis * 14.0 * l.scale, s.eye);
        if (distance_squared(q, middle) > 23.0 * 23.0) continue;
        float3 o = toLamp(eye - l.anchor, l) / l.scale, d = toLamp(view, l);
        float near; float3 n; bool brass;
        if (marchSocket(o, d, near, n, brass) && near * l.scale < t) {
            t = near * l.scale;
            h.kind = brass ? onBrass : onSocket;
            h.lamp = i;
            h.p = eye + view * t;
            h.n = fromLamp(n, l);
            float y = (o + d * near).y;
            if (brass) {
                h.albedo = float3(0.02);
                h.f0 = float3(0.86, 0.60, 0.27);
                h.rough = 0.30;
                h.open = 0.35 + 0.5 * smoothstep(socketMouth, glassBase, y);
            } else {
                h.albedo = float3(0.018, 0.078, 0.034);
                h.f0 = float3(0.045);
                h.rough = 0.34;
                h.open = 0.45 + 0.55 * smoothstep(-2.5, 2.5, y);
            }
        }
        Glass g;
        if (marchGlass(o, d, g, near) && near * l.scale < min(t, enter)) {
            enter = near * l.scale;
            glass = g;
            glass.lamp = i;
        }
    }
    return h;
}

// MARK: Light from one lamp

/// How the lamp throws light around itself: dark behind the socket, and
/// uneven where the glass and the filament's supports get in the way.
static float thrown(float3 direction, thread const Lamp &l, bool patterned) {
    float3 d = toLamp(direction, l);
    float ahead = smoothstep(-0.95, -0.72, d.y);
    if (!patterned) return ahead;
    float around = atan2(d.z, d.x) / (2.0 * M_PI_F) + 0.5;
    float fan = ripple(around * 23.0, l.seed) * 0.6 + ripple(around * 51.0, l.seed + 3.0) * 0.4;
    float rings = 0.5 + 0.5 * sin(d.y * 17.0 + 5.0 * l.seed);
    return ahead * (0.74 + 0.34 * fan + 0.14 * rings * smoothstep(0.0, 0.6, abs(d.y)));
}

static float3 lampOn(thread const Hit &h, float3 view, int source, constant float4 *lamps, constant float4 *cord,
                     texture2d<ushort> index, thread const Scene &s) {
    Lamp l = lampAt(lamps, source);
    // Near the glass, the light comes from its nearest side rather than the filament.
    float3 a = l.anchor + l.axis * (glassBase + 4.0) * l.scale, ab = l.axis * 11.0 * l.scale;
    float3 from = a + ab * saturate(dot(h.p - a, ab) / dot(ab, ab));
    float3 middle = l.anchor + l.axis * filamentHeight * l.scale;
    // Seen from the logo the lamps stand taller than they are, to reach across its face.
    if (h.kind == onLogo) { middle.z += 8.0; from = middle; }
    from = mix(from, middle, smoothstep(8.0, 26.0, distance(h.p, middle)));
    float3 away = h.p - from;
    float reach = length(away);
    float3 lit = from + away / max(reach, 1e-3) * min(5.6 * l.scale, reach * 0.7);
    float3 to = lit - h.p;
    float d2 = dot(to, to);
    float3 toward = to / sqrt(max(d2, 1e-4));

    bool flat = h.kind == onRow || h.kind == onLogo;
    float strength = 520.0 / (reach * reach + 14.0);
    float sent = h.lamp == source ? 1.0 : thrown(normalize(h.p - middle), l, flat);
    // Light that leaves the glass sideways still reaches the logo around the socket.
    strength *= h.kind == onLogo ? mix(0.45, 1.0, sent) : sent;
    if (h.kind == onRow) strength *= exp(-reach * reach / 700.0) * (s.onLight ? 0.55 : 1.0);
    if (h.kind == onLogo) strength *= 3.4;
    float3 shade = float3(1);
    for (int step = -2; step <= 2; ++step) {
        int other = (source + step + s.lamps) % s.lamps;
        if (other == source || other == h.lamp) continue;
        Lamp o = lampAt(lamps, other);
        shade *= lampShadow(h.p + h.n * 0.3, middle, o, 3.4);
    }
    if (h.kind == onLogo) {
        // The cord lies between the lamp and the logo's face, so its shadow
        // and the socket's stretch across it.
        float open = 1.0;
        for (int i = 1; i <= 14; ++i) {
            float t = (float(i) - 0.5) / 14.0;
            t *= t;
            float3 p = mix(h.p, middle, t);
            if (p.z > 4.2) break;
            CordPoint c = cordAt(p.xy, cordNear(p.xy, index, s), cord, s);
            float over = c.height + 1.3 - p.z;
            float beside = abs(c.across) - 1.5;
            open = min(open, max(smoothstep(-0.3 - 2.0 * t, 0.5 + 2.6 * t, beside), smoothstep(0.4, -0.9, over)));
        }
        shade *= mix(0.30, 1.0, open);
        float3 c = l.anchor - l.axis * 1.5 * l.scale, d = l.anchor + l.axis * 5.4 * l.scale;
        shade *= mix(0.35, 1.0, past(h.p + h.n * 0.2, middle, c, d, 4.4 * l.scale, 4.0));
    }
    float3 color = l.glass * l.power * strength * shade;

    float facing = saturate(dot(h.n, toward));
    float3 out = h.albedo * color * facing;
    if (h.rough < 1.0) {
        float3 mid = normalize(toward - view);
        float3 f = fresnel(h.f0, saturate(dot(mid, toward)));
        // The source is a glowing body, not a point: spread the highlight to match.
        float wide = saturate(h.rough + 0.22 * 5.6 / max(reach, 5.6));
        float shine = lobe(saturate(dot(h.n, mid)), wide) * 0.25 * saturate(facing * 3.0);
        out += f * color * shine * h.open * (h.kind == onLogo ? 1.0 : 1.8);
    }
    return out;
}

/// A lit lamp seen in a mirror: the ray leaves `p` along `r`.
static float3 lampSeen(float3 p, float3 r, thread const Lamp &l) {
    float3 a = l.anchor + l.axis * (glassBase + 4.5) * l.scale, b = l.anchor + l.axis * (glassBase + glassLength - 5.5) * l.scale;
    float3 m = approach(p, p + r * 90.0, a, b);
    if (m.x <= 0.004) return float3(0);
    float gap = m.z / l.scale;
    return l.glass * l.power * (3.2 * smoothstep(6.4, 4.6, gap) + 26.0 * smoothstep(2.6, 0.3, gap)) + l.power * 9.0 * smoothstep(1.4, 0.0, gap);
}

// MARK: Inside the glass

/// The coil, an arch strung over its support; `u` runs from -1 to 1 along it.
static float3 coilAt(float u) {
    return float3(2.25 * u, filamentHeight - 1.6 + 3.5 * (1.0 - u * u), 0.55 * sin(u * 3.0));
}

/// Closest approach of the line (o, d) to the coil.
static float coilGap(float3 o, float3 d) {
    float gap = 1e9;
    float3 a = coilAt(-1.0);
    float3 start = o + d * (dot(a - o, d) - 24.0), end = start + d * 48.0;
    for (int i = 1; i <= 9; ++i) {
        float3 b = coilAt(-1.0 + 2.0 * float(i) / 9.0);
        gap = min(gap, approach(start, end, a, b).z);
        a = b;
    }
    return gap;
}

static float wireGap(float3 o, float3 d, float3 a, float3 b) {
    float3 start = o + d * (dot(a - o, d) - 24.0);
    return approach(start, start + d * 48.0, a, b).z;
}

/// How much of what lies behind is hidden by the leads, the support and the stem.
static float mount(float3 o, float3 d) {
    float gap = min(wireGap(o, d, float3(-0.8, glassBase + 3.0, 0), coilAt(-1.0)),
                    wireGap(o, d, float3(0.8, glassBase + 3.0, 0), coilAt(1.0)));
    gap = min(gap, wireGap(o, d, float3(0, glassBase + 4.0, 0), coilAt(0.0)) + 0.05);
    float wires = smoothstep(0.24, 0.10, gap) * 0.85;
    float stem = wireGap(o, d, float3(0, glassBase - 1.0, 0), float3(0, glassBase + 3.6, 0));
    return max(wires, 0.45 * smoothstep(1.35, 1.0, stem));
}

struct Walls { float3 front, back; float facing0, facing1; };

static Walls wallsOf(thread const Glass &g, float3 tint) {
    Walls w;
    w.facing0 = saturate(dot(g.n0, -g.d));
    w.facing1 = saturate(dot(g.n1, g.d));
    w.front = pow(tint, 0.90 / max(w.facing0, 0.26));
    w.back = pow(tint, 0.90 / max(w.facing1, 0.30));
    return w;
}

/// The lamp's own glass alight.
static float3 alight(thread const Glass &g, thread const Lamp &l) {
    Walls w = wallsOf(g, l.glass);
    float3 heart = float3(0, filamentHeight + 0.6, 0);
    // The lacquer on the glass scatters some of what passes through it.
    float3 a = heart - g.p0, b = heart - g.p1;
    float glow0 = saturate(dot(normalize(a), -g.n0)) / (dot(a, a) + 6.0);
    float glow1 = saturate(dot(normalize(b), -g.n1)) / (dot(b, b) + 6.0);
    float3 color = l.glass * glow0 * 27.0 + w.front * l.glass * glow1 * 34.0;

    float gap = coilGap(g.o, g.d);
    float coil = 78.0 * smoothstep(0.42, 0.10, gap) + 5.0 / (1.0 + gap * gap * 2.2) + 1.0 / (1.0 + gap * gap * 0.14);
    // Its image in the far wall, a bright broken arc.
    float3 r = reflect(g.d, -g.n1);
    float image = coilGap(g.p1, r);
    float echo = 9.0 * smoothstep(0.9, 0.1, image) + 1.1 / (1.0 + image * image);
    float hidden = mount(g.o, g.d);
    color += w.front * (coil + echo * (1.0 - hidden));
    color *= 1.0 - 0.5 * hidden * smoothstep(0.3, 1.2, gap);
    return color * l.power;
}

/// Another lamp's light on this one: a sharp reflection, and a stain in the lacquer.
static float3 neighborly(thread const Glass &g, thread const Lamp &l, thread const Lamp &from) {
    Walls w = wallsOf(g, l.glass);
    float3 p = l.anchor + fromLamp(g.p0, l) * l.scale, n = fromLamp(g.n0, l), d = fromLamp(g.d, l);
    float3 color = fresnel(float3(0.05), w.facing0) * lampSeen(p, reflect(d, n), from);
    float3 q = l.anchor + fromLamp(g.p1, l) * l.scale, m = -fromLamp(g.n1, l);
    color += w.front * w.front * 0.05 * lampSeen(q, reflect(d, m), from);
    float3 middle = from.anchor + from.axis * filamentHeight * from.scale;
    float3 a = middle - p, b = middle - q;
    float3 stain = from.glass * from.power * l.glass;
    color += stain * 95.0 * (saturate(dot(normalize(a), n)) / (dot(a, a) + 20.0)
                             + w.front * 1.4 * saturate(dot(normalize(b), m)) / (dot(b, b) + 20.0));
    return color;
}

/// Glare in the eye: a tight halo and a wide veil, combed by fine streaks.
static float3 glare(float2 q, thread const Lamp &l, float eye) {
    float2 at = project(l.anchor + l.axis * (filamentHeight + 0.8) * l.scale, eye);
    float2 axis = normalize(l.axis.xy + 1e-4);
    float2 r = q - at;
    float2 along = float2(dot(r, axis), dot(r, float2(-axis.y, axis.x)));
    float d = length(along * float2(0.84, 1.0));
    float angle = atan2(r.y, r.x) / (2.0 * M_PI_F) + 0.5;
    float comb = ripple(angle * 64.0, l.seed + 7.0) * 0.6 + ripple(angle * 131.0, l.seed + 9.0) * 0.4;
    float streaks = 1.0 + 0.9 * (comb - 0.5) * smoothstep(4.0, 11.0, d);
    float veil = 0.34 * exp(-d / 4.6) + 0.058 * exp(-d / 11.5) * streaks;
    return mix(l.glass, float3(1.0, 0.72, 0.42), 0.04) * l.power * veil;
}

// MARK: Light from the room

static float roomShadow(float3 p, int skip, constant float4 *lamps, thread const Scene &s) {
    float open = 1.0;
    float3 to = p + window * 60.0;
    for (int i = 0; i < s.lamps; ++i) {
        if (i == skip) continue;
        Lamp l = lampAt(lamps, i);
        float2 middle = l.anchor.xy + l.axis.xy * 12.0;
        float away = distance(p.xy, middle);
        if (away > 50.0) continue;
        float3 light = lampShadow(p, to, l, 16.0);
        open *= mix(dot(light, float3(0.3, 0.5, 0.2)), 1.0, smoothstep(24.0, 50.0, away));
    }
    return open;
}

static float cordShadow(float3 p, texture2d<ushort> index, constant float4 *cord, thread const Scene &s, bool grounded) {
    float2 q = p.xy + window.xy / window.z * (2.6 - p.z);
    CordPoint c = cordAt(q, cordNear(q, index, s), cord, s);
    float cast = smoothstep(-0.6, 3.2, abs(c.across) - 0.7);
    if (!grounded) return cast;
    CordPoint under = cordAt(p.xy, cordNear(p.xy, index, s), cord, s);
    return cast * mix(0.35, 1.0, smoothstep(0.6, 3.4, abs(under.across)));
}

/// Premultiplied color and coverage.
static float4 roomOn(thread const Hit &h, float3 view, constant float4 *lamps, constant float4 *cord, texture2d<ushort> index,
                     thread const Scene &s) {
    float key = s.onLight ? 1.0 : 0.46, ambient = s.onLight ? 0.50 : 0.16;
    if (h.kind == onRow) {
        // The row is not ours to paint, so the room only shades it.
        float open = roomShadow(h.p, -1, lamps, s);
        float2 cast = h.p.xy + window.xy / window.z * 8.0;
        float slab = 1.0 - smoothstep(-9.0, 13.0, logoDistance(cast));
        float contact = 1.0 - smoothstep(-2.0, 5.0, logoDistance(h.p.xy));
        float dark = s.onLight ? 1.0 - (1.0 - 0.34 * slab) * (1.0 - 0.25 * contact) * mix(0.80, 1.0, open)
                               : 1.0 - (1.0 - 0.62 * slab) * (1.0 - 0.4 * contact) * mix(0.55, 1.0, open);
        return float4(0, 0, 0, dark);
    }
    if (h.kind == onLogo) {
        float open = roomShadow(h.p + float3(0, 0, 0.2), -1, lamps, s) * cordShadow(h.p, index, cord, s, true);
        return float4(h.albedo * mix(s.onLight ? 0.5 : 0.30, s.onLight ? 0.98 : 0.68, open), 1);
    }
    float open = h.open * (h.kind == onCord ? roomShadow(h.p + h.n * 0.2, -1, lamps, s) : 1.0);
    float3 color = h.albedo * (ambient * (0.6 - 0.4 * h.n.y) * h.open + key * 2.2 * saturate(dot(h.n, window)) * open);
    float3 r = reflect(view, h.n);
    float3 seen = roomLight(r, s.onLight);
    // Rougher surfaces see the window as a wide soft lobe.
    float soft = pow(saturate(dot(r, window)), 2.0 / (h.rough * h.rough)) * 2.4;
    seen = mix(seen, float3(soft + 0.12), smoothstep(0.1, 0.4, h.rough));
    color += fresnel(h.f0, saturate(dot(h.n, -view))) * seen * open * (s.onLight ? 1.0 : 0.8);
    return float4(color, 1);
}

static float3 roomInGlass(thread const Glass &g, thread const Lamp &l, float4 behind, thread const Scene &s) {
    Walls w = wallsOf(g, l.glass);
    float3 d = fromLamp(g.d, l), n = fromLamp(g.n0, l), m = -fromLamp(g.n1, l);
    float3 back = behind.rgb + s.row * (1.0 - behind.a);
    float hidden = mount(g.o, g.d);
    float3 color = w.front * w.back * back * (1.0 - hidden);
    color += w.front * hidden * 0.05;
    float light = s.onLight ? 1.0 : 0.5;
    color += l.glass * light * (0.035 + 0.10 * saturate(dot(n, window)) + 0.12 * w.front * saturate(dot(m, window)));
    color += fresnel(float3(0.045), w.facing0) * roomLight(reflect(d, n), s.onLight) * (s.onLight ? 1.0 : 0.85);
    color += w.front * w.front * 0.045 * roomLight(reflect(d, m), s.onLight);
    return color;
}

static float2 jitter(int i) { return fract(float2(0.5) + float(i) * float2(0.7548776662, 0.5698402910)) - 0.5; }

struct Uniforms {
    float4 stage;   // pixels, pixels per point, eye, row depth
    float4 cord;    // points, length, turns, on a light sheet
    float4 row;     // linear color, lamp count
};

static Scene sceneOf(constant Uniforms &u) {
    Scene s;
    s.pixels = u.stage.x; s.unit = u.stage.y; s.eye = u.stage.z; s.wall = u.stage.w;
    s.cordCount = int(u.cord.x); s.cordLength = u.cord.y; s.cordTurns = u.cord.z; s.onLight = u.cord.w > 0.5;
    s.row = u.row.xyz; s.lamps = int(u.row.w);
    return s;
}

/// Far from anything solid the picture is smooth, so one sample will do.
static bool isPlain(float2 q, constant float4 *lamps, constant float4 *cord, texture2d<ushort> index, thread const Scene &s) {
    if (abs(logoDistance(q)) < 2.0) return false;
    CordPoint c = cordAt(q, cordNear(q, index, s), cord, s);
    if (abs(c.across) < 5.0) return false;
    for (int i = 0; i < s.lamps; ++i) {
        Lamp l = lampAt(lamps, i);
        float2 a = project(l.anchor, s.eye), b = project(l.anchor + l.axis * (glassBase + glassLength) * l.scale, s.eye);
        float2 ab = b - a;
        if (length(q - a - ab * saturate(dot(q - a, ab) / dot(ab, ab))) < 9.0) return false;
    }
    return true;
}

constant int samples = 16;

} // namespace holiday

// MARK: - Baking

/// The nearest stretch of cord to every pixel.
kernel void holidayCordKernel(texture2d<ushort, access::write> index [[texture(0)]],
                              constant holiday::Uniforms &u [[buffer(0)]],
                              constant float4 *cord [[buffer(2)]],
                              uint2 at [[thread_position_in_grid]]) {
    float width = float(index.get_width());
    float2 q = (float2(at) + 0.5 - 0.5 * width) * (u.stage.x / u.stage.y / width);
    int count = int(u.cord.x), best = 0;
    float closest = 1e9;
    for (int i = 0; i < count; ++i) {
        float2 a = cord[i].xy, ab = cord[(i + 1) % count].xy - a;
        float2 r = q - a - ab * saturate(dot(q - a, ab) / dot(ab, ab));
        float d = dot(r, r);
        if (d < closest) { closest = d; best = i; }
    }
    index.write(ushort4(best), at);
}

/// Everything as the room lights it, with the lamps off.
kernel void holidayRoomKernel(texture2d<float, access::write> room [[texture(0)]],
                              texture2d<float, access::write> solid [[texture(3)]],
                              texture2d<ushort> index [[texture(1)]],
                              texture2d<float> logo [[texture(2)]],
                              constant holiday::Uniforms &u [[buffer(0)]],
                              constant float4 *lamps [[buffer(1)]],
                              constant float4 *cord [[buffer(2)]],
                              uint2 at [[thread_position_in_grid]]) {
    using namespace holiday;
    Scene s = sceneOf(u);
    float2 center = (float2(at) + 0.5 - 0.5 * s.pixels) / s.unit;
    int count = isPlain(center, lamps, cord, index, s) ? 1 : samples;
    float4 sum = 0;
    float covered = 0;
    for (int i = 0; i < count; ++i) {
        float2 q = center + (count == 1 ? float2(0) : jitter(i)) / s.unit;
        float3 view = normalize(float3(q, -s.eye));
        Glass g;
        Hit h = trace(q, center, logo, index, lamps, cord, s, g);
        float4 color = roomOn(h, view, lamps, cord, index, s);
        if (g.lamp >= 0) color = float4(roomInGlass(g, lampAt(lamps, g.lamp), color, s), 1);
        covered += g.lamp >= 0 || h.kind != onRow ? 1.0 : 0.0;
        sum += min(color, 24.0);
    }
    room.write(sum / float(count), at);
    solid.write(float4(covered / float(count)), at);
}

/// Everything one lamp at full power adds, in a tile around it.
kernel void holidayLampKernel(texture2d_array<float, access::write> light [[texture(0)]],
                              texture2d<ushort> index [[texture(1)]],
                              texture2d<float> logo [[texture(2)]],
                              constant holiday::Uniforms &u [[buffer(0)]],
                              constant float4 *lamps [[buffer(1)]],
                              constant float4 *cord [[buffer(2)]],
                              constant int4 &tile [[buffer(3)]],   // origin, lamp
                              uint2 at [[thread_position_in_grid]]) {
    using namespace holiday;
    Scene s = sceneOf(u);
    Lamp source = lampAt(lamps, tile.z);
    float side = float(light.get_width());
    float2 center = (float2(tile.xy) + float2(at) + 0.5 - 0.5 * s.pixels) / s.unit;
    float edge = 1.0 - smoothstep(0.55, 1.0, length((float2(at) + 0.5) / side * 2.0 - 1.0));
    if (edge <= 0.0) { light.write(float4(0), at, tile.z); return; }
    int count = isPlain(center, lamps, cord, index, s) ? 1 : samples;
    float3 sum = 0;
    for (int i = 0; i < count; ++i) {
        float2 q = center + (count == 1 ? float2(0) : jitter(i)) / s.unit;
        float3 view = normalize(float3(q, -s.eye));
        Glass g;
        Hit h = trace(q, center, logo, index, lamps, cord, s, g);
        float3 color = lampOn(h, view, tile.z, lamps, cord, index, s);
        if (g.lamp >= 0) {
            Lamp l = lampAt(lamps, g.lamp);
            Walls w = wallsOf(g, l.glass);
            color *= w.front * w.back;
            color += g.lamp == tile.z ? alight(g, l) : neighborly(g, l, source);
        }
        sum += min(color, 90.0);
    }
    float3 color = sum / float(count) + glare(center, source, s.eye);
    light.write(float4(color * edge, 0), at, tile.z);
}

// MARK: - Each frame

struct HolidayTile {
    float4 position [[position]];
    float2 texel;
    uint lamp [[flat]];
    float3 level [[flat]];
};

struct HolidayPlacement { float2 origin; float2 side; float4 level; };

/// One quad per lamp, added together.
vertex HolidayTile holidayTileVertex(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                                     constant HolidayPlacement *tiles [[buffer(0)]], constant float &stage [[buffer(1)]]) {
    float2 corner = float2(vertexID & 1, vertexID >> 1);
    HolidayPlacement tile = tiles[instance];
    float2 at = (tile.origin + corner * tile.side) / stage * 2.0 - 1.0;
    HolidayTile out;
    out.position = float4(at.x, -at.y, 0, 1);
    out.texel = corner * tile.side;
    out.lamp = instance;
    out.level = tile.level.rgb;
    return out;
}

fragment half4 holidayTileFragment(HolidayTile in [[stage_in]], texture2d_array<half> light [[texture(0)]]) {
    return half4(light.read(uint2(in.texel), in.lamp).rgb * half3(in.level), 0);
}

struct HolidayScreen { float4 position [[position]]; };

vertex HolidayScreen holidayScreenVertex(uint vertexID [[vertex_id]]) {
    float2 at = float2((vertexID << 1) & 2, vertexID & 2) * 2.0 - 1.0;
    return { float4(at, 0, 1) };
}

namespace holiday {

/// Toned to the display's headroom and encoded as the compositor blends.
static float3 toned(float3 color, float peak, float knee) {
    // Very bright light bleaches, as film and eyes do.
    color = mix(color, float3(dot(color, float3(0.23, 0.69, 0.08))), 0.04);
    color = max(color, 0.0);
    float3 over = max(color - knee, 0.0);
    float span = peak - knee;
    color = min(color, knee) + span * over / (over + span);
    return select(1.055 * pow(max(color, 1e-6), 1.0 / 2.4) - 0.055, 12.92 * color, color < 0.0031308);
}

/// Coverage where encoded lamplight falls on a shadow of the room's, filling it.
static float filled(float shadow, float3 glow) {
    float bright = saturate(max3(glow.r, glow.g, glow.b));
    return max(shadow * saturate(1.0 - 2.4 * bright), bright);
}

} // namespace holiday

/// Lays the light over the row, premultiplied.
fragment float4 holidayToneFragment(HolidayScreen in [[stage_in]], texture2d<float> room [[texture(0)]], texture2d<float> light [[texture(1)]],
                                    texture2d<float> solid [[texture(2)]], constant float4 &tone [[buffer(0)]]) {   // headroom, presence, where the shoulder starts
    uint2 at = uint2(in.position.xy);
    float4 base = room.read(at);
    float cover = solid.read(at).r;
    float3 color = base.rgb + light.read(at).rgb;
    float peak = max(tone.x, 1.0);
    float3 encoded = holiday::toned(color, peak, tone.z);
    float shade = cover > 0.0 ? base.a : holiday::filled(base.a, encoded);
    if (cover > 0.0 && cover < 1.0) {
        // Along an edge, tone the solid part and the glow beside it apart.
        // Toning their average would let a bright lamp swallow the pixel.
        float4 beside = 0;
        float shadow = 0;
        int2 limit = int2(room.get_width()) - 1;
        for (int y = -2; y <= 2; ++y) {
            for (int x = -2; x <= 2; ++x) {
                uint2 next = uint2(clamp(int2(at) + int2(x, y), int2(0), limit));
                if (solid.read(next).r > 0.0) continue;
                float weight = 1.0 / float(x * x + y * y);
                beside += float4(light.read(next).rgb, 1) * weight;
                shadow += room.read(next).a * weight;
            }
        }
        if (beside.a > 0.0) {
            float open = 1.0 - cover;
            float3 glow = beside.rgb / beside.a;
            shadow /= beside.a;
            encoded = holiday::toned(max(color - glow * open, 0.0) / cover, peak, tone.z) * cover;
            glow = holiday::toned(glow, peak, tone.z);
            encoded += glow * open;
            shade = cover + open * holiday::filled(shadow, glow);
        }
    }
    float2 grain = fract(float2(at) * float2(0.75487766, 0.56984029));
    encoded = max(encoded + (fract(grain.x + grain.y) - 0.5) / 255.0 * step(0.004, max3(encoded.r, encoded.g, encoded.b)), 0.0);
    return float4(encoded, max(shade, saturate(max3(encoded.r, encoded.g, encoded.b)))) * tone.y;
}
