#include <metal_stdlib>
using namespace metal;

// The blue app icon as a real object: a metal frame around a deep box of sky,
// with the hash rooted in earth at the bottom. Measured from AppIcon.icon, in
// units of half an icon. Colors are Display P3, as in the icon.
namespace session_restore {

// Uniforms in SessionRestoreRenderer.swift.
struct Uniforms {
    float4 center;    // 1 on a light theme
    float4 rotation;  // local to world
    float4 scale;     // w: presence
    float4 bend;      // hash lean sideways and forward, root light
    float4 camera;    // distance, tangent of half the field, world units per pixel at distance 1
    float4 size;      // pixels
};

constant float halfDepth = .25, boxFloor = -.17, groundTop = -.348, groundFront = .15, lean = .181;
constant float3 lightDirection = float3(-.267, .717, .644);

static float3 turn(float4 q, float3 v) { return v + 2*cross(q.xyz, cross(q.xyz, v) + q.w*v); }
static float3 unturn(float4 q, float3 v) { return turn(float4(-q.xyz, q.w), v); }
static float3 encoded(float3 c) { return select(1.055*pow(max(c, 0.0), 1/2.4) - .055, c*12.92, c < .0031308); }
static float3 linearized(float3 c) { return select(pow((c + .055)/1.055, 2.4), c/12.92, c <= .04045); }
static float fresnel(float c) { float x = 1 - saturate(c), x2 = x*x; return .04 + .96*x2*x2*x; }

static float roundRect(float2 p, float2 h, float r) {
    float2 q = abs(p) - h + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}
/// The icon's continuous corner: between a circle and a squarer curve.
static float squircle(float2 p, float h, float r) {
    float2 q = abs(p) - h + r, m = max(q, 0.0), m2 = m*m;
    return mix(length(m), sqrt(length(m2)), .20) + min(max(q.x, q.y), 0.0) - r;
}
static float extrude(float d, float z, float bevel) {
    float2 w = float2(d, z) + bevel;
    return length(max(w, 0.0)) + min(max(w.x, w.y), 0.0) - bevel;
}
static float smoothMax(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0)/k;
    return max(a, b) + h*h*k*.25;
}

// MARK: The hash

/// Undoes the hash's bend, which grows from the ground up, then its slant.
static float3 straightened(float3 p, constant Uniforms &u) {
    float up = max(p.y - groundTop, 0.0);
    p.xz -= u.bend.xy*up*up;
    p.x += .0115 - p.y*lean;
    return p;
}
static float uprights(float2 q) { return roundRect(float2(abs(q.x) - .177, q.y + .17), float2(.079, .826), .038); }
static float rungs(float2 q) { return roundRect(float2(q.x, abs(q.y - .1015) - .1955), float2(.425, .082), .036); }

// MARK: Roots

static float stroke(float2 p, float2 a, float2 b, float ra, float rb) {
    float2 pa = p - a, ba = b - a;
    float h = saturate(dot(pa, ba)/dot(ba, ba));
    return length(pa - ba*h) - mix(ra, rb, h);
}
static float smoothMin(float a, float b, float k) { return -smoothMax(-a, -b, k); }
/// Two roots from each upright, each with a knee.
static float roots(float2 p) {
    float l = stroke(p, float2(-.245, -.34), float2(-.262, -.44), .072, .060);
    l = smoothMin(l, stroke(p, float2(-.275, -.45), float2(-.40, -.545), .046, .034), .05);
    l = smoothMin(l, stroke(p, float2(-.40, -.545), float2(-.475, -.645), .034, .022), .03);
    l = smoothMin(l, stroke(p, float2(-.245, -.45), float2(-.178, -.545), .040, .030), .05);
    l = smoothMin(l, stroke(p, float2(-.178, -.545), float2(-.155, -.645), .030, .022), .03);
    float r = stroke(p, float2(.108, -.34), float2(.096, -.44), .072, .060);
    r = smoothMin(r, stroke(p, float2(.110, -.45), float2(.235, -.545), .046, .034), .05);
    r = smoothMin(r, stroke(p, float2(.235, -.545), float2(.315, -.645), .034, .022), .03);
    r = smoothMin(r, stroke(p, float2(.078, -.45), float2(.000, -.545), .040, .030), .05);
    r = smoothMin(r, stroke(p, float2(.000, -.545), float2(-.030, -.645), .030, .022), .03);
    return min(l, r);
}

// MARK: The object

struct Parts { float frame, upright, rung, ground; };
static Parts parts(float3 p, constant Uniforms &u) {
    Parts d;
    float inner = squircle(p.xy, .846, .50);
    float body = extrude(squircle(p.xy, 1, .58), abs(p.z) - halfDepth, p.z > 0 ? .065 : .14);
    // The black gasket slopes from the frame into the box.
    float box = max(inner - .062*saturate((p.z - .15)/.07), boxFloor - p.z);
    d.frame = smoothMax(body, -box, .014);
    d.ground = max(extrude(max(inner - .03, p.y - groundTop), p.z - groundFront, .014), boxFloor - .03 - p.z);
    float3 q = straightened(p, u);
    d.upright = extrude(uprights(q.xy), abs(q.z + .005) - .052, .022);
    d.rung = extrude(rungs(q.xy), abs(q.z - .080) - .040, .022);
    return d;
}
static float nearest(Parts d) { return min(min(d.frame, d.ground), min(d.upright, d.rung)); }
static float map(float3 p, constant Uniforms &u) { return nearest(parts(p, u)); }
static float3 normalAt(float3 p, constant Uniforms &u) {
    const float2 e = float2(1, -1)*.0016;
    return normalize(e.xyy*map(p + e.xyy, u) + e.yyx*map(p + e.yyx, u)
                     + e.yxy*map(p + e.yxy, u) + e.xxx*map(p + e.xxx, u));
}

// MARK: Light

/// A studio: a broad box overhead, a strip to the left and a cool one right.
static float3 studio(float3 d, float rough) {
    float s = .10 + rough*.5;
    float top = smoothstep(s, -s, abs(d.x + .10) - .60)*smoothstep(s, -s, abs(d.z - .50) - .22)*smoothstep(-.1, .3, d.y);
    float left = smoothstep(s, -s, abs(d.x + .72) - .11)*smoothstep(s*1.6, -s*1.6, abs(d.y - .15) - .5);
    float right = smoothstep(s, -s, abs(d.x - .80) - .07)*smoothstep(s*1.6, -s*1.6, abs(d.y - .05) - .5);
    float3 room = mix(float3(.035, .037, .045), float3(.42, .44, .49), smoothstep(-.7, .9, d.y));
    return room + top*float3(2.1, 2.05, 2.0) + left*float3(1.3, 1.35, 1.45) + right*float3(.55, .85, 1.3);
}
static float3 sky(float y) {
    return 1.32*linearized(mix(float3(.298, .643, .906), float3(.102, .145, .251), saturate((1 - y)/1.4)));
}
/// What of the box's light the hash and the frame's lip keep from a point.
static float shade(float3 p, constant Uniforms &u, float3 light) {
    float3 q = straightened(p + light/max(light.z, .3)*max(.03 - p.z, 0.0), u);
    float gap = max(.02 - p.z, 0.0), blur = .018 + gap*.28;
    float d = min(uprights(q.xy), rungs(q.xy));
    float cast = smoothstep(blur, -blur, d)*.34 + .20*exp(-max(d, 0.0)*16);
    float2 lip = p.xy + light.xy*(groundFront - p.z)*.9;
    return (1 - cast)*mix(.74, 1.06, smoothstep(.02, -.15, squircle(lip, .846, .50)));
}

static float stamp(float2 q) { return min(roundRect(float2(abs(q.x) - .177, q.y - .1), float2(.079, .5), .038), rungs(q)); }
static float3 metal(float3 p, float3 n, float3 d, constant Uniforms &u) {
    // The hash is stamped into the back.
    if (p.z < -halfDepth + .004) {
        float2 q = float2(-p.x + .0115 - p.y*lean, p.y)*1.15;
        float2 e = float2(.004, 0);
        float m = stamp(q), wall = smoothstep(.0, -.008, m)*smoothstep(-.045, -.02, m);
        float2 g = float2(stamp(q + e) - stamp(q - e), stamp(q + e.yx) - stamp(q - e.yx))/.008;
        n = normalize(n + float3(-g.x, g.y, 0)*wall*.8);
    }
    float3 wn = turn(u.rotation, n), wd = turn(u.rotation, d), r = reflect(wd, wn);
    float3 base = linearized(mix(float3(.40, .40, .42), float3(.66, .66, .69), saturate(p.y*.5 + .5)));
    float diffuse = saturate(dot(wn, lightDirection));
    float3 c = base*(.16 + .62*diffuse) + base*studio(r, .42)*.85 + studio(r, .05)*.05;
    return c + studio(r, .1)*fresnel(-dot(d, n))*.35;
}

static float3 earth(float3 p, float3 n, float3 d, constant Uniforms &u) {
    float3 wn = turn(u.rotation, n), r = reflect(turn(u.rotation, d), wn);
    float3 front = linearized(mix(float3(.262, .240, .222), float3(.345, .322, .262), smoothstep(-.85, groundTop, p.y)));
    if (n.y > .6) {
        // The surface, seen when the icon tips toward you.
        float3 q = straightened(p, u);
        float trunk = uprights(float2(q.x, 0)), stem = length(max(float2(trunk, abs(q.z + .005) - .052), 0.0));
        float3 top = linearized(float3(.60, .52, .40))*mix(.45, 1.0, smoothstep(.0, .10, stem));
        return top*mix(.35, 1.0, smoothstep(boxFloor, groundFront, p.z)) + sky(.2)*.06;
    }
    // Frosted: the roots lie inside it, out of focus.
    float3 in = refract(d, n, 1/1.35);
    float2 q = p.xy + in.xy/max(-in.z, .3)*.09;
    float m = roots(q), blurred = smoothstep(.050, -.046, m + .012*smoothstep(-.45, -.65, q.y));
    float fade = smoothstep(-.70, -.50, q.y);
    float3 c = mix(front, linearized(float3(.480, .435, .350)), blurred*mix(.45, .92, fade));
    // After a landing, light climbs the roots into the hash.
    float climb = exp(-pow((q.y + .70 - (1 - u.bend.z)*.42)*6, 2.0));
    c += linearized(float3(.45, .74, .95))*u.bend.z*blurred*(.10 + .55*climb);
    c += linearized(float3(.78, .66, .50))*smoothstep(.016, .0, abs(p.y - groundTop + .005))*.55;
    c *= mix(.55, 1.0, smoothstep(.0, -.10, squircle(p.xy, .846, .50)));
    return c + studio(r, .5)*(.012 + .10*(fresnel(-dot(d, n)) - .04));
}

static float3 pale(float3 p, float3 n, float3 d, bool rung, constant Uniforms &u) {
    float3 wn = turn(u.rotation, n), r = reflect(turn(u.rotation, d), wn);
    float high = saturate((p.y - groundTop)/1.0);
    float3 base = mix(float3(.600, .665, .735), float3(.850, .905, .930), high);
    if (rung) {
        // Frosted glass: an upright behind it shows through, blurred.
        float3 q = straightened(p + d/max(-d.z, .3)*.07, u);
        float behind = smoothstep(.045, -.045, abs(abs(q.x) - .177) - .079);
        base = mix(mix(float3(.60, .69, .76), float3(.68, .80, .86), high), float3(.885, .885, .905), behind*.9);
    } else {
        // Shaded where a rung passes in front.
        float3 q = straightened(p, u);
        base *= 1 - .20*exp(-max(rungs(q.xy + float2(0, .025)), 0.0)*28);
        base *= mix(.72, 1.0, smoothstep(.0, .14, p.y - groundTop));
    }
    float3 c = linearized(base);
    float diffuse = dot(wn, lightDirection);
    c *= .50 + .76*saturate(diffuse*.62 + .38)/.84*.62;
    // Edges: light from above on the upper ones, the sky in the lower ones.
    c += float3(.9, .96, 1)*pow(saturate(n.y), 2.0)*.34*saturate(diffuse + .3);
    c = mix(c, c*.45 + sky(p.y)*.35, pow(saturate(-n.y), 1.5)*.75);
    c = mix(c, c*.62 + sky(p.y)*.12, pow(saturate(n.x), 2.0)*.55);
    c += linearized(float3(.55, .82, 1.0))*u.bend.z*.16*exp(-high*2.2);
    return c + studio(r, .12)*fresnel(-dot(d, n))*.55;
}

/// Color where a ray in the icon's own space meets it; a is 0 for a miss.
/// `edge` is set where one sample would show steps.
static float4 look(float3 ro, float3 rd, float pixel, constant Uniforms &u, thread bool &edge) {
    // The hash can lean out of the box, no farther than this.
    const float3 low = float3(-1.01, -1.01, -halfDepth - .01), high = float3(1.01, 1.01, halfDepth + .36);
    float3 inverse = 1/select(rd, float3(1e-6), abs(rd) < 1e-6), a = (low - ro)*inverse, b = (high - ro)*inverse;
    float3 lo = min(a, b), hi = max(a, b);
    float t = max(max(lo.x, lo.y), max(lo.z, 0.0)), end = min(hi.x, min(hi.y, hi.z));
    if (t > end) return 0;
    float last = 1e9;
    bool closing = false, hit = false;
    for (int i = 0; i < 72 && t < end; i++) {
        float d = map(ro + rd*t, u);
        if (d < .0007) { hit = true; break; }
        // Passed close by something and is leaving it again.
        if (d > last && closing && last < pixel*t*1.3) edge = true;
        closing = d < last;
        last = d;
        t += d*.86;
    }
    if (!hit) { edge = edge || last < pixel*t*3; return 0; }
    float3 p = ro + rd*t, n = normalAt(p, u);
    Parts d = parts(p, u);
    float first = nearest(d), width = pixel*t*1.4;
    int near = int(d.frame < first + width) + int(d.ground < first + width) + int(d.upright < first + width) + int(d.rung < first + width);
    edge = edge || near > 1 || dot(n, rd) > -.35;

    if (first == d.upright) return float4(pale(p, n, rd, false, u), 1);
    if (first == d.rung) return float4(pale(p, n, rd, true, u), 1);
    if (first == d.ground) return float4(earth(p, n, rd, u), 1);

    float inner = squircle(p.xy, .846, .50);
    // The gasket's two seams and the corner at the back of the box.
    edge = edge || abs(inner - .0635) < width || (p.z > .14 && inner < width*3) || (p.z < boxFloor + width*2 && inner > -width*2);
    if (inner > .0635 || p.z < boxFloor - .02) return float4(metal(p, n, rd, u), 1);
    float3 light = unturn(u.rotation, lightDirection);
    if (p.z > .146 && inner > .003) {
        float3 r = reflect(turn(u.rotation, rd), turn(u.rotation, n));
        return float4(float3(.0085) + studio(r, .30)*.018, 1);
    }
    // Sky, lit from within so its blue is the icon's blue.
    float3 c = sky(p.y)*shade(p, u, light);
    if (n.z < .6) c *= mix(.42, .74, smoothstep(boxFloor, .14, p.z));
    return float4(c, 1);
}

/// The screen behind: the icon's shadow, and on a dark theme its blue light.
static float4 screen(float3 ro, float3 rd, constant Uniforms &u) {
    float3 p = ro - rd*(ro.z/rd.z);
    float fade = smoothstep(2.45, 1.5, length(p.xy)), rise = max(u.center.z - halfDepth, 0.0), light = u.center.w;
    if (fade <= 0) return 0;
    // The outline seen from the light, near enough for something this soft.
    float3 x = turn(u.rotation, float3(1, 0, 0)), y = turn(u.rotation, float3(0, 1, 0)), z = turn(u.rotation, float3(0, 0, 1))*halfDepth;
    float2 up = normalize(y.xy), side = float2(up.y, -up.x), q = p.xy + lightDirection.xy*float2(1.24, .65)*u.center.z;
    float2 reach = float2(abs(dot(x.xy, side)) + abs(dot(z.xy, side)), abs(dot(y.xy, up)) + abs(dot(z.xy, up)))*u.scale.xy;
    float soft = (.09 + rise*.36)*u.scale.w;
    float cast = smoothstep(soft, -soft, roundRect(float2(dot(q, side), dot(q, up)), reach, .45*min(reach.x, reach.y)));
    float a = cast*cast*mix(.62, .34, light)*u.scale.w/(1 + rise*.55);
    float3 to = p - float3(0, .1, 0);
    // A blend, not extra light: a wide color layer clips color brighter than its alpha.
    float glow = .20*(1 - light)*u.scale.w*exp(-dot(to, to)*.62)/(1 + rise*.25)*(1 - a);
    return float4(float3(.16, .44, .80)*glow, a + glow)*fade*fade;
}
} // namespace session_restore

using namespace session_restore;

struct SessionRestoreVertex { float4 position [[position]]; };
vertex SessionRestoreVertex sessionRestoreVertex(uint id [[vertex_id]]) {
    return { float4(float2((id << 1) & 2, id & 2)*2 - 1, 0, 1) };
}

fragment float4 sessionRestoreFragment(float4 position [[position]], constant Uniforms &u [[buffer(0)]]) {
    const float2 jitter[4] = { float2(-.125, -.375), float2(.375, -.125), float2(.125, .375), float2(-.375, .125) };
    float3 ro = float3(0, 0, u.camera.x);
    float3 o = unturn(u.rotation, ro - u.center.xyz)/u.scale.xyz;
    float3 sum = 0;
    float covered = 0;
    int samples = 1;
    float3 middle = 0;
    for (int i = 0; i < samples; i++) {
        float2 at = (position.xy + (i == 0 && samples == 1 ? float2(0) : jitter[i]))/u.size.xy*float2(2, -2) + float2(-1, 1);
        float3 rd = normalize(float3(at*u.camera.y*float2(u.size.x/u.size.y, 1), -1));
        if (i == 0) middle = rd;
        float3 d = unturn(u.rotation, rd)/u.scale.xyz;
        float stretch = length(d);
        bool edge = false;
        float4 c = look(o, d/stretch, u.camera.z/min(u.scale.x, 1.0), u, edge);
        sum += min(c.rgb, 3.0)*c.a;
        covered += c.a;
        if (i == 0 && edge) samples = 4;
    }
    covered /= samples;
    float4 result = 0;
    if (covered > 0) {
        float3 c = sum/(covered*samples), over = max(c - .72, 0.0);
        result = float4(encoded(min(c, .72) + .28*(1 - exp(-over/.28))), 1)*covered;
    }
    if (covered < 1) result += screen(ro, middle, u)*(1 - covered);
    float noise = fract(52.9829189*fract(dot(position.xy, float2(.06711056, .00583715)))) - .5;
    result.rgb = max(result.rgb + noise/255*step(.002, result.a + result.b), 0.0);
    return result;
}
