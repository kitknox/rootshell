#include "PaneFocusShared.h"

// Real smoke is carried, not faded: each pixel is traced back along an
// analytic wind with curling eddies to where its smoke set out from.
namespace pane_focus {

static inline float2 eddies(float2 p, float t, float unit) {
    float2 a = p/(104.0*unit), b = p/(43.0*unit), c = p/(19.0*unit);
    float2 large = slopedNoise(a + float2(.31, -.55)*t).yz;
    float2 middle = slopedNoise(b + float2(-.90, -.70)*t + 11.0).yz;
    float2 small = slopedNoise(c + float2(1.1, -1.6)*t + 23.0).yz;
    float2 slope = large*78.0 + middle*52.0 + small*17.0;
    return float2(slope.y, -slope.x)*unit;
}

// Thin sheets seen edge-on: bright creases with almost nothing between them.
static inline float wisps(float2 p, float unit, float seed) {
    float a = noise(p/(44.0*unit) + seed), b = noise(p/(23.0*unit) - seed), c = noise(p/(10.5*unit) + 2.0*seed);
    float crease = pow(saturate(1.0 - 3.4*abs(a - .5)), 2.0)*.62 + pow(saturate(1.0 - 3.0*abs(b - .5)), 2.4)*.46;
    return crease*(.62 + .76*c) + .10*smoothstep(.35, .8, a);
}

// The old pane lets go of its focus: smoke curls off the outline, most of all
// off the side facing the new pane, and rides across.
static float exhaled(float2 p, constant LightUniforms &u, float unit) {
    float t = u.time;
    if (t <= 0) return 0;
    // Nothing drifts farther than this from the pane it left.
    if (roundedBox(p, u.from, u.radius.x) > 170.0*unit) return 0;
    constexpr int steps = 7;
    float dt = t/float(steps);
    float2 x = p;
    for (int i = 0; i < steps; ++i) {
        float s = t - (float(i) + .5)*dt;
        float2 wind = u.direction*260.0*unit*exp(-s/.40) + float2(0, -58.0*unit*s);
        x -= (wind + eddies(x, s, unit)*1.5*smoothstep(0.0, .22, s))*dt;
    }
    float d = roundedBox(x, u.from, u.radius.x);
    float spread = (4.0 + 17.0*t)*unit;
    float skin = exp(-pow((d + 2.0*unit)/spread, 2.0));
    float2 middle = u.from.xy + .5*u.from.zw;
    float facing = dot(x - middle, u.direction)/max(.5*dot(u.from.zw, abs(u.direction)), 1.0);
    float side = mix(.10, 1.0, smoothstep(.35, 1.0, facing));
    float puff = .45 + .9*smoothstep(.25, .75, noise(x/(88.0*unit) + u.seed + 5.0));
    return skin*side*puff*wisps(x, unit, u.seed)*smoothstep(0.0, .11, t)*fadeOut(t, .22, .98)*2.0;
}

// The new pane breathes it in: wisps close on the outline and vanish there.
static float inhaled(float2 p, constant LightUniforms &u, float unit) {
    float t = u.time - .04;
    if (t <= 0) return 0;
    if (abs(roundedBox(p, u.to, u.radius.y)) > 66.0*unit) return 0;
    float draw = smoothstep(.02, .74, t);
    float2 x = p;
    for (int i = 0; i < 4; ++i) x -= eddies(x, t + 3.0, unit)*(.20*(1.0 - .75*draw))/4.0;
    float away = abs(roundedBox(x, u.to, u.radius.y) + 2.0*unit);
    float center = 25.0*unit*(1.0 - draw), width = mix(15.0, 2.6, draw)*unit;
    float ring = exp(-pow((away - center)/width, 2.0));
    float near = 1.0 - .66*outlineReach(p, u.to, u.entry);
    // Pulled into threads on its way in.
    float2 threaded = float2(outlinePosition(x, u.to), away*mix(1.0, .30, draw) + 90.0*unit*draw);
    float body = mix(wisps(x, unit, u.seed + 3.0), wisps(threaded, unit, u.seed + 5.0), .6*draw);
    return ring*near*body*smoothstep(0.0, .13, t)*fadeOut(t, .34, .80)*1.5;
}

[[host_name("focusSmokeFragment")]]
fragment float4 smoke(ScreenVertex in [[stage_in]], constant LightUniforms &u [[buffer(0)]]) {
    float2 p = in.position.xy/u.scale;
    float unit = unitFor(min(u.from.zw, u.to.zw)), dark = night(u.paper);
    float2 toLight = normalize(float2(-.45, -.89))*3.5*unit;
    float density = 0, shadow = 0;
    if (u.plays.x > 0) density += exhaled(p, u, unit);
    if (u.plays.y > 0) density += inhaled(p, u, unit);
    if (density < .004) return 0;
    if (u.plays.x > 0) shadow += exhaled(p + toLight, u, unit);
    if (u.plays.y > 0) shadow += inhaled(p + toLight, u, unit);
    // Thinner toward the light means this side is lit.
    float shade = saturate(.62 + (density - shadow)*2.0);
    float3 color = mix(mix(float3(.44, .47, .52), float3(.66, .69, .73), shade),
                       mix(float3(.46, .49, .56), float3(.94, .96, .99), shade), dark);
    color = mix(color, u.tint.rgb, .15);
    float alpha = (1.0 - exp(-density*1.15*u.strength))*mix(.54, .50, dark);
    alpha = saturate(alpha + (hash(in.position.xy + u.time) - .5)/255.0*step(.004, alpha));
    return float4(color*alpha, alpha);
}
}
