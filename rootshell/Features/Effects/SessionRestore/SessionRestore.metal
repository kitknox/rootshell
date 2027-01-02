#include <metal_stdlib>
using namespace metal;

// The app icon the user picked, as a real object. Measured from AppIcon.icon
// and AltIcons, in units of half an icon. Colors are Display P3, as they are
// there. `design` picks the shape and each is compiled on its own.
namespace session_restore {

// SessionRestoreIcon.Colors, encoded.
struct Palette { float4 backTop, backBottom, groundTop, groundBottom, markTop, markBottom, root, accent; };
// Uniforms in SessionRestoreRenderer.swift.
struct Uniforms {
    float4 center;    // 1 on a light theme
    float4 rotation;  // local to world
    float4 scale;     // w: presence
    float4 bend;      // lean sideways and forward, root light, cursor blink
    float4 camera;    // distance, tangent of half the field, world units per pixel at distance 1, half the view's side
    float4 size;      // pixels, pattern, how clear the ground is
    Palette colors;
};

// SessionRestoreIcon.Design.
constant int design [[function_constant(0)]];
constant bool isBare = design == 1, isPrompt = design == 2, isMonitor = design == 3, isRadical = design == 4;
constant bool isFramed = design == 0 || design == 2;
// SessionRestoreIcon.Pattern.
constant float crt = 1, stripes = 2, glowingStripes = 3;

constant float halfDepth = .25, boxFloor = -.17, groundFront = .15, lean = .181;
constant float groundTop = isBare ? -.379 : -.348;
/// The opening of the box, its corner, and the slope of its lip.
constant float opening = isBare ? .935 : .846, openingCorner = isBare ? .54 : .50, lip = isBare ? .030 : .062;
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


// MARK: Marks

/// Undoes the hash's bend, which grows from the ground up, then its slant.
static float3 straightened(float3 p, constant Uniforms &u) {
    float up = max(p.y - groundTop, 0.0);
    p.xz -= u.bend.xy*up*up;
    p.x += .0115 - p.y*lean;
    return p;
}
// The unframed icons have the larger hash, its rungs at the same heights.
constant float markSize = isBare ? 1.11 : 1;
/// They end inside the ground.
static float uprights(float2 q) {
    q.x += isBare ? .008 : 0;
    return roundRect(float2(abs(q.x) - .177*markSize, q.y - (isBare ? .064 : .028)), float2(.079*markSize, isBare ? .664 : .628), .038*markSize);
}
static float rungs(float2 q) { return roundRect(float2(q.x, abs(q.y - .1015) - .1955), float2(.425, .082)*markSize, .036*markSize); }
static float rootedMark(float2 q) { return min(uprights(q), rungs(q)); }

/// The lettered hash, centered, and the underscore that follows it.
static float letterHash(float2 p) {
    p.x -= p.y*.118;
    return min(roundRect(float2(abs(p.x) - .130, p.y), float2(.0625, .381), .008),
               roundRect(float2(p.x, abs(p.y - .0105) - .1355), float2(.3145, .0605), .008));
}
static float letterCursor(float2 p) { return roundRect(p - float2(.687, -.346), float2(.250, .0605), .008); }

// The monitor nods on its trunk.
static float3 nodded(float3 p, constant Uniforms &u) {
    float up = max(p.y + .13, 0.0);
    p.z -= max(u.bend.y, -.03)*up*.62;
    p.x -= u.bend.x*up*.5;
    return p;
}
constant float2 monitorCenter = float2(0, .34);
constant float letterSize = .492;
static float2 onMonitor(float2 p) { return (p - float2(-.234, .34))/letterSize; }

constant float2 radicalA = float2(-1.08, -.12), radicalB = float2(-.72, -.54), radicalC = float2(-.28, .60), radicalD = float2(1.28, .60);
static float segment(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    return length(pa - ba*saturate(dot(pa, ba)/dot(ba, ba)));
}
static float radicalLine(float2 p) { return min(segment(p, radicalA, radicalB), min(segment(p, radicalB, radicalC), segment(p, radicalC, radicalD))); }
static bool aboveRadical(float2 p) {
    float y = p.x < radicalB.x ? mix(radicalA.y, radicalB.y, (p.x - radicalA.x)/(radicalB.x - radicalA.x))
                               : mix(radicalB.y, radicalC.y, min((p.x - radicalB.x)/(radicalC.x - radicalB.x), 1.0));
    return p.y > y;
}
static float chevron(float2 p) { p.y = abs(p.y + .20); return segment(p, float2(.06, 0), float2(-.14, .20)) - .06; }
static float promptCursor(float2 p) { return segment(p, float2(.24, -.42), float2(.48, -.42)) - .06; }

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

/// The monitor's roots: five a side, tapering as they fork.
static float monitorRoots(float2 p) {
    p.x = abs(p.x);
    // Bends the straight strokes below into something grown.
    p += float2(.011*sin(p.y*23 + 1), .013*sin(p.x*19 + .4))*smoothstep(.03, .15, p.x);
    float d = smoothMin(stroke(p, float2(0, -.10), float2(0, -.30), .100, .062), stroke(p, float2(.0, -.27), float2(.10, -.315), .055, .040), .07);
    d = smoothMin(d, stroke(p, float2(.10, -.315), float2(.33, -.305), .036, .027), .05);
    d = smoothMin(d, stroke(p, float2(.33, -.305), float2(.50, -.345), .027, .021), .03);
    d = smoothMin(d, stroke(p, float2(.50, -.345), float2(.64, -.440), .021, .013), .03);
    d = smoothMin(d, stroke(p, float2(.64, -.440), float2(.79, -.465), .013, .003), .03);
    d = smoothMin(d, stroke(p, float2(.37, -.32), float2(.47, -.42), .022, .018), .03);
    d = smoothMin(d, stroke(p, float2(.47, -.42), float2(.57, -.53), .018, .012), .03);
    d = smoothMin(d, stroke(p, float2(.57, -.53), float2(.70, -.60), .012, .003), .03);
    d = smoothMin(d, stroke(p, float2(.06, -.33), float2(.19, -.43), .046, .030), .05);
    d = smoothMin(d, stroke(p, float2(.19, -.43), float2(.34, -.50), .026, .020), .03);
    d = smoothMin(d, stroke(p, float2(.34, -.50), float2(.43, -.64), .020, .012), .03);
    d = smoothMin(d, stroke(p, float2(.43, -.64), float2(.59, -.695), .012, .003), .03);
    d = smoothMin(d, stroke(p, float2(.19, -.43), float2(.245, -.60), .026, .019), .03);
    d = smoothMin(d, stroke(p, float2(.245, -.60), float2(.34, -.74), .019, .011), .03);
    d = smoothMin(d, stroke(p, float2(.34, -.74), float2(.42, -.78), .011, .003), .03);
    d = smoothMin(d, stroke(p, float2(.02, -.36), float2(.085, -.52), .040, .026), .05);
    d = smoothMin(d, stroke(p, float2(.085, -.52), float2(.055, -.70), .024, .016), .03);
    d = smoothMin(d, stroke(p, float2(.055, -.70), float2(.095, -.87), .016, .003), .03);
    d = smoothMin(d, stroke(p, float2(.085, -.52), float2(.165, -.66), .020, .015), .03);
    return smoothMin(d, stroke(p, float2(.165, -.66), float2(.30, -.82), .015, .003), .03);
}

// MARK: The object

constant float nowhere = 10;
struct Parts { float frame, upright, rung, ground; };
static float outline(float2 p) { return squircle(p, 1, .58); }
/// A block from the back of the icon to `front`.
static float block(float2 p, float z, float front) {
    float middle = (front - halfDepth)*.5;
    return extrude(outline(p), abs(z - middle) - (front + halfDepth)*.5, z > middle ? .065 : .14);
}
static Parts parts(float3 p, constant Uniforms &u) {
    Parts d;
    if (isMonitor) {
        float3 q = nodded(p, u);
        float2 m = q.xy - monitorCenter;
        d.frame = block(p.xy, p.z, .15);
        // The screen sits in a tray.
        d.ground = smoothMax(extrude(roundRect(m, float2(.695, .473), .176), abs(q.z - .195) - .085, .034),
                             -max(roundRect(m, float2(.607, .389), .120), .222 - q.z), .014);
        float2 l = onMonitor(q.xy) + float2(0, 0);
        d.upright = extrude(letterHash(l)*letterSize, abs(q.z - .235) - .026, .008);
        d.rung = extrude(letterCursor(l)*letterSize, abs(q.z - .235) - .026, .008);
        return d;
    }
    if (isRadical) {
        float line = radicalLine(p.xy), lift = max(u.bend.y, -.02)*.5;
        d.frame = block(p.xy, p.z, .13);
        d.ground = smoothMax(extrude(aboveRadical(p.xy) ? -line : line, p.z - .155, .02), block(p.xy, p.z, .155), .01);
        d.rung = smoothMax(extrude(line - .12, abs(p.z - .08) - .12, .030), block(p.xy*1.035, p.z, .20), .014);
        d.upright = extrude(min(chevron(p.xy), promptCursor(p.xy)), abs(p.z - .185 - lift) - .052, .046);
        return d;
    }
    float inner = squircle(p.xy, opening, openingCorner);
    // The lip slopes into the box: a black gasket, where there is a frame.
    // That slope makes distances look longer than they are, hence the .7.
    float box = max((inner - lip*saturate((p.z - .15)/.07))*(p.z > .13 ? .7 : 1.0), boxFloor - p.z);
    d.frame = smoothMax(block(p.xy, p.z, halfDepth), -box, .014);
    if (isPrompt) {
        float3 q = p;
        q.z -= max(u.bend.y, -.05)*.55*(1 + .6*q.y);
        q.x -= u.bend.x*(q.y + .38)*.5;
        d.upright = extrude(letterHash(q.xy + float2(.316, 0)), abs(q.z - .02) - .060, .016);
        d.rung = extrude(letterCursor(q.xy + float2(.316, 0)), abs(q.z - .02) - .060, .016);
        d.ground = nowhere;
        return d;
    }
    d.ground = max(extrude(max(inner - (isBare ? .016 : .03), p.y - groundTop), p.z - groundFront, .014), boxFloor - .01 - p.z);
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

constant float3 stripeColors[6] = { float3(.49, .73, .28), float3(.95, .77, .25), float3(.92, .57, .19),
                                    float3(.87, .28, .24), float3(.47, .19, .65), float3(.20, .54, .84) };
/// What is at the back of the box. `soft` blurs its pattern.
static float3 scenery(float2 p, float soft, constant Uniforms &u) {
    float pattern = u.size.z;
    if (isBare && pattern >= stripes) {
        float2 at = float2(1 + p.x, 1 - p.y)*256;
        soft = max(soft*2.8, .004);
        if (pattern < glowingStripes) {
            float s = dot(at, float2(1.0/171, 1.0/195));
            float3 c = linearized(stripeColors[0]);
            const float edges[5] = { 1, 1.87, 2.83, 3.69, 4.58 };
            for (int i = 0; i < 5; i++) c = mix(c, linearized(stripeColors[i + 1]), smoothstep(-soft, soft, s - edges[i]));
            return c;
        }
        // Each band is lit from its upper edge, which shines.
        float s = (dot(at, float2(1.0/173, 1.0/180)) - 1)/.82 + 1, band = clamp(floor(s), 0.0, 5.0), into = s - band;
        float3 own = linearized(stripeColors[int(band)]), next = linearized(stripeColors[min(int(band) + 1, 5)]);
        float away = band == 0 ? 1 - into : into;
        float3 c = own*mix(.40, .030, smoothstep(-.1, 1.0, away));
        c = mix(c, next*.50, smoothstep(1 - soft, 1.0, into)*.5*step(band, 4.0));
        float line = min(band > 0 ? into : 9.0, band < 5 ? 1 - into : 9.0), width = .010 + soft;
        c += (into < .5 ? own : next)*smoothstep(width, 0.0, line)*.9*(.014/width);
        return c*(1.15 - .50*dot(p, p));
    }
    return (pattern == crt ? 1.0 : 1.32)*linearized(mix(u.colors.backTop.rgb, u.colors.backBottom.rgb, saturate((1 - p.y)/1.4)));
}
static float scanlines(float y, float pixel) { return mix(1, .80 + .20*cos(y*260), smoothstep(.012, .006, pixel)); }

/// The flat outline of whatever stands in the box, seen along `light`.
static float marks(float3 p, constant Uniforms &u) {
    if (isPrompt) return min(letterHash(p.xy + float2(.316, 0)), letterCursor(p.xy + float2(.316, 0)));
    return rootedMark(straightened(p, u).xy);
}
/// What of the box's light the marks and the frame's lip keep from a point.
static float shade(float3 p, constant Uniforms &u, float3 light) {
    float d = marks(p + light/max(light.z, .3)*max(.03 - p.z, 0.0), u);
    float blur = .018 + max(.02 - p.z, 0.0)*.28;
    float cast = smoothstep(blur, -blur, d)*.34 + .20*exp(-max(d, 0.0)*16);
    float2 edge = p.xy + light.xy*(groundFront - p.z)*.9;
    return (1 - cast)*mix(.74, 1.06, smoothstep(.02, -.15, squircle(edge, opening, openingCorner)));
}

/// A glossy solid of one color.
static float3 lacquer(float3 base, float3 n, float3 d, constant Uniforms &u) {
    float3 wn = turn(u.rotation, n), r = reflect(turn(u.rotation, d), wn);
    float3 c = base*(.46 + .66*saturate(dot(wn, lightDirection)*.75 + .25)) + base*studio(r, .5)*.14;
    return c + studio(r, .09)*(.010 + .42*(fresnel(-dot(d, n)) - .04));
}

static float stamp(float2 q) { return min(roundRect(float2(abs(q.x) - .177, q.y - .1), float2(.079, .5), .038), roundRect(float2(q.x, abs(q.y - .1015) - .1955), float2(.425, .082), .036)); }
/// The hash is stamped into the back of every icon.
static float3 stamped(float3 p, float3 n) {
    if (p.z > .004 - halfDepth) return n;
    float2 q = float2(-p.x + .0115 - p.y*lean, p.y)*1.15, e = float2(.004, 0);
    float m = stamp(q), wall = smoothstep(.0, -.008, m)*smoothstep(-.045, -.02, m);
    float2 g = float2(stamp(q + e) - stamp(q - e), stamp(q + e.yx) - stamp(q - e.yx))/.008;
    return normalize(n + float3(-g.x, g.y, 0)*wall*.8);
}
static float3 metal(float3 p, float3 n, float3 d, constant Uniforms &u) {
    float3 wn = turn(u.rotation, n), r = reflect(turn(u.rotation, d), wn);
    float3 base = linearized(mix(float3(.40, .40, .42), float3(.66, .66, .69), saturate(p.y*.5 + .5)));
    float3 c = base*(.16 + .62*saturate(dot(wn, lightDirection))) + base*studio(r, .42)*.85 + studio(r, .05)*.05;
    return c + studio(r, .1)*fresnel(-dot(d, n))*.35;
}

static float3 soil(float3 p, float3 in, constant Uniforms &u) {
    float3 own = linearized(mix(u.colors.groundBottom.rgb, u.colors.groundTop.rgb, smoothstep(-.85, groundTop, p.y)));
    if (!isBare || u.size.w <= 0) return own;
    return mix(own, scenery(p.xy + in.xy/max(-in.z, .3)*.2, .045, u), u.size.w);
}
static float3 earth(float3 p, float3 n, float3 d, constant Uniforms &u) {
    float3 wn = turn(u.rotation, n), r = reflect(turn(u.rotation, d), wn), in = refract(d, n, 1/1.35);
    float3 front = soil(p, in, u), root = linearized(u.colors.root.rgb), accent = linearized(u.colors.accent.rgb);
    if (n.y > .6) {
        // The surface, seen when the icon tips toward you.
        float3 q = straightened(p, u);
        float trunk = uprights(float2(q.x, 0)), stem = length(max(float2(trunk, abs(q.z + .005) - .052), 0.0));
        float3 top = root*(isBare && u.size.w > 0 ? .80 : u.size.z == crt ? .55 : 1.5)*mix(.45, 1.0, smoothstep(.0, .10, stem));
        return top*mix(.35, 1.0, smoothstep(boxFloor, groundFront, p.z)) + scenery(float2(p.x, .2), .1, u)*.06;
    }
    // Frosted: the roots lie inside it, out of focus.
    float2 q = p.xy + in.xy/max(-in.z, .3)*.09;
    float2 at = isBare ? (q - float2(-.006, groundTop))/markSize + float2(0, -.348) : q;
    float m = roots(at), blurred = smoothstep(.050, -.046, m + .012*smoothstep(-.45, -.65, at.y));
    float fade = smoothstep(-.70, -.50, at.y);
    float3 c = mix(front, root, blurred*mix(.45, .92, max(fade, step(crt, u.size.z))));
    // After a landing, light climbs the roots into the hash.
    float climb = exp(-pow((at.y + .70 - (1 - u.bend.z)*.42)*6, 2.0));
    c += accent*u.bend.z*blurred*(.10 + .55*climb);
    c += (isBare && u.size.w > 0 ? float3(.5) : root*1.9 + front*.4)*smoothstep(.016, .0, abs(p.y - groundTop + .005))*.55;
    c *= mix(isBare ? .85 : .55, 1.0, smoothstep(.0, -.10, squircle(p.xy, opening, openingCorner)));
    return c + studio(r, .5)*(.012 + .10*(fresnel(-dot(d, n)) - .04));
}

/// The hash as a tube would draw it.
static float3 phosphor(float3 p, float3 n, float pixel, constant Uniforms &u) {
    float m = rootedMark(straightened(p, u).xy);
    float3 c = linearized(u.colors.accent.rgb)*(.26 + .95*exp(min(m, 0.0)*34) + .25*(1 - abs(n.z)));
    return c*scanlines(p.y, pixel)*(1 + u.bend.z*.5) + float3(.35, .5, .3)*exp(min(m, 0.0)*90)*.5;
}
static float3 pale(float3 p, float3 n, float3 d, bool rung, constant Uniforms &u) {
    float3 wn = turn(u.rotation, n), r = reflect(turn(u.rotation, d), wn);
    float3 behind = scenery(p.xy, .12, u), q = straightened(p, u);
    float high = saturate((p.y - groundTop)/1.0);
    float3 base = mix(u.colors.markBottom.rgb, u.colors.markTop.rgb, high);
    if (rung) {
        // Frosted glass: an upright behind it shows through, blurred.
        float x = straightened(p + d/max(-d.z, .3)*.07, u).x;
        float upright = smoothstep(.045, -.045, abs(abs(x) - .177*markSize) - .079*markSize);
        base = mix(mix(base*.97, encoded(behind), .20), mix(base, u.colors.markTop.rgb, .6), upright*.9);
    } else {
        // Shaded where a rung passes in front.
        base *= 1 - .20*exp(-max(rungs(q.xy + float2(0, .025)), 0.0)*28);
        base *= mix(.72, 1.0, smoothstep(.0, .14, p.y - groundTop));
    }
    float3 c = linearized(base);
    float diffuse = dot(wn, lightDirection);
    c *= .50 + .76*saturate(diffuse*.62 + .38)/.84*.62;
    // Edges: light from above on the upper ones, the sky in the lower ones.
    c += float3(.9, .96, 1)*pow(saturate(n.y), 2.0)*.34*saturate(diffuse + .3);
    c = mix(c, c*.45 + behind*.35, pow(saturate(-n.y), 1.5)*.75);
    c = mix(c, c*.62 + behind*.12, pow(saturate(n.x), 2.0)*.55);
    c += linearized(u.colors.accent.rgb)*u.bend.z*.14*exp(-high*2.2);
    return c + studio(r, .12)*fresnel(-dot(d, n))*.55;
}
static float3 lettering(float3 p, float3 n, float3 d, float low, float height, bool cursor, constant Uniforms &u) {
    float3 base = linearized(mix(u.colors.markBottom.rgb, u.colors.markTop.rgb, saturate((p.y - low)/height)));
    float3 c = lacquer(base, n, d, u)*mix(1.0, .55, saturate(-n.y)) + base*.10;
    return cursor ? c*mix(.20, 1.0, u.bend.w) : c;
}

static float3 monitorBody(float3 p, float3 n, float3 d, constant Uniforms &u) {
    float3 base = linearized(mix(u.colors.backBottom.rgb, u.colors.backTop.rgb, saturate(p.y*.45 + .55 - .25*dot(p.xy, p.xy))));
    if (p.z < .10) return lacquer(base, stamped(p, n), d, u);
    // The roots stand a little proud of the block.
    const float2 e = float2(.004, 0);
    float m = monitorRoots(p.xy), on = smoothstep(.006, -.006, m);
    float2 slope = float2(monitorRoots(p.xy + e) - monitorRoots(p.xy - e), monitorRoots(p.xy + e.yx) - monitorRoots(p.xy - e.yx))/.008;
    n = normalize(n + float3(slope*on*smoothstep(-.030, .0, m)*.9, 0));
    float2 under = nodded(float3(p.xy + float2(-.03, .09), .2), u).xy - monitorCenter;
    float cast = .55*smoothstep(.10, -.10, roundRect(under, float2(.695, .473), .176))
               + .38*(1 - on)*smoothstep(.030, -.012, monitorRoots(p.xy + float2(-.012, .022)));
    base = mix(base, linearized(mix(u.colors.root.rgb*.86, u.colors.root.rgb*float3(1, 1.15, 1), smoothstep(-.75, -.15, p.y))), on);
    float climb = exp(-pow((p.y + .85 - (1 - u.bend.z)*.80)*5, 2.0));
    return lacquer(base, n, d, u)*(1 - saturate(cast)) + linearized(u.colors.accent.rgb)*on*u.bend.z*(.12 + .8*climb);
}
static float3 monitorCase(float3 p, float3 n, float3 d, constant Uniforms &u) {
    float3 q = nodded(p, u);
    float2 m = q.xy - monitorCenter;
    float inner = roundRect(m, float2(.607, .389), .120);
    if (inner > -.006 || q.z > .24 || q.z < .10)
        return lacquer(linearized(mix(u.colors.groundBottom.rgb, u.colors.groundTop.rgb, saturate(m.y*1.05 + .5))), n, d, u)*1.10;
    // Dark glass, with the room in its corner.
    float3 c = linearized(mix(float3(.035, .125, .400), float3(.018, .050, .215), saturate(.5 - m.y*1.1 + m.x*.15)));
    c *= 1 - .45*smoothstep(.05, -.02, min(letterHash(onMonitor(q.xy + float2(-.012, .018))), letterCursor(onMonitor(q.xy + float2(-.012, .018)))));
    float3 r = reflect(turn(u.rotation, d), turn(u.rotation, n));
    float glare = smoothstep(-.01, .01, m.x + m.y*1.05 - .44 - r.x*.9)*saturate(.25 + m.y*1.6);
    return c*mix(.55, 1.0, smoothstep(.0, -.05, inner)) + float3(.10, .20, .42)*glare*.55 + studio(r, .06)*.022;
}

/// What the bar or the prompt of a radical keeps the light from.
static float radicalShadow(float3 p, constant Uniforms &u) {
    float2 q = p.xy + lightDirection.xy*float2(.10, .11);
    float gap = max(u.bend.y, 0.0), soft = .05 + gap*.25;
    float prompt = min(chevron(q + float2(0, gap*.2)), promptCursor(q + float2(0, gap*.2)));
    return .42*smoothstep(.07, -.05, radicalLine(q) - .12) + .40*smoothstep(soft, -soft, prompt)/(1 + gap*3);
}
static float3 radical(float3 p, float3 n, float3 d, int part, constant Uniforms &u) {
    float fall = mix(.84, 1.14, saturate(p.y*.5 + .5));
    if (part == 0) {
        float3 c = lacquer(linearized(u.colors.backTop.rgb)*fall, stamped(p, n), d, u);
        return p.z > .09 ? c*(1 - saturate(radicalShadow(p, u))) : c;
    }
    if (part == 1) return lacquer(linearized(u.colors.groundTop.rgb)*fall, n, d, u)*(1 - .28*smoothstep(.06, -.04, radicalLine(p.xy + lightDirection.xy*.07) - .12));
    float3 base = linearized(part == 2 ? u.colors.groundBottom.rgb : u.colors.markTop.rgb);
    // The edges catch the light, as the icon's glass does.
    float rim = (1 - abs(n.z))*saturate(n.y*.7 + .45);
    float3 c = lacquer(base*fall, n, d, u) + (base*.5 + .06)*rim*.5;
    bool cursor = part == 3 && p.x > .16;
    return part == 3 ? (c + base*(.04 + u.bend.z*.35))*(cursor ? mix(.38, 1.0, u.bend.w) : 1) : c;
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
    // Out of steps while skimming a surface: it is there.
    hit = hit || (t < end && last < .02);
    if (!hit) { edge = edge || last < pixel*t*3; return 0; }
    float3 p = ro + rd*t, n = normalAt(p, u);
    Parts d = parts(p, u);
    float first = nearest(d), width = pixel*t*1.4;
    int near = int(d.frame < first + width) + int(d.ground < first + width) + int(d.upright < first + width) + int(d.rung < first + width);
    edge = edge || near > 1 || dot(n, rd) > -.35;

    if (isMonitor) {
        if (first == d.upright || first == d.rung) return float4(lettering(p, n, rd, .15, .38, first == d.rung, u), 1);
        if (first == d.ground) {
            edge = edge || abs(roundRect(nodded(p, u).xy - monitorCenter, float2(.607, .389), .120)) < width*2;
            return float4(monitorCase(p, n, rd, u), 1);
        }
        edge = edge || (p.z > .10 && abs(monitorRoots(p.xy)) < width*1.5);
        return float4(monitorBody(p, n, rd, u), 1);
    }
    if (isRadical) return float4(radical(p, n, rd, first == d.frame ? 0 : first == d.ground ? 1 : first == d.rung ? 2 : 3, u), 1);

    bool isTube = design == 0 && u.size.z == crt;
    if (isPrompt && (first == d.upright || first == d.rung)) return float4(lettering(p, n, rd, -.42, .80, first == d.rung, u), 1);
    if (first == d.upright || first == d.rung)
        return float4(isTube ? phosphor(p, n, pixel*t, u) : pale(p, n, rd, first == d.rung, u), 1);
    if (first == d.ground) return float4(earth(p, n, rd, u), 1);

    float inner = squircle(p.xy, opening, openingCorner);
    // The lip's two seams and the corner at the back of the box.
    edge = edge || abs(inner - lip - .0015) < width || (p.z > .14 && inner < width*3) || (p.z < boxFloor + width*2 && inner > -width*2);
    bool outside = inner > lip + .0015 || p.z < boxFloor - .02;
    bool onLip = p.y < groundTop ? p.z > .10 : p.z > .146 && inner > .003;
    if (isFramed && outside) return float4(metal(p, stamped(p, n), rd, u), 1);
    if (isBare && (outside || onLip)) {
        // No frame: the block itself is sky and earth to its edges.
        edge = edge || abs(p.y - groundTop) < width*1.5;
        float3 base = mix(soil(p, rd, u), scenery(p.xy, pixel*t, u), smoothstep(-.002, .002, p.y - groundTop));
        return float4(lacquer(base, stamped(p, n), rd, u), 1);
    }
    if (onLip && !(isPrompt && p.z < .146)) {
        float3 r = reflect(turn(u.rotation, rd), turn(u.rotation, n));
        return float4(float3(.0085) + studio(r, .30)*.018, 1);
    }
    // The back, lit from within so its colors are the icon's own.
    float3 c = scenery(p.xy, pixel*t, u)*shade(p, u, unturn(u.rotation, lightDirection));
    if (isTube) {
        float m = max(marks(float3(p.xy, 0), u), 0.0);
        c = (c + linearized(u.colors.accent.rgb)*(.20*exp(-m*16) + .035*exp(-m*4)))*scanlines(p.y, pixel*t);
    }
    if (n.z < .6) c *= mix(.42, .74, smoothstep(boxFloor, .14, p.z));
    return float4(c, 1);
}

/// The screen behind: the icon's shadow, and on a dark theme its light.
static float4 screen(float3 ro, float3 rd, constant Uniforms &u) {
    float3 p = ro - rd*(ro.z/rd.z);
    float fade = smoothstep(.98, .60, length(p.xy)/u.camera.w), rise = max(u.center.z - halfDepth, 0.0), light = u.center.w;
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
    float3 accent = u.colors.accent.rgb;
    float strength = saturate(2*(1 - min3(accent.r, accent.g, accent.b)/max3(accent.r, accent.g, accent.b)));
    float glow = .20*strength*(1 - light)*u.scale.w*exp(-dot(to, to)*.62)/(1 + rise*.25)*(1 - a);
    return float4(accent*accent*.9*glow, a + glow)*fade*fade;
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
