#include "PaneFocusShared.h"

// Effects that redraw a terminal from its live frame. Each one starts and ends
// at the untouched picture, so swapping it for the real layer never shows.
namespace pane_focus {
constexpr sampler picture(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

static inline float3 encoded(float3 c, float extended) {
    return extended > 0 ? sign(c)*pow(abs(c), 1.0/2.2) : c;
}
static inline float4 finish(float4 c, float extended) {
    return extended > 0 ? float4(sign(c.rgb)*pow(abs(c.rgb), 2.2), c.a) : c;
}

struct Film {
    texture2d<float> source;
    float2 size;        // Points
    float extended;

    float4 at(float2 p, float lod = 0) const {
        float4 c = source.sample(picture, p/size, level(lod));
        return float4(encoded(c.rgb, extended), c.a);
    }
};

// Lays a color over a premultiplied, possibly translucent, picture.
static inline float4 paint(float4 c, float3 color, float amount) {
    amount = saturate(amount);
    return float4(mix(c.rgb, color, amount), c.a + (1.0 - c.a)*amount);
}

// A brightened pane outshines its theme, so read its background off the padding.
static inline float4 paperOf(Film film, constant PictureUniforms &u) {
    return u.extended > 0 ? float4(film.at(float2(1.5)).rgb, u.paper.w) : u.paper;
}

// How much of a pixel is text rather than background.
static inline float inkOf(float4 c, float4 paper) {
    float3 d = abs(c.rgb - paper.rgb*c.a);
    return saturate(max(d.r, max(d.g, d.b))*1.6);
}

// Where a wave starts, which way it runs, and how far p is along it.
struct Travel { float2 along; float distance; };

static inline Travel travel(float2 p, constant PictureUniforms &u) {
    if (u.touched > 0) {
        float2 d = p - u.origin;
        float r = length(d);
        return { r > .01 ? d/r : float2(0), r };
    }
    float2 along = u.gaining > 0 ? u.direction : -u.direction;
    return { along, max(dot(p - u.origin, along), 0.0) };
}

// MARK: Rack focus

// Bokeh from a disc of taps: text swells into bright-rimmed discs, with the
// color fringe a fast lens leaves on either side of focus.
static float4 defocused(Film film, float2 p, float radius, float scale, float fringe, float4 paper) {
    constexpr int taps = 56;
    float px = radius*scale;
    float lod = max(0.0, log2(max(px*.30, 1.0)));
    float3 sum = 0, weights = 0;
    float alpha = 0, alphaWeight = 0;
    for (int i = 0; i < taps; ++i) {
        float r = sqrt((float(i) + .5)/float(taps)), a = float(i)*2.39996323;
        float4 s = film.at(p + radius*r*float2(cos(a), sin(a)), lod);
        float ink = inkOf(s, paper);
        float w = mix(.72, 1.35, r*r)*(1.0 + 2.6*ink*ink);
        float3 cw = w*(1.0 + fringe*(r - .62)*float3(1, 0, -1));
        sum += pow(max(s.rgb, 0.0), 2.2)*cw;
        weights += cw;
        alpha += s.a*w;
        alphaWeight += w;
    }
    return float4(pow(sum/weights, 1.0/2.2), alpha/alphaWeight);
}

struct Focus { float2 at; float radius, side; };

static Focus focusAt(float2 p, float2 size, constant PictureUniforms &u) {
    float unit = unitFor(size), t = u.time;
    float pull, side = 1, reach;
    if (u.gaining > 0) {
        // The ring turns fast, sails a hair past the subject, and comes back.
        pull = t < .03 ? smoothstep(0.0, .03, t) : exp(-(t - .03)/.032);
        float past = .062*bump(t, .13, .40);
        side = pull > past ? 1 : -1;
        pull = max(pull, past);
        reach = 10.0;
    } else {
        float x = saturate(t/.42);
        pull = pow(max(sin(pi*pow(x, .55)), 0.0), 2.0);
        reach = 3.7;
    }
    // A lens breathes: focusing closer crops the frame slightly.
    float2 middle = size*.5;
    float2 q = middle + (p - middle)/(1.0 + .016*pull*max(side, 0.0));
    return { q, reach*u.strength*unit*pull, side };
}

// The wide blur has no fine detail, so it is drawn at half size.
[[host_name("focusRackBlurFragment")]]
fragment float4 rackBlur(ScreenVertex in [[stage_in]], constant PictureUniforms &u [[buffer(0)]],
                         texture2d<float> source [[texture(0)]]) {
    float2 size = u.size/u.scale;
    Focus f = focusAt(in.uv*size, size, u);
    if (f.radius*u.scale < .25) return 0;
    Film film { source, size, u.extended };
    return defocused(film, f.at, f.radius, u.scale, .55*f.side, paperOf(film, u));
}

[[host_name("focusRackFragment")]]
fragment float4 rack(ScreenVertex in [[stage_in]], constant PictureUniforms &u [[buffer(0)]],
                     texture2d<float> source [[texture(0)]], texture2d<float> blur [[texture(1)]]) {
    float2 size = u.size/u.scale;
    Focus f = focusAt(in.position.xy/u.scale, size, u);
    Film film { source, size, u.extended };
    float4 sharp = film.at(f.at);
    float blurred = smoothstep(.25, 1.7, f.radius*u.scale);
    if (blurred <= 0) return finish(sharp, u.extended);
    return finish(mix(sharp, blur.sample(picture, in.uv, level(0)), blurred), u.extended);
}

// MARK: Jelly

static float2 jellyShift(float2 p, constant PictureUniforms &u, float unit, float extent) {
    Travel w = travel(p, u);
    float speed = max(1100.0*unit, extent/.15);
    float since = u.time - w.distance/speed;
    if (since <= 0) return 0;
    float reach = (u.gaining > 0 ? 13.0 : 6.5)*u.strength*unit/(1.0 + w.distance/(700.0*unit));
    if (u.touched > 0) reach *= smoothstep(0.0, 30.0*unit, w.distance);
    reach *= fadeOut(u.time, .32, .45)*smoothstep(0.0, .012, since);
    float2 across = float2(-w.along.y, w.along.x);
    float push = exp(-since/.10)*sin(2.0*pi*6.6*since);
    // Around a finger the sway is a twist: anything that varied with the angle would draw spokes.
    float bend = u.touched > 0 ? .8*exp(-w.distance/(190.0*unit)) : sin(dot(p, across)/(74.0*unit) + u.seed);
    float sway = .60*exp(-since/.12)*sin(2.0*pi*5.1*since)*bend;
    return reach*(w.along*push + across*sway);
}

[[host_name("focusJellyFragment")]]
fragment float4 jelly(ScreenVertex in [[stage_in]], constant PictureUniforms &u [[buffer(0)]],
                      texture2d<float> source [[texture(0)]]) {
    float2 size = u.size/u.scale, p = in.position.xy/u.scale;
    float unit = unitFor(size), extent = max(size.x, size.y);
    Film film { source, size, u.extended };
    float2 d = jellyShift(p, u, unit, extent);
    float e = 3.0*unit;
    float2 dx = jellyShift(p + float2(e, 0), u, unit, extent), dy = jellyShift(p + float2(0, e), u, unit, extent);
    float4 c = film.at(p - d);
    // The gel bunches up where neighbors move together, and its wet surface
    // tilts there: shade the slope and let the crests catch the light.
    float squeeze = ((dx.x - d.x) + (dy.y - d.y))/e;
    float2 slope = float2(length(dx) - length(d), length(dy) - length(d))/e;
    float shade = dot(slope, normalize(float2(-.5, -.86)));
    float dark = night(u.paper);
    float gloss = smoothstep(.10, .55, shade)*.20 + saturate(-squeeze*2.2)*.12;
    c = paint(c, mix(u.tint.rgb, float3(1), .55*dark), gloss*mix(.8, 1.0, dark));
    c = paint(c, float3(0), saturate(-shade)*mix(.20, .34, dark)*.6);
    return finish(c, u.extended);
}

// MARK: Foil

[[host_name("focusFoilFragment")]]
fragment float4 foil(ScreenVertex in [[stage_in]], constant PictureUniforms &u [[buffer(0)]],
                     texture2d<float> source [[texture(0)]]) {
    float2 size = u.size/u.scale, p = in.position.xy/u.scale;
    float unit = unitFor(size), dark = night(u.paper), t = u.time;
    Film film { source, size, u.extended };
    float4 c = film.at(p);
    // The band leans, so it reads as light sliding over a sheet.
    float2 along = leaning(u.direction, size);
    float span = abs(size.x*along.x) + abs(size.y*along.y);
    float x = dot(p - size*.5, along) + .5*span;
    float width = clamp(.20*span, 60.0*unit, 190.0*unit);
    float run = saturate(t/.42);
    run = u.gaining > 0 ? run*(1.6 - .6*run) : run*run*(3.0 - 2.0*run);
    float head = mix(-1.3*width, span + 1.5*width, run);
    float behind = (head - x)/width;
    float band = smoothstep(-.55, .10, behind)*(1.0 - smoothstep(.10, 1.55, behind));
    float crest = exp(-pow((behind - .02)/.15, 2.0));

    // An embossed guilloche breaks the light into diffraction colors.
    float2 e = p/unit;
    float wave = 2.4*sin(e.x*.055 + 1.7*sin(e.y*.023)) + 2.4*sin(e.y*.061 + 1.3*sin(e.x*.019));
    float groove = .5 + .5*cos((e.x*.62 + e.y*.78)*1.55 + wave);
    float grain = noise(e*1.35 + u.seed);
    float3 color = spectrum(behind*.95 + wave*.045 + .12*groove + .07*grain + .1);
    color = mix(color, u.tint.rgb, .14);
    color = dark > .5 ? mix(color, float3(1), .22) : color*.86;

    float ink = inkOf(c, paperOf(film, u));
    float level = u.strength*(u.gaining > 0 ? 1.0 : .42)*fadeOut(t, .40, .45);
    float sheet = band*(.12 + .12*groove + .06*grain) + crest*.17;
    float glyph = band*.72 + crest*.28;
    c = paint(c, color, level*mix(sheet*mix(.85, 1.0, dark), glyph, ink));
    // Text throws the crest back white-hot on a dark pane.
    c = paint(c, mix(color, float3(1), .8*dark), level*crest*ink*.55);
    return finish(c, u.extended);
}

// MARK: Ripple

static float rippleHeight(float distance, constant PictureUniforms &u, float unit) {
    float wavelength = 46.0*unit, speed = (u.gaining > 0 ? 1080.0 : 620.0)*unit;
    float x = (distance - speed*u.time)/wavelength;
    float packet = cos(2.0*pi*x)*exp(-pow((x + .55)/.95, 2.0));
    float life = smoothstep(0.0, .035, u.time)*exp(-u.time/.30)*fadeOut(u.time, .32, .45);
    return packet*life/(1.0 + distance/(330.0*unit));
}

[[host_name("focusRippleFragment")]]
fragment float4 ripple(ScreenVertex in [[stage_in]], constant PictureUniforms &u [[buffer(0)]],
                       texture2d<float> source [[texture(0)]]) {
    float2 size = u.size/u.scale, p = in.position.xy/u.scale;
    float unit = unitFor(size), dark = night(u.paper);
    Film film { source, size, u.extended };
    float2 d = p - u.origin;
    float r = length(d);
    float2 radial = r > .01 ? d/r : float2(0);
    float level = u.strength*(u.gaining > 0 ? 1.0 : .5);
    float e = 2.0*unit;
    float h = rippleHeight(r, u, unit), above = rippleHeight(r + e, u, unit), below = rippleHeight(max(r - e, 0.0), u, unit);
    float slope = (above - below)*(.5*46.0*unit/e)/(2.0*pi);
    float curve = (above - 2.0*h + below)*pow(46.0*unit/(2.0*pi*e), 2.0);
    // Refraction follows the slope and splits the colors by a hair.
    float2 bend = radial*slope*8.5*unit*level*smoothstep(0.0, 10.0*unit, r);
    float4 c = film.at(p + bend);
    c.r = film.at(p + bend*1.12).r;
    c.b = film.at(p + bend*.88).b;
    // Crests focus light into a caustic, troughs spread it, and the slope
    // facing the window glints.
    float facing = slope*dot(radial, normalize(float2(-.45, -.89)));
    float caustic = saturate(-curve)*.10 + pow(saturate(facing*2.2), 2.0)*.34;
    c = paint(c, mix(u.tint.rgb, float3(1), mix(.25, .72, dark)), caustic*level*mix(.9, 1.0, dark));
    c = paint(c, float3(0), (saturate(-facing)*.30 + saturate(curve)*.08)*level*mix(.5, 1.0, dark));
    return finish(c, u.extended);
}

// MARK: Degauss

[[host_name("focusDegaussFragment")]]
fragment float4 degauss(ScreenVertex in [[stage_in]], constant PictureUniforms &u [[buffer(0)]],
                        texture2d<float> source [[texture(0)]]) {
    float2 size = u.size/u.scale, p = in.position.xy/u.scale;
    float unit = unitFor(size), t = u.time;
    Film film { source, size, u.extended };
    float2 m = (p - size*.5)/unit;
    float field, shake, drift;
    if (u.gaining > 0) {
        // The coil's current rings down over a few cycles, then lets go.
        field = smoothstep(0.0, .018, t)*exp(-t/.115)*fadeOut(t, .27, .40);
        shake = field;
        drift = t*38.0;
    } else {
        field = .30*bump(t, 0.0, .42);
        shake = 0;
        drift = t*9.0;
    }
    field *= u.strength;
    shake *= u.strength;
    // The field bends the beam most near the edges, where the shadow mask is weakest.
    float edge = .55 + .45*saturate(length(m)/(.5*length(size)/unit));
    float2 bend = float2(sin(m.y*.021 + t*88.0) + .55*sin(m.y*.052 - t*63.0),
                         .55*sin(m.x*.017 - t*79.0) + .30*sin(m.x*.043 + t*57.0));
    float2 q = p + bend*4.6*unit*shake*edge;
    q = size*.5 + (q - size*.5)*(1.0 + .014*shake*cos(t*44.0));
    // The three guns stop landing together.
    float2 split = rotate(float2(4.2*unit*field*edge, 0), drift*.35 + m.y*.004);
    float4 c = film.at(q);
    float4 red = film.at(q + split), blue = film.at(q - split);
    c = float4(red.r, c.g, blue.b, max(c.a, max(red.a, blue.a)));
    // Purity error: rainbow blotches. Only the hue swims; the brightness holds,
    // so nothing on screen flashes.
    float swirl = noise(m*.0062 + float2(t*1.6, u.seed)) + .5*noise(m*.013 - float2(u.seed, t*2.2));
    float3 hue = spectrum(swirl*1.9 + length(m)*.0016 - drift*.018);
    hue -= luma(hue);
    float body = luma(c.rgb);
    float3 stained = c.rgb + hue*field*edge*mix(.42, .34, body)*max(c.a, .35);
    stained += luma(c.rgb) - luma(max(stained, 0.0));
    c.rgb = mix(c.rgb, max(stained, 0.0), saturate(field*20.0));
    return finish(c, u.extended);
}

// MARK: Fogged glass

struct Fog { float amount, water; };

static Fog fogAt(float2 p, float2 size, float unit, constant PictureUniforms &u) {
    float t = u.time;
    float2 e = p/unit;
    float cloud = fbm(e*.018 + u.seed);
    if (u.gaining <= 0) {
        // A breath blooms out of the corners and evaporates back into them.
        float2 corner = min(p, size - p)/(.62*min(size.x, size.y));
        float far = length(corner) + .55*(cloud - .5);
        float breath = smoothstep(0.0, .15, t)*fadeOut(t, .17, .44);
        return { smoothstep(1.02, .12, far/(.35 + .75*breath))*breath, 0 };
    }
    float2 along = u.direction, across = float2(-along.y, along.x);
    float span = abs(size.x*along.x) + abs(size.y*along.y);
    float breadth = abs(size.x*across.x) + abs(size.y*across.y);
    float x = dot(p - size*.5, along)/span + .5, y = dot(p - size*.5, across)/breadth;
    // A sleeve drags one broad arc across the pane.
    float weave = noise(float2(y*breadth/(9.0*unit), u.seed)), fiber = noise(float2(y*breadth/(2.6*unit), u.seed + 7.0));
    float place = x + .42*y*y + .035*(weave - .5) + .016*(fiber - .5);
    float stroke = saturate((t - .022)/.150);
    float front = mix(-.10, 1.24, stroke*stroke*(2.2 - 1.2*stroke));
    float wiped = smoothstep(.035, -.035, place - front);
    // When the sleeve passed here, for the streaks it leaves to dry.
    float dry = exp(-max(front - place, 0.0)/.42)*fadeOut(t, .20, .42);
    float streak = smoothstep(.50, .88, weave*.55 + fiber*.55)*dry;
    float mist = smoothstep(0.0, .022, t)*(.80 + .32*(cloud - .5));
    float bead = exp(-pow((place - front - .012)/.020, 2.0))*(.45 + .75*fiber)*step(.001, stroke)*fadeOut(t, .14, .22);
    return { saturate(mix(mist*fadeOut(t, .14, .30), .30*streak, wiped)), saturate(bead + .22*streak*wiped) };
}

[[host_name("focusFogFragment")]]
fragment float4 fogged(ScreenVertex in [[stage_in]], constant PictureUniforms &u [[buffer(0)]],
                       texture2d<float> source [[texture(0)]]) {
    float2 size = u.size/u.scale, p = in.position.xy/u.scale;
    float unit = unitFor(size), dark = night(u.paper);
    Film film { source, size, u.extended };
    float weight = min(u.strength, 1.25);
    Fog fog = fogAt(p, size, unit, u);
    float amount = saturate(fog.amount*weight);
    if (amount + fog.water < .002) return finish(film.at(p), u.extended);
    // Fine condensation scatters what is behind it; beads bend it.
    float3 grain = slopedNoise(p*.85/unit + u.seed);
    float3 drops = slopedNoise(p*.23/unit - u.seed);
    float2 bend = (grain.yz*1.1*amount + drops.yz*5.5*fog.water)*unit;
    float radius = 3.8*unit*amount;
    float4 c = film.at(p + bend);
    if (radius*u.scale > .5) {
        float4 soft = 0;
        float lod = log2(max(radius*u.scale*.42, 1.0));
        for (int i = 0; i < 12; ++i) {
            float r = sqrt((float(i) + .5)/12.0), a = float(i)*2.39996323 + 6.0*grain.x;
            soft += film.at(p + bend + radius*r*float2(cos(a), sin(a)), lod);
        }
        c = mix(c, soft/12.0, smoothstep(.5, 1.6, radius*u.scale));
    }
    float3 mist = dark > .5 ? mix(u.paper.rgb, float3(.80, .85, .90), .34) : mix(u.paper.rgb, float3(.70, .76, .82), .52);
    c = paint(c, mist, amount*(.50 + .16*(grain.x - .5)));
    float lit = saturate(dot(drops.yz, float2(-.45, -.89))*.8 + .25);
    c = paint(c, mix(mist, float3(1), .65), fog.water*lit*.42);
    c = paint(c, float3(0), fog.water*saturate(-dot(drops.yz, float2(-.45, -.89)))*.22);
    return finish(c, u.extended);
}

// MARK: Doze

[[host_name("focusDozeFragment")]]
fragment float4 doze(ScreenVertex in [[stage_in]], constant PictureUniforms &u [[buffer(0)]],
                     texture2d<float> source [[texture(0)]]) {
    float2 size = u.size/u.scale, p = in.position.xy/u.scale;
    float unit = unitFor(size), t = u.time, level = u.strength*unit;
    Film film { source, size, u.extended };
    float2 q = p;
    if (u.gaining > 0) {
        // Wakes with a hop, stretched on the way up and squashed on landing.
        float hop = exp(-t/.10)*sin(2.0*pi*4.4*t)*smoothstep(0.0, .02, t)*fadeOut(t, .34, .45);
        q.y = size.y + (p.y - size.y)/(1.0 + .010*hop*u.strength) + 7.0*level*hop;
    } else {
        // The head sinks, catches itself, and settles.
        float sink = smoothstep(0.0, .21, t)*(1.0 - smoothstep(.21, .29, t)) - .22*bump(t, .25, .43);
        float2 pivot = float2(size.x*.5, size.y*1.35);
        q = pivot + rotate(p - pivot, .0042*sink*u.strength*(fract(u.seed) < .5 ? 1.0 : -1.0));
        q.y -= 6.0*level*sink;
    }
    return finish(film.at(q), u.extended);
}
}
