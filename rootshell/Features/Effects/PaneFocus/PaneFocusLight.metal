#include "PaneFocusShared.h"

namespace pane_focus {

// MARK: Sheen

// Panes that are not terminals have no picture to redraw: a band of light
// crosses them instead.
static float4 sheen(float2 p, float4 rect, float radius, float level, constant LightUniforms &u, float dark) {
    float d = roundedBox(p, rect, radius);
    if (d > 0) return 0;
    float unit = unitFor(rect.zw);
    float2 along = leaning(u.direction, rect.zw);
    float span = abs(rect.z*along.x) + abs(rect.w*along.y);
    float width = clamp(.20*span, 60.0*unit, 190.0*unit);
    float run = saturate(u.time/.42);
    float head = mix(-1.3*width, span + 1.5*width, run*(1.5 - .5*run));
    float behind = (head - dot(p - rect.xy - rect.zw*.5, along) - .5*span)/width;
    float band = smoothstep(-.55, .10, behind)*(1.0 - smoothstep(.10, 1.55, behind));
    float crest = exp(-pow((behind - .02)/.16, 2.0));
    float3 light = mix(u.tint.rgb, float3(1), .55*dark);
    light = mix(light, spectrum(behind*.95 + .1), .85*u.iridescent);
    float rim = 1.0 + 1.4*smoothstep(-5.0*unit, 0.0, d);
    float amount = (.10*band + .13*crest)*rim*level*u.strength*fadeOut(u.time, .38, .45);
    return glow(light, amount*smoothstep(0.0, -1.0, d), dark);
}

[[host_name("focusSheenFragment")]]
fragment float4 sheens(ScreenVertex in [[stage_in]], constant LightUniforms &u [[buffer(0)]]) {
    float2 p = in.position.xy/u.scale;
    float dark = night(u.paper);
    float4 c = 0;
    if (u.standIn.x > 0) c = over(sheen(p, u.from, u.radius.x, .45, u, dark), c);
    if (u.standIn.y > 0) c = over(sheen(p, u.to, u.radius.y, 1.0, u, dark), c);
    return c;
}

// MARK: Autofocus

// Four corner brackets of a box, as a distance in points.
static inline float brackets(float2 p, float2 middle, float2 half_, float arm) {
    float2 q = abs(p - middle) - half_;
    float across = max(abs(q.y), max(q.x, -q.x - arm));
    float down = max(abs(q.x), max(q.y, -q.y - arm));
    return min(across, down);
}

static inline float4 stroke(float d, float width, float3 color, float alpha, float scale, float dark) {
    float aa = .6/scale;
    float line = 1.0 - smoothstep(width*.5 - aa, width*.5 + aa, d);
    // A soft edge of the opposite shade keeps the marks readable over any text or picture.
    float halo = (1.0 - smoothstep(width*.5, width*.5 + 2.6, d))*.38;
    return over(float4(color, 1)*line*alpha, float4(float3(1.0 - dark), 1)*halo*alpha*mix(1.7, 1.0, dark));
}

[[host_name("focusReticleFragment")]]
fragment float4 reticle(ScreenVertex in [[stage_in]], constant LightUniforms &u [[buffer(0)]]) {
    float2 p = in.position.xy/u.scale;
    float t = u.time, dark = night(u.paper);
    float4 c = 0;
    if (u.plays.y > 0) {
        float unit = unitFor(u.to.zw), locked = smoothstep(.245, .265, t);
        float3 hunting = float3(mix(.20, 1.0, dark));
        float3 color = mix(hunting, mix(u.tint.rgb, float3(1), .12*dark), locked);
        // Overshoots both ways, each hunt smaller, then bites.
        float hunt = t < .255 ? exp(-t/.085)*cos(2.0*pi*7.4*t) : 0;
        float bite = .55*bump(t, .235, .33);
        float alpha = smoothstep(0.0, .025, t)*fadeOut(t, .38, .50);
        // The confirming wink, once.
        alpha *= 1.0 - .55*bump(t, .285, .355);
        float width = (1.9 + 1.0*bite)*mix(.75, 1.0, unit);
        float2 middle = u.to.xy + .5*u.to.zw;
        float2 half_ = max(.5*u.to.zw - 15.0*unit, 8.0)*(1.0 - .115*max(hunt, -.09));
        half_ -= 2.6*unit*bite;
        float arm = min(26.0*unit, .32*min(half_.x, half_.y));
        c = over(stroke(brackets(p, middle, half_, arm), width, color, alpha, u.scale, dark), c);
        // The focus point itself: under the finger, or at the pane's middle.
        float2 spot = u.touched > 0 ? u.entry : middle;
        float side = 17.0*unit*(1.0 + .42*hunt + .55*exp(-t/.05)) - 1.6*unit*bite;
        c = over(stroke(brackets(p, spot, float2(side), 6.0*unit), width*.8, color, alpha*.92, u.scale, dark), c);
        float dot_ = length(p - spot);
        c = over(stroke(dot_, 3.4*unit*(1.0 + bite), color, alpha*locked, u.scale, dark), c);
    }
    if (u.plays.x > 0) {
        // The old subject is let go: its brackets open and thin away.
        float unit = unitFor(u.from.zw), open = 1.0 - pow(1.0 - saturate(t/.30), 3.0);
        float alpha = smoothstep(0.0, .02, t)*fadeOut(t, .05, .28)*.72;
        float2 middle = u.from.xy + .5*u.from.zw;
        float2 half_ = max(.5*u.from.zw - (24.0 - 17.0*open)*unit, 8.0);
        float arm = min(26.0*unit, .32*min(half_.x, half_.y))*(1.0 - .45*open);
        c = over(stroke(brackets(p, middle, half_, arm), 1.6*mix(.75, 1.0, unit), float3(mix(.34, .96, dark)), alpha, u.scale, dark), c);
    }
    return c*min(1.0, .45 + .55*u.strength);
}

// MARK: Sprites

struct Sprite {
    float4 position [[position]];
    float2 at;                      // -1...1 across the quad
    float4 color [[flat]];          // Encoded rgb and brightness
    float2 shape [[flat]];          // Kind and a per-sprite random
    float spin [[flat]];
};

static inline float2 corner(uint vertexID) {
    return float2((vertexID & 1) ? 1.0 : -1.0, (vertexID & 2) ? 1.0 : -1.0);
}

static inline float4 clip(float2 points, constant LightUniforms &u) {
    float2 n = points*u.scale/u.size*2.0 - 1.0;
    return float4(n.x, -n.y, 0, 1);
}

static inline Sprite hidden() {
    Sprite s;
    s.position = float4(2, 2, 0, 1);
    s.at = 0; s.color = 0; s.shape = 0; s.spin = 0;
    return s;
}

// MARK: Pixie dust

constant float dustTrace = .46;     // The wand reaches the far side here.
// PaneFocusLightScene draws 80 more for the losing pane.
constant uint dustGain = 230;

static inline float dustHead(float t) {
    float x = saturate(t/dustTrace);
    return x*(1.55 - .55*x);
}

[[host_name("focusDustVertex")]]
vertex Sprite dustVertex(uint vid [[vertex_id]], uint id [[instance_id]], constant LightUniforms &u [[buffer(0)]]) {
    bool gaining = id < dustGain;
    if ((gaining ? u.plays.y : u.plays.x) <= 0) return hidden();
    float4 rect = gaining ? u.to : u.from;
    float unit = unitFor(rect.zw);
    float4 r = float4(hash(float2(id, u.seed)), hash(float2(id, u.seed + 3.1)),
                      hash(float2(id, u.seed + 7.7)), hash(float2(id, u.seed + 13.3)));
    float around = 2.0*(rect.z + rect.w);
    float2 at, velocity;
    float birth;
    if (gaining) {
        // Two wands leave the entry point and meet on the far side.
        float reach = pow(r.x, .85), side = (id & 1) ? 1.0 : -1.0;
        birth = 0;
        for (int i = 0; i < 6; ++i) birth += dustHead(birth) < reach ? dustTrace/6.0 : 0.0;
        birth = max(birth - r.z*dustTrace/6.0, 0.0);
        OutlinePoint o = outlinePoint(outlinePosition(u.entry, rect) + side*reach*.5*around, rect);
        float2 forward = float2(-o.outward.y, o.outward.x)*side;
        at = o.at + o.outward*(r.y - .7)*7.0*unit;
        velocity = (forward*(20.0 + 60.0*r.z) + o.outward*(r.w - .72)*70.0)*unit;
    } else {
        // Spilled off the edge the focus left by.
        OutlinePoint o = outlinePoint(outlinePosition(u.exit, rect) + (r.x - .5)*min(.42*around, 520.0*unit), rect);
        birth = .13*r.z;
        at = o.at - o.outward*2.0*unit;
        velocity = (u.direction*(40.0 + 150.0*r.y) + float2(-o.outward.y, o.outward.x)*(r.w - .5)*70.0)*unit;
        velocity.y -= 40.0*unit*r.w;
    }
    float life = mix(.26, .62, r.w), age = u.time - birth;
    if (age <= 0 || age >= life) return hidden();
    float drag = .30*(1.0 - exp(-age/.30));
    at += velocity*drag + float2(0, 92.0*unit*age*age);
    at.x += 3.0*unit*sin(age*11.0 + r.x*40.0);
    float x = age/life;
    float twinkle = .62 + .38*sin(age*(17.0 + 14.0*r.z) + r.y*20.0);
    float bright = smoothstep(0.0, .10, x)*pow(1.0 - x, 1.35)*twinkle*min(u.strength, 1.4);
    float size = mix(3.0, 11.0, pow(r.z, 2.8))*mix(1.1, .7, x)*max(unit, .5);
    float dark = night(u.paper);
    float3 gold = mix(float3(.86, .58, .05), float3(1, .86, .46), dark);
    float3 color = r.y < .45 ? gold : (r.y < .82 ? u.tint.rgb : mix(u.tint.rgb, float3(1), .75*dark));
    Sprite s;
    s.at = corner(vid);
    s.position = clip(at + s.at*size, u);
    s.color = float4(color, bright);
    s.shape = float2(0, r.x);
    s.spin = (r.x - .5)*.7 + age*(r.w - .5)*2.0;
    return s;
}

[[host_name("focusDustFragment")]]
fragment float4 dust(Sprite in [[stage_in]], constant LightUniforms &u [[buffer(0)]]) {
    float2 p = rotate(in.at, in.spin);
    float r = length(p);
    float core = exp(-r*r*34.0);
    float halo = .20*exp(-r*r*6.0);
    float2 a = abs(p);
    float star = exp(-a.y*26.0)*pow(saturate(1.0 - a.x), 2.6) + exp(-a.x*26.0)*pow(saturate(1.0 - a.y), 2.6);
    float dark = night(u.paper);
    float shape = (core*1.2 + halo + .62*star)*saturate((1.0 - r)*4.0);
    float3 color = mix(in.color.rgb, float3(1), saturate(core*.9)*dark);
    return glow(color, shape*in.color.w*mix(1.25, 1.35, dark), dark);
}

[[host_name("focusTrailFragment")]]
fragment float4 trail(ScreenVertex in [[stage_in]], constant LightUniforms &u [[buffer(0)]]) {
    if (u.plays.y <= 0) return 0;
    float2 p = in.position.xy/u.scale;
    float unit = unitFor(u.to.zw), d = abs(roundedBox(p, u.to, u.radius.y) + 1.0);
    if (d > 26.0*unit) return 0;
    float dark = night(u.paper), half_ = u.to.z + u.to.w;
    float gap = (dustHead(u.time) - outlineReach(p, u.to, u.entry))*half_/unit;
    float tail = gap >= 0 ? exp(-gap/170.0) : exp(-gap*gap/40.0);
    float life = smoothstep(0.0, .03, u.time)*fadeOut(u.time, dustTrace - .06, dustTrace + .16);
    float line = exp(-d*d/(2.2*max(unit, .5)));
    float haze = .16*exp(-d/(6.0*unit));
    float head = exp(-(gap*gap)/420.0)*exp(-d*d/(34.0*unit*unit));
    float amount = ((line + haze)*tail*.85 + head*.85)*life*min(u.strength, 1.4);
    float3 color = mix(u.tint.rgb, float3(1), saturate(head + .35*tail*line)*.8*dark);
    return glow(color, amount, dark);
}

// MARK: Embers

constant float emberTrace = .34;
// PaneFocusLightScene draws 56 flakes of ash after these.
constant uint emberSparks = 120;

static inline float emberFront(float t) { float x = saturate(t/emberTrace); return x*(1.7 - .7*x); }

// Paper burning in the dark: white-gold, orange, cherry, then gone.
static inline float3 fire(float heat) {
    heat = saturate(heat);
    float3 c = mix(float3(.42, .03, .01), float3(.98, .30, .04), smoothstep(.05, .45, heat));
    c = mix(c, float3(1, .72, .22), smoothstep(.42, .78, heat));
    return mix(c, float3(1, .96, .80), smoothstep(.80, 1.0, heat));
}

[[host_name("focusEmberFragment")]]
fragment float4 embers(ScreenVertex in [[stage_in]], constant LightUniforms &u [[buffer(0)]]) {
    float2 p = in.position.xy/u.scale;
    float t = u.time, dark = night(u.paper);
    float4 c = 0;
    if (u.plays.y > 0) {
        float unit = unitFor(u.to.zw), d = roundedBox(p, u.to, u.radius.y);
        if (abs(d) < 34.0*unit) {
            float s = outlinePosition(p, u.to)/unit, reach = outlineReach(p, u.to, u.entry);
            float ragged = .05*(noise(float2(s*.05, u.seed)) - .5);
            // Seconds since the fire got here.
            float want = saturate(reach + ragged), lo = 0, hi = emberTrace;
            for (int i = 0; i < 7; ++i) { float mid = .5*(lo + hi); if (emberFront(mid) < want) lo = mid; else hi = mid; }
            float age = t - hi;
            float inside = max(-d - .5, 0.0);
            if (age > 0) {
                float heat = smoothstep(0.0, .025, age)*exp(-age/.19)*fadeOut(t, .55, .84);
                float crawl = noise(float2(s*.16, t*9.0 + u.seed));
                float glowing = heat*(.62 + .62*crawl);
                float width = (1.5 + 1.3*crawl)*max(unit, .55);
                float line = exp(-pow(max(abs(d + 1.0) - .3, 0.0)/width, 2.0));
                // Tongues lean upward and shred as they rise off the edge.
                float lick = noise(float2(s*.085, t*5.5)) *.65 + noise(float2(s*.21 + 9.0, t*11.0))*.35;
                float tall = 21.0*unit*pow(lick, 1.6)*smoothstep(0.0, .05, age)*exp(-age/.15);
                float shred = noise(float2(s*.30, inside*.22/unit - t*15.0));
                float tongue = d < 0 && tall > .3 ? pow(saturate(1.0 - inside/tall), 1.25)*smoothstep(.12, .55, shred + (1.0 - inside/tall)*.55) : 0;
                float haze = .17*heat*exp(-abs(d)/(9.0*unit));
                float hot = saturate(max(glowing*line*1.35, tongue*.86*exp(-age/.24)));
                float amount = (max(line*saturate(glowing*1.7), tongue*.90) + haze)*min(u.strength, 1.35)*fadeOut(t, .60, .90);
                c = over(glow(fire(max(hot, .30)), amount, dark*.9), c);
            }
        }
    }
    if (u.plays.x > 0) {
        float unit = unitFor(u.from.zw), d = roundedBox(p, u.from, u.radius.x);
        if (abs(d) < 22.0*unit) {
            float s = outlinePosition(p, u.from)/unit;
            float patch = noise(float2(s*.06, u.seed + 4.0)), fine = noise(float2(s*.30, u.seed + 9.0));
            // Cools unevenly: a few spots hold their glow.
            float heat = .74*smoothstep(0.0, .03, t)*exp(-t/mix(.09, .27, patch*patch))*(.65 + .5*fine);
            float line = exp(-pow(max(abs(d + 1.0) - .2, 0.0)/(1.7*max(unit, .55)), 2.0));
            c = over(glow(fire(heat), (line*saturate(heat*1.6) + .13*heat*exp(-abs(d)/(7.0*unit)))*min(u.strength, 1.35), dark*.9), c);
            float ash = line*smoothstep(.06, .22, t)*fadeOut(t, .30, .75)*(.25 + .4*fine);
            float3 gray = mix(float3(.44), float3(.58, .57, .56), dark);
            c = over(float4(gray, 1)*ash*.55, c);
        }
    }
    return c;
}

[[host_name("focusSparkVertex")]]
vertex Sprite sparkVertex(uint vid [[vertex_id]], uint id [[instance_id]], constant LightUniforms &u [[buffer(0)]]) {
    bool gaining = id < emberSparks;
    if ((gaining ? u.plays.y : u.plays.x) <= 0) return hidden();
    float4 rect = gaining ? u.to : u.from;
    float unit = unitFor(rect.zw), dark = night(u.paper);
    float4 r = float4(hash(float2(id, u.seed + 1.0)), hash(float2(id, u.seed + 4.1)),
                      hash(float2(id, u.seed + 8.7)), hash(float2(id, u.seed + 15.3)));
    float around = 2.0*(rect.z + rect.w), t = u.time;
    Sprite s;
    s.at = corner(vid);
    if (gaining) {
        float birth = .02 + emberTrace*r.x*r.x*.75 + .16*r.z, age = t - birth, life = mix(.22, .60, r.w);
        if (age <= 0 || age >= life) return hidden();
        OutlinePoint o = outlinePoint(outlinePosition(u.entry, rect) + ((id & 1) ? .5 : -.5)*around*r.x, rect);
        float x = age/life;
        float2 at = o.at - o.outward*2.0*unit;
        at += -o.outward*(12.0 + 34.0*r.y)*unit*(1.0 - exp(-age/.22));
        at += float2(sin(age*9.0 + r.y*30.0)*7.0*x + (r.z - .5)*24.0*age, -(46.0 + 105.0*r.w)*age)*unit;
        float heat = saturate(1.05 - .85*x);
        float size = mix(1.4, 3.3, r.z)*mix(1.0, .55, x)*max(unit, .55)*2.2;
        s.position = clip(at + s.at*size, u);
        s.color = float4(fire(heat), smoothstep(0.0, .06, x)*pow(1.0 - x, .8)*min(u.strength, 1.4));
        s.shape = float2(1, r.x);
        s.spin = 0;
    } else {
        // Flakes of ash let go of the cooling edge and tumble.
        float birth = .10 + .22*r.z, age = t - birth, life = mix(.35, .62, r.w);
        if (age <= 0 || age >= life) return hidden();
        OutlinePoint o = outlinePoint(around*r.x, rect);
        float x = age/life;
        float2 at = o.at - o.outward*(2.0 + 5.0*r.y)*unit;
        at += float2(sin(age*8.0 + r.x*30.0)*6.0, (20.0 + 46.0*r.y)*age + 34.0*age*age)*unit;
        float size = mix(1.3, 3.1, r.w)*max(unit, .55);
        float2 flake = s.at*float2(1.0, .35 + .65*abs(cos(age*9.0 + r.y*9.0)));
        s.position = clip(at + rotate(flake*size, r.x*6.0 + age*4.0), u);
        s.color = float4(mix(float3(.36), float3(.70, .69, .67), dark)*mix(.8, 1.1, r.z),
                         smoothstep(0.0, .12, x)*(1.0 - x)*.72*min(u.strength, 1.4));
        s.shape = float2(2, r.x);
        s.spin = 0;
    }
    return s;
}

[[host_name("focusSparkFragment")]]
fragment float4 spark(Sprite in [[stage_in]], constant LightUniforms &u [[buffer(0)]]) {
    float r = length(in.at), dark = night(u.paper);
    if (in.shape.x > 1.5) {
        float a = in.color.w*(1.0 - smoothstep(.6, 1.0, max(abs(in.at.x), abs(in.at.y))));
        return float4(in.color.rgb*a, a);
    }
    float shape = exp(-r*r*15.0)*1.15 + .22*exp(-r*r*4.0)*saturate((1.0 - r)*4.0);
    return glow(mix(in.color.rgb, float3(1, .95, .8), .5*exp(-r*r*40.0)*dark), shape*in.color.w, dark*.9);
}

// MARK: Doze

constant float snoozeLife = .78;

[[host_name("focusSnoozeVertex")]]
vertex Sprite snoozeVertex(uint vid [[vertex_id]], uint id [[instance_id]], constant LightUniforms &u [[buffer(0)]]) {
    float age = u.time - .12 - .19*float(id);
    if (u.plays.x <= 0 || age <= 0 || age >= snoozeLife) return hidden();
    float unit = unitFor(u.from.zw), x = age/snoozeLife;
    float ease = x*(1.25 - .25*x);
    // They drift up from the pane's sleepy corner, away from its text.
    float2 home = u.from.xy + float2(u.from.z - 74.0*unit, min(136.0*unit, .72*u.from.w));
    float2 at = home + float2(30.0*ease + 6.0*sin(age*6.5), -104.0*ease)*unit;
    float pop = smoothstep(0.0, .16, x)*(1.0 + .25*bump(x, .04, .30));
    float size = (7.0 + 5.5*x)*unit*pop;
    Sprite s;
    s.at = corner(vid)*1.5;
    s.position = clip(at + rotate(s.at*size, .20*sin(age*5.2 + float(id)*1.4) - .12), u);
    s.color = float4(mix(u.tint.rgb, float3(1), .38*night(u.paper)), smoothstep(0.0, .10, x)*fadeOut(x, .52, 1.0)*min(.55 + .45*u.strength, 1.2));
    s.shape = float2(size, 0);
    s.spin = 0;
    return s;
}

static inline float segment(float2 p, float2 a, float2 b) {
    float2 ab = b - a, ap = p - a;
    return length(ap - ab*saturate(dot(ap, ab)/dot(ab, ab)));
}

[[host_name("focusSnoozeFragment")]]
fragment float4 snooze(Sprite in [[stage_in]], constant LightUniforms &u [[buffer(0)]]) {
    float2 p = in.at;
    float d = min(segment(p, float2(-.62, -.72), float2(.62, -.72)),
                  min(segment(p, float2(.62, -.72), float2(-.62, .72)), segment(p, float2(-.62, .72), float2(.62, .72))));
    float aa = .75/max(in.shape.x*u.scale, 1.0);
    float letter = 1.0 - smoothstep(.17 - aa, .17 + aa, d);
    float halo = .32*(1.0 - smoothstep(.15, .62, d));
    float a = in.color.w;
    return over(float4(in.color.rgb, 1)*letter*a*.94, float4(0, 0, 0, halo*a*mix(.18, 1.0, night(u.paper))));
}
}
