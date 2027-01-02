#include <metal_stdlib>
using namespace metal;

// Panes as slabs of thick glass, each with a terminal screen cast inside and
// its cursor for an eye. Traced per pixel; only edges take extra samples.
namespace session_restore {

// SessionRestoreSlab and SessionRestoreUniforms in SessionRestoreRenderer.swift.
struct Slab {
    float4 centerLive;   // world center, live picture amount
    float4 rotation;     // local to world
    float4 halfRadius;   // half extents, corner radius
    float4 color;        // linear, lamp
    float4 eye;          // center and half size on the screen
    float4 misc;         // margin, eye glow, eye faded, picture: 0 none, 1 encoded, 2 linear
    float4 picture;      // the picture's origin and size in the pane
};
struct Uniforms {
    float4 camera;       // position, world units per pixel
    float4 right, up;    // w: tangent of the half field of view
    float4 forward;      // w: shadow on the page behind slabs in the air
    float4 page;         // linear theme background, 1 when light
    float4 screen;       // linear color of the glass's screen, floor strength
    float4 key;          // accent
    float4 size;         // pixels, slab count
};
constant int pictureCount = 8;
typedef array<texture2d<float>, pictureCount> Pictures;

static float3 turn(float4 q, float3 v) { return v + 2*cross(q.xyz, cross(q.xyz, v) + q.w*v); }
static float3 unturn(float4 q, float3 v) { return turn(float4(-q.xyz, q.w), v); }
static float fresnel(float c) { float x = 1 - saturate(c), x2 = x*x; return min(.042 + .958*x2*x2*x, .6); }
static float3 linearized(float3 c) { return select(pow((c + .055)/1.055, 2.4), c/12.92, c <= .04045); }
static float3 encoded(float3 c) { return select(1.055*pow(max(c, 0.0), 1/2.4) - .055, c*12.92, c < .0031308); }

static float roundRect(float2 p, float2 h, float r) {
    float2 q = abs(p) - h + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}
static float slabDistance(float3 p, float4 h) {
    float bevel = min(h.z*.55, .045);
    float2 w = float2(roundRect(p.xy, h.xy, h.w), abs(p.z) - h.z) + bevel;
    return length(max(w, 0.0)) + min(max(w.x, w.y), 0.0) - bevel;
}
static float3 slabNormal(float3 p, float4 h) {
    // The gradient of slabDistance, worked out.
    float bevel = min(h.z*.55, .045);
    float2 q = abs(p.xy) - h.xy + h.w;
    float2 out = q.x > 0 && q.y > 0 ? normalize(q) : (q.x > q.y ? float2(1, 0) : float2(0, 1));
    float2 w = float2(roundRect(p.xy, h.xy, h.w), abs(p.z) - h.z) + bevel;
    float2 g = w.x > 0 && w.y > 0 ? normalize(w) : (w.x > w.y ? float2(1, 0) : float2(0, 1));
    return normalize(float3(out*select(float2(-1), float2(1), p.xy >= 0)*g.x, g.y*(p.z >= 0 ? 1 : -1)));
}
// Distance to the slab, or -1. `near` becomes the closest the ray came.
static float enter(float3 ro, float3 rd, float4 h, thread float &near) {
    float3 m = 1/select(rd, float3(1e-6), abs(rd) < 1e-6), n = m*ro, k = abs(m)*(h.xyz + .012);
    float3 a = -n - k, b = -n + k;
    float t = max(max(a.x, a.y), a.z), end = min(min(b.x, b.y), b.z);
    if (t > end || end < 0) return -1;
    t = max(t, 0.0);
    for (int i = 0; i < 32; i++) {
        float d = slabDistance(ro + rd*t, h);
        near = min(near, d);
        if (d < .0008) return t;
        t += d;
        if (t > end) return -1;
    }
    // Still creeping along the outline: a miss, or it leaves bright specks there.
    return -1;
}
static float leave(float3 ro, float3 rd, float4 h) {
    float t = .004;
    for (int i = 0; i < 16; i++) {
        float d = -slabDistance(ro + rd*t, h);
        if (d < .001) break;
        t += d;
    }
    return t;
}

/// The hash from the app icon, as on HardwareKeyModel's key, sized to the slab.
/// SessionRestoreMotion.eye(in:) fits the cursor to the square in its middle.
static float hashSize(float4 h) { return 1.45*min(h.x, h.y); }
static float hashMark(float2 p, float size) {
    p /= size;
    float2 lean = float2(abs(p.x - p.y*.13) - .18, p.y), across = float2(p.x, abs(p.y) - .19);
    return min(roundRect(lean, float2(.072, .5), .05), roundRect(across, float2(.42, .072), .05))*size;
}

/// Distance to the eye, which leans with the hash until it flies off to be a cursor.
static float eyeEdge(float2 p, constant Slab &s) {
    float2 r = p - s.eye.xy;
    r.x -= r.y*.13*(1 - s.centerLive.w);
    return roundRect(r, s.eye.zw, min(s.eye.z, s.eye.w)*.28);
}

// A dark studio: one broad light overhead and a strip at each side.
static float3 studio(float3 d, constant Uniforms &u) {
    float light = u.page.w;
    float top = smoothstep(.25, .0, abs(d.x + .15) - .55)*smoothstep(.18, .0, abs(d.z - .25) - .28)*step(0.0, d.y);
    float strip = smoothstep(.10, .0, abs(d.x + .78) - .07)*smoothstep(.35, .0, abs(d.y - .25) - .42)*step(-.2, d.z);
    float rim = smoothstep(.08, .0, abs(d.x - .88) - .04)*smoothstep(.3, .0, abs(d.y - .2) - .3);
    float3 cool = mix(float3(.75, .86, 1), u.key.rgb/max(max3(u.key.r, u.key.g, u.key.b), .001), .45);
    float3 sky = mix(u.page.rgb*.8, u.page.rgb*1.5 + .012, smoothstep(-.3, .9, d.y));
    return sky + mix(3.4, 2.2, light)*(top*float3(1, .96, .9) + strip*cool*.9 + rim*cool*.55);
}

static __attribute__((noinline)) float3 floorLight(float3 p, constant Slab *slabs, int count, constant Uniforms &u) {
    float3 shade = 1, glow = 0;
    const float3 up = normalize(float3(-.22, 1, .28));
    for (int i = 0; i < count; i++) {
        constant Slab &s = slabs[i];
        float4 h = s.halfRadius;
        float3 away = p - s.centerLive.xyz;
        float reach = length(h.xyz);
        if (dot(away.xz, away.xz) < (reach + 1.3)*(reach + 1.3)) {
            float3 o = unturn(s.rotation, away), d = unturn(s.rotation, up);
            float covered = 0;
            for (int k = 0; k < 5; k++) {
                float t = .03 + .17*k*(1 + .42*k);
                covered = max(covered, saturate(.5 - slabDistance(o + d*t, h)/(.10 + t*.75)));
            }
            float3 through = mix(float3(.16), s.color.rgb, mix(.12, .30, u.page.w));
            shade *= 1 - (1 - through)*covered*mix(.80, .50, u.page.w);
            shade *= 1 - .45*saturate(1 - slabDistance(o + d*.03, h)/.10);
        }
        float3 to = s.centerLive.xyz + turn(s.rotation, float3(s.eye.xy, h.z + .02)) - p;
        float d2 = dot(to, to);
        float facing = saturate(dot(to/sqrt(d2), -turn(s.rotation, float3(0, 0, 1)))*.75 + .25);
        glow += s.color.rgb*s.color.w*s.misc.y*facing*saturate(to.y*3 + .15)*.050/(d2 + .07);
    }
    return u.page.rgb*shade + glow*mix(float3(.55), u.page.rgb*.16, u.page.w);
}

// A slab seen through another one, or in the floor.
static float3 glimpse(float3 ro, float3 rd, float t, constant Slab &s, constant Uniforms &u, float blur) {
    float3 p = ro + rd*t, n = slabNormal(p, s.halfRadius);
    float margin = s.misc.x, edge = .005 + blur;
    float onScreen = smoothstep(edge, -edge, roundRect(p.xy, s.halfRadius.xy - margin, max(s.halfRadius.w - margin, .01)));
    float eye = smoothstep(edge, -edge, roundRect(p.xy - s.eye.xy, s.eye.zw, min(s.eye.z, s.eye.w)*.3));
    float2 q = (p.xy - s.eye.xy)*3.2;
    float3 c = mix(u.page.rgb*.9 + s.color.rgb*.10*s.color.w, u.screen.rgb, onScreen);
    c += s.color.rgb*s.color.w*.10/(1 + dot(q, q))*onScreen;
    float etched = smoothstep(edge, -edge, hashMark(p.xy, hashSize(s.halfRadius)))*step(0.0, p.z)*(1 - s.centerLive.w);
    c = mix(c, u.page.w > .5 ? c*mix(float3(1), s.color.rgb, .45) : c + s.color.rgb*(.03 + .09*s.color.w), etched);
    c = mix(c, s.color.rgb*(1 + s.color.w*1.2), eye*step(0.0, p.z)*(1 - s.misc.z));
    return mix(c, studio(turn(s.rotation, reflect(rd, n)), u), fresnel(abs(dot(rd, n))));
}
static __attribute__((noinline)) float3 beyond(float3 ro, float3 rd, int skip, bool mirror,
                                               constant Slab *slabs, int count, constant Uniforms &u) {
    float best = 1e9, near = 1e9;
    int hit = -1;
    float3 o = 0, d = 0;
    for (int i = 0; i < count; i++) {
        if (i == skip) continue;
        float3 to = slabs[i].centerLive.xyz - ro;
        float b = dot(to, rd), r = length(slabs[i].halfRadius.xyz);
        if (dot(to, to) - b*b > r*r || b < -r) continue;
        float3 a = unturn(slabs[i].rotation, -to), e = unturn(slabs[i].rotation, rd);
        float t = enter(a, e, slabs[i].halfRadius, near);
        if (t >= 0 && t < best) { best = t; hit = i; o = a; d = e; }
    }
    if (hit < 0) return u.page.rgb;
    if (!mirror) return glimpse(o, d, best, slabs[hit], u, 0);
    float height = ro.y + rd.y*best;
    return mix(u.page.rgb, glimpse(o, d, best, slabs[hit], u, height*.10), exp(-height*2.1));
}

static __attribute__((noinline)) float3 glass(float3 ro, float3 rd, float t, int id, constant Slab *slabs, int count,
                                              constant Uniforms &u, thread const Pictures &pictures) {
    constexpr sampler smooth(filter::linear, address::clamp_to_zero);
    constant Slab &s = slabs[id];
    float4 h = s.halfRadius;
    float margin = s.misc.x, light = u.page.w, live = s.centerLive.w, aa = u.camera.w*.9;
    float3 p = ro + rd*t, n = slabNormal(p, h);
    // The broad faces catch less than the rims, or a slab falling over flashes grey.
    float mirrored = fresnel(abs(dot(rd, n)))*mix(1.0, .3, smoothstep(.9, 1.0, abs(n.z)));
    // The hash is cut into the front face: frosted inside, with sloped walls
    // that catch the studio. Light in the slab leaves through it.
    float etched = 0, frost = 0, wall = 0;
    float2 slope = 0;
    if (p.z > 0 && n.z > .9 && live < 1) {
        float size = hashSize(h), m = hashMark(p.xy, size), depth = .020;
        etched = smoothstep(aa, -aa, m)*(1 - live)*(1 - live);
        wall = etched*smoothstep(-depth, 0.0, m);
        if (wall > 0) {
            float2 e = float2(.002, 0);
            slope = float2(hashMark(p.xy + e, size) - hashMark(p.xy - e, size),
                                  hashMark(p.xy + e.yx, size) - hashMark(p.xy - e.yx, size))/.004;
            n = normalize(n - float3(slope*wall*.6, 0));
        }
        frost = .86 + .28*fract(sin(dot(floor(p.xy*260), float2(127.1, 311.7)))*43758.5453);
    }
    float3 reflection = studio(turn(s.rotation, reflect(rd, n)), u);
    float3 d = refract(rd, n, 1/1.5), pos = p, through = 1, sum = 0;
    float3 lamp = s.color.rgb*s.color.w;
    float3 body = light > .5 ? mix(float3(1), s.color.rgb, .30) : s.color.rgb;
    float3 absorbed = mix(mix(float3(1.5, 1.15, .95), float3(.55, .28, .24), light),
                          (1 - s.color.rgb)*mix(1.5, 2.1, light), .6 + .3*light)*(1 - live*.8);
    for (int bounce = 0; bounce < 3; bounce++) {
        float exit = leave(pos, d, h);
        // The screen hangs in the middle of the glass.
        float ts = -pos.z/(abs(d.z) < 1e-5 ? 1e-5 : d.z);
        if (ts > 0 && ts < exit) {
            float2 q = pos.xy + d.xy*ts, half2 = h.xy - margin;
            float edge = roundRect(q, half2, max(h.w - margin, .004));
            float a = smoothstep(aa, -aa, edge);
            if (a > 0) {
                bool front = d.z < 0;
                float2 r = q - s.eye.xy;
                float r2 = dot(r, r), pool = .016/(1 + r2*9) + .026/(1 + r2*2.5);
                float3 c = light > .5 ? mix(u.screen.rgb, u.screen.rgb*s.color.rgb, .07) : u.screen.rgb;
                c += (front ? 1.0 : .25)*lamp*s.misc.y*pool*mix(1.0, .25, light);
                if (light > .5) c *= mix(float3(1), mix(float3(1), s.color.rgb, .65), saturate(pool*4.5*s.color.w));
                if (front && bounce == 0) {
                    float cast = smoothstep(.022, -.022, hashMark(q + float2(-.014, .026), hashSize(h)));
                    c *= 1 - cast*(1 - live)*mix(.30, .10, light);
                }
                if (live > 0) {
                    float3 shown = u.page.rgb;
                    if (s.misc.w > .5) {
                        float2 uv = (q/(2*half2)*float2(1, -1) + .5 - s.picture.xy)/max(s.picture.zw, .001);
                        float4 tx = pictures[id].sample(smooth, uv);
                        shown = s.misc.w > 1.5 ? tx.rgb + u.page.rgb*(1 - tx.a)
                                               : linearized(tx.rgb + encoded(u.page.rgb)*(1 - tx.a));
                    }
                    c = mix(c, shown, live);
                }
                c += smoothstep(.012, 0.0, abs(edge + .005))*(lamp*.16 + .02)*(1 - live)*mix(1.0, .2, light);
                float solid = mix(mix(.86, .78, light), 1.0, live)*a;
                sum += through*c*solid;
                through *= 1 - solid;
                if (max3(through.r, through.g, through.b) < .01) break;
            }
        }
        pos += d*exit;
        sum += through*body*(1 - exp(-exit*mix(1.5, .9, light)))*(1 - live)*mix(.055 + .075*s.color.w, .0, light);
        through *= exp(-absorbed*exit);
        float3 ni = slabNormal(pos, h);
        // Light from the cursor is piped along the slab and leaves at its rim.
        float side = smoothstep(.25, .9, length(ni.xy));
        float2 r = pos.xy - s.eye.xy;
        sum += through*lamp*side/(1 + 2.4*dot(r, r))*mix(.62, .0, light)*(1 - live*.7);
        if (light > .5) through *= mix(float3(1), mix(float3(.86), s.color.rgb, .55), side*(1 - live*.6));
        float3 o = refract(d, -ni, 1.5);
        if (dot(o, o) < .1) { d = reflect(d, -ni); pos += d*.002; continue; }
        float back = fresnel(abs(dot(o, ni)));
        float3 wo = turn(s.rotation, o);
        sum += through*(1 - back)*beyond(s.centerLive.xyz + turn(s.rotation, pos + ni*.01), wo, id, false, slabs, count, u);
        sum += through*back*.6*studio(turn(s.rotation, reflect(o, ni)), u);
        through = 0;
        break;
    }
    sum += through*u.page.rgb*.6;
    if (p.z > 0 && n.z > 0) {
        float2 to = s.eye.xy - p.xy;
        float r2 = dot(to, to), reach = 1/(1 + 7*r2), size = hashSize(h);
        float edge = eyeEdge(p.xy, s), lit = (1 - s.misc.z)*(1 - live*.5);
        // Each wall is as bright as it faces the eye, so the square around it
        // is lit evenly on all four sides.
        float facing = saturate(dot(slope, to)/sqrt(r2 + 1e-5)*.85 + .15);
        float near = exp(-max(edge, 0.0)/(size*.075));
        if (light > .5) {
            sum = mix(sum, sum*mix(float3(1), s.color.rgb, .22 + .26*s.color.w*reach)*(1 - .16*wall), etched*frost*.9);
            sum *= mix(float3(1), s.color.rgb, near*lit*.16*s.color.w);
        } else {
            sum += etched*frost*s.color.rgb*(.022 + s.color.w*(.03 + .12*reach));
            sum += etched*wall*lamp*facing*(.10 + .85*near);
            // The room's light from above: the lower lip of each cut catches it.
            float lip = dot(slope, float2(.35, -.94));
            sum += etched*wall*mix(s.color.rgb, float3(1), .35)*max(lip, 0.0)*.13;
            sum *= 1 - etched*wall*max(-lip, 0.0)*.35;
            sum += lamp*near*lit*.17*(1 - etched*.35);
        }
        // Lit from within more than from the room.
        mirrored *= 1 - wall*.55;

        float eye = smoothstep(aa*.8, -aa*.8, edge)*(1 - s.misc.z);
        if (eye > 0) {
            // A lit block: its own color, a shade lighter in the middle, and a
            // fine bright line where the glass is cut for it.
            float depth = saturate(-edge/max(min(s.eye.z, s.eye.w), .001));
            float line = smoothstep(.006, .0, abs(edge + .005));
            float power = .62 + .62*s.color.w;
            float3 face = light > .5
                ? s.color.rgb*mix(.92, 1.10, depth)
                : mix(s.color.rgb, float3(1), .06 + .20*smoothstep(0.0, 1.0, depth) + .16*line)*power;
            sum = mix(sum, face, eye);
            mirrored *= 1 - eye*.8;
        }
    }
    return sum*(1 - mirrored*(1 - live)) + reflection*mirrored*(1 - live);
}

// The soft shadow a slab in the air throws on the page.
static float3 pageShade(float3 ro, float3 rd, constant Slab *slabs, int count, constant Uniforms &u) {
    float3 c = u.page.rgb;
    if (u.forward.w < .001) return c;
    for (int i = 0; i < count; i++) {
        constant Slab &s = slabs[i];
        float t = (dot(s.centerLive.xyz - ro, u.forward.xyz) + .28)/dot(rd, u.forward.xyz);
        float3 q = unturn(s.rotation, ro + rd*t + u.up.xyz*.10 - u.right.xyz*.03 - s.centerLive.xyz);
        float a = smoothstep(.20, -.16, roundRect(q.xy, s.halfRadius.xy, s.halfRadius.w));
        c *= 1 - (1 - mix(float3(.12), s.color.rgb, mix(.15, .45, u.page.w)))*a*a*u.forward.w;
    }
    return c;
}
static float3 page(float3 ro, float3 rd, constant Slab *slabs, int count, constant Uniforms &u) {
    float3 c = pageShade(ro, rd, slabs, count, u);
    if (rd.y > -.001 || u.screen.w < .01) return c;
    float3 p = ro + rd*(-ro.y/rd.y);
    float fade = smoothstep(4.6, 1.2, length(p.xz*float2(1, 1.1)))*u.screen.w;
    if (fade <= 0) return c;
    float3 ground = floorLight(p, slabs, count, u);
    float3 mirrored = beyond(p + float3(0, .002, 0), reflect(rd, float3(0, 1, 0)), -1, true, slabs, count, u);
    float x = 1 - saturate(-rd.y), x2 = x*x;
    return mix(c, mix(ground, mirrored, saturate(mix(.05, .55, x2*x2*x)*mix(1.5, .75, u.page.w))), fade);
}

// rgb of whatever the ray meets; a is 1 on a slab. `near` is the closest miss.
static float4 look(float3 ro, float3 rd, constant Slab *slabs, int count, constant Uniforms &u,
                   thread const Pictures &pictures, thread float &near, thread float &grazing) {
    float best = 1e9;
    int hit = -1;
    float3 o = 0, d = 0;
    for (int i = 0; i < count; i++) {
        float3 to = slabs[i].centerLive.xyz - ro;
        float b = dot(to, rd), r = length(slabs[i].halfRadius.xyz) + .02;
        if (dot(to, to) - b*b > r*r) continue;
        float3 a = unturn(slabs[i].rotation, -to), e = unturn(slabs[i].rotation, rd);
        float t = enter(a, e, slabs[i].halfRadius, near);
        if (t >= 0 && t < best) { best = t; hit = i; o = a; d = e; }
    }
    if (hit < 0) return float4(page(ro, rd, slabs, count, u), 0);
    float3 p = o + d*best;
    grazing = -dot(d, slabNormal(p, slabs[hit].halfRadius));
    // The cut edges of the hash are as sharp as the rims.
    float cut = hashMark(p.xy, hashSize(slabs[hit].halfRadius));
    if (p.z > 0 && ((slabs[hit].centerLive.w < 1 && cut < u.camera.w && cut > -.020)
                    || abs(eyeEdge(p.xy, slabs[hit])) < u.camera.w*1.5)) grazing = 0;
    return float4(glass(o, d, best, hit, slabs, count, u, pictures), 1);
}
static float3 halo(float3 rd, constant Slab *slabs, int count, constant Uniforms &u) {
    float3 c = 0;
    if (u.page.w > .5) return c;
    for (int i = 0; i < count; i++) {
        constant Slab &s = slabs[i];
        float3 v = s.centerLive.xyz + turn(s.rotation, float3(s.eye.xy, 0)) - u.camera.xyz;
        float along = dot(v, rd), d2 = dot(v, v) - along*along;
        c += s.color.rgb*s.color.w*s.misc.y*(1 - s.centerLive.w)*.0028*max(1/(d2 + .050) - .16, 0.0);
    }
    return c;
}
static float3 graded(float3 c, float light) {
    // Only what outshines the page rolls off, so the theme's colors stay exact.
    float knee = light > .5 ? 1.0 : .8;
    float3 over = max(c - knee, 0.0);
    return encoded(min(c, knee) + (1 - knee)*(1 - exp(-over/max(1 - knee, .001))));
}
} // namespace session_restore

using namespace session_restore;

struct SessionRestoreVertex { float4 position [[position]]; };
vertex SessionRestoreVertex sessionRestoreVertex(uint id [[vertex_id]]) {
    return { float4(float2((id << 1) & 2, id & 2)*2 - 1, 0, 1) };
}

fragment float4 sessionRestoreFragment(float4 position [[position]], constant Uniforms &u [[buffer(0)]],
                                       constant Slab *slabs [[buffer(1)]], Pictures pictures [[texture(0)]]) {
    int count = int(u.size.z);
    float3 pageSum = 0, slabSum = 0;
    float slabHits = 0;
    int samples = 1;
    for (int i = 0; i < samples; i++) {
        float2 jitter = i == 0 ? float2(0) : float2(i == 1 ? .30 : (i == 2 ? -.30 : .12), i == 1 ? .12 : (i == 2 ? -.18 : -.34));
        float2 q = (position.xy + jitter)/u.size.xy*float2(2, -2) + float2(-1, 1);
        float3 rd = normalize(u.forward.xyz + u.right.xyz*q.x*u.right.w + u.up.xyz*q.y*u.up.w);
        float near = 1e9, grazing = 1;
        float4 c = look(u.camera.xyz, rd, slabs, count, u, pictures, near, grazing);
        c.rgb = min(c.rgb + halo(rd, slabs, count, u), 4.0);
        if (c.a > .5) { slabSum += c.rgb; slabHits += 1; } else pageSum += c.rgb;
        // Rims bend light sharply and outlines step: those pixels look again.
        if (i == 0 && (c.a > .5 ? grazing < .96 : near < u.camera.w*1.5)) samples = 4;
    }
    float covered = slabHits/samples;
    float4 result = float4(0);
    if (slabHits > 0) result = float4(graded(slabSum/slabHits, u.page.w), 1)*covered;
    if (covered < 1) {
        // What the page gains is light and what it loses is shadow, so anything
        // behind this layer shows through both.
        float3 c = graded(pageSum/(samples - slabHits), u.page.w), base = encoded(u.page.rgb);
        float3 lost = 1 - c/max(base, 1/255.0);
        float a = saturate(max3(lost.r, lost.g, lost.b));
        result += float4(max(c - base*(1 - a), 0.0), a)*(1 - covered);
    }
    float noise = fract(52.9829189*fract(dot(position.xy, float2(.06711056, .00583715)))) - .5;
    result.rgb = max(result.rgb + noise/255*step(.0005, result.a + max3(result.r, result.g, result.b)), 0.0);
    return result;
}
