#include "TabCloseShaderCommon.h"

namespace tab_close {
// The tab powers off like a picture tube. The vertical deflection dies first
// and squeezes the raster into one white-hot scanline; the horizontal sweep
// then snaps it to a phosphor dot that blooms and fades over the revealed tab.
// Radiance is sRGB-encoded and unbounded: above 1 is extended-range light that
// the resolve rolls off into the display's EDR headroom.

constant float3 phosphor = float3(.80, .89, 1.0);
constant float3 lumaWeights = float3(.2126, .7152, .0722);

struct Tube {
    float t, beam, ramp, squash, heat, sweep, hot, spot, since;
    float2 extent;    // Lit raster half extent, in px.
};

static inline float max3(float3 v) { return max(v.r, max(v.g, v.b)); }

// Rises to 1 at `peak` seconds in, then decays: a kick, not a step.
static inline float kick(float s, float peak) {
    return s > 0 ? (s/peak)*exp(1.0 - s/peak) : 0;
}

static Tube tube(float4 u) {
    Tube k;
    float t = u.z;
    k.t = t;
    // One phosphor line, in px, sized so a small preview still reads.
    k.beam = clamp(min(u.x, u.y)*.0062, 2.4, 9.0);
    // The tube look arrives with the power cut, faster than the eye follows.
    k.ramp = smoothstep(0.0, .07, t);
    float x = saturate((t - crtSquashStart)/(crtSquashEnd - crtSquashStart));
    // The deflection decays like a discharge: each halving of the raster takes
    // about as long as the last, so the final squeeze has frames to heat up.
    float lineScale = k.beam/u.y;
    k.squash = 1.0 - exp(log(lineScale)*pow(x, 2.2));
    k.sweep = saturate((t - crtSweepStart)/(crtDot - crtSweepStart));
    float collapse = k.sweep*k.sweep*k.sweep;
    float line = .5*k.beam;
    // The yoke kicks back as the raster bottoms out: the line flares, then settles.
    float flare = 1.0 + .65*kick(t - crtSquashEnd, .018);
    k.since = t - crtDot;
    float spot = line*(k.since > 0 ? 1.0 + .45*exp(-k.since/.06) - .35*saturate(k.since/.35) : 1.0);
    k.extent = float2(max((1.0 - .05*k.squash)*(1.0 - collapse)*u.x*.5, spot),
                    max((1.0 - k.squash)*u.y*.5, (k.since > 0 ? spot : line*flare)));
    // Keyed to the band in beam widths, so the glow-up spans frames at any pane size.
    k.heat = 1.0 - smoothstep(1.2*line, 16.0*line, k.extent.y);
    // The line gets brighter as its energy concentrates; the snap flashes past that.
    k.hot = mix(2.3, 4.0, collapse)*(1.0 + .05*(noise(float2(t*140.0, u.w)) - .5)*2.0);
    k.spot = k.since < 0 ? 0 :
        (5.5*exp(-k.since/.045) + 1.7*exp(-k.since/.20))*(1.0 - smoothstep(crtDuration - .20, crtDuration, t));
    return k;
}

static inline float roundedBox(float2 p, float2 extent, float r) {
    float2 q = abs(p) - extent + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

[[host_name("closeCRTFragment")]]
fragment float4 crt(ScreenVertex in [[stage_in]], constant float4 &u [[buffer(0)]],
                    texture2d<float> source [[texture(0)]]) {
    constexpr sampler raster(coord::normalized, address::clamp_to_edge, filter::linear,
                             mip_filter::linear, max_anisotropy(16));
    Tube k = tube(u);
    float t = k.t, minDim = min(u.x, u.y);
    float2 p = (in.uv - .5)*u.xy;
    float3 theme = source.sample(film, float2(.5), level(16)).rgb;
    float luma = dot(theme, lumaWeights);

    // The line bounces on the dying vertical drive before it holds.
    float settle = t - crtSquashEnd;
    if (settle > 0) p.y -= k.beam*.32*sin(settle*62.0)*exp(-settle/.05)*(1.0 - k.sweep);
    // Sync loss: rows tear sideways for a few frames as the supply sags.
    float tear = smoothstep(0.0, .02, t)*(1.0 - smoothstep(.07, .16, t));
    float band = floor(p.y/(k.beam*2.2));
    float shear = noise(float2(band*.37, t*48.0 + u.w)) - .5;
    shear += .6*step(.93, hash(float2(band, floor(t*60.0) + u.w)))*(hash(float2(band, u.w)) - .5);
    p.x += tear*k.beam*2.4*shear;

    // Corners round off like a faceplate once the tube look is in.
    float corner = min(min(k.extent.x, k.extent.y), .03*minDim*k.ramp);
    float soft = mix(.5, clamp(min(k.extent.x, k.extent.y)*.35, .75, .5*k.beam), k.ramp);
    // Misconvergence: as the yoke loses power the guns stop landing together,
    // so red rides above the green and blue sinks below it.
    float converge = k.beam*.5*smoothstep(.15, .9, k.squash)*(1.0 - k.sweep);

    float2 span = 2.0*k.extent;
    float2 gx = float2(min(1.0, 1.0/span.x), 0), gy = float2(0, min(1.0, 1.0/span.y));
    float barrel = .045*k.ramp*(1.0 - k.heat);
    float compress = span.y/u.y;
    // Scanlines belong to the raster, so they squeeze with it and melt into
    // the line before they can alias. The aperture grille is on the glass.
    float period = max(2.0, .55*k.beam);
    float scanDepth = .26*k.ramp*saturate((period*compress - 1.3)/1.7);
    float grillePitch = max(3.0, .6*k.beam);
    float gridDepth = .11*k.ramp*(1.0 - k.heat);
    float surge = kick(t, .035);
    float gain = pow(u.y/span.y, .40);

    float3 rgb = 0, cover = 0;
    float3 content = 0;
    for (int c = 0; c < 3; ++c) {
        float2 pc = p + float2(0, float(c - 1)*converge);
        float d = roundedBox(pc, k.extent, corner);
        cover[c] = 1.0 - smoothstep(-soft, soft, d);
        float2 uvc = pc/span;
        uvc *= 1.0 + barrel*dot(uvc*2.0, uvc*2.0);
        float3 s = source.sample(raster, uvc + .5, gradient2d(gx, gy)).rgb;
        if (c == 1) content = s;
        float scan = 1.0 - scanDepth*(.5 - .5*cos(2.0*pi*(uvc.y + .5)*u.y/period));
        float grille = 1.0 - gridDepth*(.5 - .5*cos(2.0*pi*(in.uv.x*u.x/grillePitch - float(c)/3.0)));
        float vignette = 1.0 - .22*k.ramp*pow(saturate(length(uvc*2.0)/1.414), 3.0);
        // The high-voltage surge overdrives the picture and lifts its blacks.
        float lit = s[c]*(1.0 + .20*surge) + .07*surge*phosphor[c]*(1.0 - s[c]);
        rgb[c] = lit*scan*grille*vignette*gain;
    }
    // The tint of the picture survives faintly in the beam.
    float3 chroma = content/max(max3(content), .02);
    float3 tint = mix(phosphor, chroma, .22*saturate(max3(content)*4.0));
    // The beam lingers at the ends of each sweep, so the tips burn brighter.
    float tips = 1.0 + .55*k.heat*(1.0 - k.sweep)*smoothstep(.55, 1.0, abs(p.x)/k.extent.x);
    float3 beam = tint*k.hot*tips;
    if (k.since > 0) {
        // White-hot at the snap, then the spot cools toward blue.
        beam = mix(float3(1.0, .99, .97), float3(.68, .83, 1.0), saturate(k.since/.22))*k.spot;
    }
    rgb = mix(rgb, beam, k.heat)*cover;
    float coverage = max3(cover);

    float d = roundedBox(p, k.extent, corner);
    float outside = max(d, 0.0);
    float3 light = 0;
    // Glow off the beam, through the faceplate glass.
    float glow = k.since > 0 ? k.spot : k.heat*k.hot;
    light += glow*phosphor*(.28*exp(-outside/(1.2*k.beam)) + .09*exp(-outside/(5.0*k.beam))
                             + .03/(1.0 + (outside*outside)/(400.0*k.beam*k.beam)));
    if (k.since > 0) {
        // The line's ghost streaks out of the snap.
        float streak = 1.6*exp(-k.since/.07)*exp(-abs(p.y)/(.55*k.beam))*exp(-pow(abs(p.x)/(.24*u.x), 1.2));
        light += streak*float3(.62, .80, 1.0);
        // Halation: light caught inside the faceplate returns as a faint ring.
        float r = length(p), ring = .075*minDim*(1.0 + .25*saturate(k.since/.3));
        float halo = exp(-pow((r - ring)/(.035*minDim), 2.0));
        light += .018*k.spot*halo*float3(.70, .82, 1.0);
    }
    // Phosphor persistence: the last picture hangs in the glass for a moment.
    float ghost = .20*exp(-max(t - crtSquashStart, 0.0)/.09)*(1.0 - k.heat);
    float3 after = source.sample(film, in.uv, level(.5)).rgb;
    light += ghost*mix(after, dot(after, lumaWeights)*float3(.75, 1.0, .88), .5);
    light *= 1.0 - coverage;

    // The dead tube: dark glass with a soft window reflection, lifting away
    // after the snap so the dot fades over the revealed tab.
    float veil = mix(.93, .86, luma)*smoothstep(.015, .09, t)*(1.0 - smoothstep(.46, .66, t));
    float2 v = in.uv - .5;
    float edge = pow(saturate(length(v)*1.6), 2.5);
    float2 w = (in.uv - float2(.30, .20))*float2(1.0, 1.5);
    float3 glass = float3(.034, .040, .043)*(1.0 - .5*edge) + .035*float3(.85, .92, 1.0)*exp(-6.0*dot(w, w));
    float alpha = coverage + (1.0 - coverage)*veil;
    return float4(rgb + (1.0 - coverage)*veil*glass + light, alpha);
}

[[host_name("closeCRTComposite")]]
fragment float4 resolveCRT(ScreenVertex in [[stage_in]], constant float4 &u [[buffer(0)]],
                           constant float &headroom [[buffer(1)]],
                           texture2d<float> radiance [[texture(0)]], texture2d<float> bloom [[texture(1)]]) {
    float4 c = radiance.sample(film, in.uv, level(0));
    float3 rgb = c.rgb + 1.4*bloom.sample(film, in.uv, level(0)).rgb;
    // Display values pass through exactly. Above white, light rolls off into
    // whatever headroom the panel has and bleaches like an overdriven phosphor.
    float peak = max3(rgb);
    if (peak > 1.0) {
        float over = peak - 1.0, room = pow(max(headroom, 1.0), 1.0/2.2) - 1.0;
        float mapped = 1.0 + room*over/(over + room + 1e-4);
        rgb = mix(rgb*(mapped/peak), float3(mapped), .9*over/(over + .8));
    }
    float alpha = max(c.a, min(1.0, max3(rgb)));
    // Dither the dark glass and the long glow tails against banding.
    float n = hash(float3(in.position.xy, fract(u.z*7.31)*251.0)) - .5;
    rgb = max(rgb + n/255.0*step(.004, alpha), 0.0);
    return float4(rgb, alpha);
}
}
