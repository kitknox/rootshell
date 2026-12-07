#include "TabCloseShaderCommon.h"

namespace tab_close {
// The tab turns to a glossy gel, tears off the top edge and slides out the
// bottom. What stays stuck to the top hangs as drips that neck, pinch off and
// fall. Everything is closed form in time.

struct Goo {
    float d;        // Signed distance, negative inside.
    float2 origin;  // Where on the capture this material started, in scene units.
    float radius;   // Local half thickness, so strands and drops shade round.
    float thin;     // 1 on drips and strands, 0 on the sheet.
};

struct Scene {
    float t, seed, s, gel, fade;
    float2 aspect;
};

static inline float smin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0)/k;
    return min(a, b) - h*h*k*.25;
}

// Smooth union that also blends what the material is.
static inline void merge(thread Goo &g, float d, float2 origin, float radius, float thin, float k) {
    float keep = saturate(.5 + .5*(d - g.d)/k);
    g.origin = mix(origin, g.origin, keep);
    g.radius = mix(radius, g.radius, keep);
    g.thin = mix(thin, g.thin, keep);
    g.d = smin(g.d, d, k);
}

// Intersection of two half spaces given their distances, with a round corner.
static inline float rounded(float dx, float dy, float r) {
    float2 q = float2(dx, dy) + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// A vertical round cone from r1 at the origin to r2 at depth h.
static inline float cone(float2 p, float r1, float r2, float h) {
    h = max(h, abs(r1 - r2) + 1e-4);
    p.x = abs(p.x);
    float b = (r1 - r2)/h, a = sqrt(1.0 - b*b);
    float k = dot(p, float2(-b, a));
    if (k < 0) return length(p) - r1;
    if (k > a*h) return length(p - float2(0, h)) - r2;
    return dot(p, float2(a, b)) - r1;
}

static inline float ellipse(float2 p, float2 ab) {
    float k0 = length(p/ab), k1 = length(p/(ab*ab));
    return k0*(k0 - 1.0)/max(k1, 1e-5);
}

static float sheetLag(float x, Scene sc) {
    return .04*noise(float2(x*2.2/sc.s + 3.1, sc.seed)) + .02*noise(float2(x*7.0/sc.s, sc.seed + 2.0));
}

// The sheet's torn top edge: still for the gel, then a slow tear and a drop.
static float sheetTop(float x, Scene sc) {
    float f = saturate((sc.t - .26 - sheetLag(x, sc))/1.40);
    return (sc.aspect.y + .3)*pow(f, 2.1);
}

static float bandDepth(float x, Scene sc) {
    return sc.s*(.026 + .018*noise(float2(x*7.0/sc.s, sc.seed + 5.0)))*sc.fade;
}

static void addDrip(thread Goo &g, float2 p, int cell, Scene sc, float ins) {
    float c = .17*sc.s, t = sc.t, H = sc.aspect.y;
    float h1 = hash(float2(cell, sc.seed)), h2 = hash(float2(cell + 31.7, sc.seed));
    float h3 = hash(float2(cell - 17.3, sc.seed*1.31)), h4 = hash(float2(cell + 7.9, sc.seed*.77));
    if (h4 < .16) return;
    float rh = sc.s*(.024 + .020*h2);
    float x = (float(cell) + .5 + .38*(h1 - .5))*c;
    if (x < ins + 2.0*rh || x > sc.aspect.x - ins - 2.0*rh) return;
    float2 q = p - float2(x, 0);
    if (abs(q.x) > 3.0*rh + .03*sc.s) return;

    float band = bandDepth(x, sc);
    // A drip starts once the sheet has torn a little below the band.
    float start = .24 + sheetLag(x, sc) + 1.40*pow(.05/(H + .3), 1.0/2.1) + .12*h3;
    float L0 = .045*sc.s + band;
    float pinchLength = (.22 + .30*h3)*H + L0;
    float tau = .24 + .12*h4;
    float grow = log(pinchLength/L0);
    float pinch = start + tau*grow;
    if (pinch > 1.40) { tau = (1.40 - start)/grow; pinch = 1.40; }
    float snap = min(start + .30 + .50*h1, pinch - .03);
    float2 origin = float2(x + q.x*.35, clamp(band*.6 + (p.y - band)*.08, 0.0, max(band, .001)));
    float rt = 1.45*rh*sc.fade;

    if (t < pinch) {
        float span = t < start ? mix(band, L0, smoothstep(.12, start, t)) : L0*exp((t - start)/tau);
        float head = rh*mix(.5, 1.0, smoothstep(start - .15, start + .35, t));
        float neck = head*clamp(1.1*sqrt(L0/span), .26, .72)*mix(.28, 1.0, saturate((pinch - t)/.22));
        float center = span - head;
        // A pendant drop sways a little under its own weight.
        float sway = .12*rh*sin(7.0*t + 6.2*h1)*smoothstep(start, pinch, t);
        float drip = smin(cone(q, rt, neck, center), length(q - float2(sway, center)) - head, .55*head);
        merge(g, drip, origin, head, 1, .04*sc.s);

        // The bridge to the falling sheet thins, beads up, and parts.
        float gap = sheetTop(x, sc) - span;
        float parted = saturate((t - snap)/.11);
        if (gap > 0 && parted < 1) {
            float rs = max(.0022*sc.s, neck*.8/(1.0 + gap/(.05*H)));
            float beads = smoothstep(snap - .18, snap, t);
            float wave = max(gap/(3.0 + 3.0*h2), 10.0*rs);
            float mid = span + .5*gap, cut = .5*gap*parted;
            float y = p.y < mid ? clamp(p.y, span, mid - cut) : clamp(p.y, mid + cut, span + gap);
            float bead = .5 + .5*cos(2*pi*(p.y - span)/wave);
            float r = rs*(1.0 - .45*parted)*(1.0 - .7*beads*bead);
            float foot = smoothstep(.0, .35*gap, p.y - span - .65*gap);
            r *= 1.0 + 1.2*foot*foot;
            merge(g, length(float2(q.x, p.y - y)) - r, origin, max(r, .2*rh), 1, .018*sc.s);
        }
        return;
    }

    float dt = t - pinch;
    float speed = min(pinchLength/tau, 3.0*H), gravity = 4.5*H;
    float fall = speed*dt + .5*gravity*dt*dt;
    // The freed drop rings for a moment, stretched by the air.
    float ring = sin(dt*38.0 + h2*3.0)*exp(-dt/.16);
    float2 ab = rh*float2(1.0 + .16*ring, (1.0 - .16*ring)*(1.0 + .25*saturate(dt*4.0)));
    float2 drop = float2(x, pinchLength - rh + fall);
    merge(g, ellipse(p - drop, ab), origin, rh, 1, .010*sc.s);
    if (h1 > .3) {
        // The neck collapses into a satellite droplet just behind.
        float sat = .34*rh;
        float2 bead = float2(x, pinchLength - 2.5*rh + .85*fall);
        merge(g, length(p - bead) - sat, origin, sat, 1, .006*sc.s);
    }
    // The stub snaps back, rings, and drains into the band.
    float recoil = .26 + .34*exp(-dt/.09)*cos(dt*27.0);
    float stub = (band + (pinchLength - band)*recoil*.6)*sc.fade;
    float knob = .72*rh*sc.fade;
    if (knob > 1e-4) {
        float tip = smin(cone(q, rt, .62*knob, stub - knob), length(q - float2(0, stub - knob)) - knob, .5*knob);
        merge(g, tip, origin, knob, 1, .02*sc.s);
    }
}

static Goo goo(float2 p, Scene sc) {
    float ins = .010*sc.s*sc.gel, rc = .05*sc.s*sc.gel + 1e-4;
    float side = max(ins - p.x, p.x - (sc.aspect.x - ins));
    float top = sheetTop(p.x, sc);
    float depth = p.y - top;
    float torn = smoothstep(0.0, .08*sc.s, top);
    Goo g;
    // Until it tears, the sheet continues past the top frame, so it has no rim there.
    g.d = rounded(side, -(depth + .12*sc.s*(1.0 - torn)), rc);
    // Material near the torn edge lags the bulk, stretching the text there.
    // Bounded so the remap never folds over and mirrors the text.
    float drag = .07*sc.s*(1.0 - exp(-top/(.15*sc.s)))*exp(-max(depth, 0.0)/(.10*sc.s));
    g.origin = float2(p.x, p.y - top + drag);
    g.radius = 1;
    g.thin = 0;
    float band = bandDepth(p.x, sc);
    // While still attached the band is just the sheet, with no step in height.
    float stuck = mix(1.0, max(.5*band, 1e-4), torn);
    merge(g, rounded(side, p.y - band, .5*rc), p, stuck, 0, .045*sc.s);

    int cell = int(floor(p.x/(.17*sc.s)));
    for (int k = cell - 1; k <= cell + 1; ++k) addDrip(g, p, k, sc, ins);
    return g;
}

// Height of a round bead of the local radius, capped flat on the sheet, plus
// jelly ripples and the flow lines combed into it as it slides.
static float height(Goo g, Scene sc, float bevel) {
    float r = min(g.radius, bevel);
    float x = clamp(-g.d, 0.0, r);
    float h = sqrt(max(x*(2.0*r - x), 0.0));
    float inside = saturate(-g.d/bevel);
    float2 o = g.origin/sc.s;
    float jelly = exp(-sc.t/.40)*smoothstep(0.0, .10, sc.t);
    float ripple = sin(o.y*16.0 - sc.t*13.0 + 2.5*noise(o*2.0))*sin(o.x*11.0 + sc.t*7.0);
    float flow = noise(float2(o.x*34.0, o.y*2.4 + sc.seed));
    float lumps = fbm(o*4.0 + sc.seed);
    float detail = .003*jelly*ripple + smoothstep(.25, .9, sc.t)*(.0008*flow + .005*lumps);
    return sc.gel*(h + sc.s*detail*inside);
}

[[host_name("closeSlimeFragment")]]
fragment float4 slime(ScreenVertex in [[stage_in]], constant float4 &u [[buffer(0)]],
                      constant float &hasSuccessor [[buffer(1)]],
                      texture2d<float> source [[texture(0)]], texture2d<float> successor [[texture(1)]]) {
    constexpr sampler sharp(coord::normalized, address::clamp_to_edge, filter::linear,
                            mip_filter::linear, max_anisotropy(8));
    float px = 1.0/min(u.x, u.y);
    Scene sc;
    sc.t = u.z;
    sc.seed = u.w;
    sc.aspect = metric(u);
    // Keep drops a readable size in a small preview.
    sc.s = clamp(700.0*px, 1.0, 2.0);
    sc.gel = smoothstep(0.0, .30, sc.t);
    sc.fade = 1.0 - smoothstep(1.35, 1.9, sc.t);
    float2 p = in.uv*sc.aspect;
    float bevel = .045*sc.s;
    float e = 1.5*px;

    Goo g = goo(p, sc);
    float h = height(g, sc, bevel);
    Goo gx = g, gy = g;
    gx.origin.x += e;
    gy.origin.y += e;
    if (g.d > -(min(g.radius, bevel) + 2.0*e)) {
        gx = goo(p + float2(e, 0), sc);
        gy = goo(p + float2(0, e), sc);
    }
    float3 n = normalize(float3(-(height(gx, sc, bevel) - h)/e, -(height(gy, sc, bevel) - h)/e, 1.0));

    // A thick lens bends the text beneath it.
    float2 bend = n.xy*(.10*h + .004*sc.s*sc.gel);
    float2 uv = (g.origin - bend)/sc.aspect;
    float2 dx = dfdx(uv), dy = dfdy(uv);
    float limit = 6.0*px;
    dx *= min(1.0, limit/max(length(dx), 1e-6));
    dy *= min(1.0, limit/max(length(dy), 1e-6));
    float3 base = source.sample(sharp, uv, gradient2d(dx, dy)).rgb;
    // Drips carry the stirred color of the text, not stretched glyphs.
    float3 stirred = source.sample(film, uv, level(4.5)).rgb;
    base = mix(base, stirred, .85*g.thin);
    float3 theme = source.sample(film, float2(.5), level(16)).rgb;
    float luma = dot(theme, float3(.2126, .7152, .0722));

    float cover = saturate(.5 - g.d/px);
    float3 L = normalize(float3(-.38, -.62, .69));
    float3 H = normalize(L + float3(0, 0, 1));
    float3 color = 0;
    float alpha = 0;
    if (cover > 0) {
        float ndl = dot(n, L);
        float3 lit = base*max(0.0, 1.0 + .9*(ndl - L.z));
        float nh = saturate(dot(n, H));
        float spec = 4.5*pow(nh, 260.0) + .30*pow(nh, 34.0);
        // A studio softbox overhead and a dim floor, seen in the wet surface.
        float3 r = reflect(float3(0, 0, -1), n);
        float box = smoothstep(.10, .38, -r.y)*smoothstep(.80, .42, abs(r.x + .15));
        float3 env = mix(float3(.03), float3(1.5, 1.47, 1.42), box) + .22*smoothstep(-.3, .7, -r.y);
        float fresnel = .035 + .965*pow(1.0 - saturate(n.z), 5.0);
        color = mix(lit, env, fresnel) + spec*float3(1.0, .98, .95);
        // A cool kicker from behind separates dark goo from a dark tab.
        color += .22*pow(1.0 - saturate(n.z), 2.5)*saturate(.4 + n.y)*float3(.75, .85, 1.0);

        // Thin goo lets light through and glows with its own color.
        float thickness = h/max(sc.gel*min(g.radius, bevel), 1e-4);
        float through = g.thin*(1.0 - smoothstep(.15, 1.1, thickness))*.55;
        float3 glow = mix(base, max(base, theme)*1.25 + .06, .5);
        color = mix(color, glow, .35*through);
        float3 behind = 0;
        if (hasSuccessor > .5) {
            float2 at = in.uv + n.xy*.035/sc.aspect;
            float2 split = n.xy*.006/sc.aspect;
            behind = float3(successor.sample(film, at + split).r, successor.sample(film, at).g,
                            successor.sample(film, at - split).b);
            behind *= mix(float3(1), glow, .35);
            color = mix(color, behind, through);
            alpha = cover;
        } else {
            color *= 1.0 - through;
            alpha = cover*(1.0 - through);
        }
        color = mix(base, color, sc.gel)*cover;
        alpha = mix(cover, alpha, sc.gel);
    }
    if (alpha > .999) return float4(color, alpha);

    // Beneath: a wet trail where the sheet slid, then the goo's soft shadow.
    float top = sheetTop(p.x, sc);
    float since = top - p.y;
    float3 under = 0;
    float underAlpha = 0;
    if (since > 0 && top > .02) {
        float trail = .55*sc.gel*exp(-since/(.20*sc.aspect.y))*(1.0 - smoothstep(1.45, 1.95, sc.t))
                    *smoothstep(0.0, .05*sc.s, since);
        float2 f = float2(p.x*48.0/sc.s, p.y*1.3/sc.s + sc.seed);
        float s0 = noise(f), sx = noise(f + float2(.35, 0)), sy = noise(f + float2(0, .35));
        float3 fn = normalize(float3(-(sx - s0)*1.6, -(sy - s0)*.25, 1.0));
        float sheen = .9*pow(saturate(dot(fn, H)), 120.0) + .25*s0*s0*s0;
        // Sheen only: the revealed tab may have moved since its snapshot, and a
        // refracted copy of it would double the live text.
        under = sheen*trail;
        underAlpha = .30*trail*(1.0 - luma*.5);
    }
    float2 offset = float2(.010, .020)*sc.s;
    float occluder = goo(p - offset, sc).d;
    float shadow = sc.gel*mix(.42, .20, luma)*(1.0 - smoothstep(-.012*sc.s, .05*sc.s, occluder));
    under *= 1.0 - shadow;
    underAlpha += (1.0 - underAlpha)*shadow;
    return float4(color + (1.0 - alpha)*under, alpha + (1.0 - alpha)*underAlpha);
}

[[host_name("closeSlimeComposite")]]
fragment float4 resolveSlime(ScreenVertex in [[stage_in]], constant float4 &u [[buffer(0)]],
                             texture2d<float> goo [[texture(0)]], texture2d<float> bloom [[texture(1)]]) {
    // Display values pass through exactly. Glints above them scatter.
    float4 c = goo.sample(film, in.uv, level(0));
    float3 light = (1.0 - exp(-.55*bloom.sample(film, in.uv, level(0)).rgb))*smoothstep(0.0, .30, u.z);
    float alpha = c.a + (1.0 - c.a)*max(light.r, max(light.g, light.b));
    return float4(min(c.rgb, c.a)*(1.0 - light) + light, alpha);
}
}
