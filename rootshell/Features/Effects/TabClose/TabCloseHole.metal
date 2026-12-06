#include "TabCloseShaderCommon.h"

namespace tab_close {
// Disk extent in Schwarzschild radii, and its roll about the line of sight.
constant float diskInner = 2.9;
constant float diskOuter = 11.5;
constant float diskRoll = -.24;

// The camera starts above the disk and settles toward edge-on.
static float diskElevation(float t) { return mix(.44, .13, smoothstep(0.0, 1.15, t)); }

static float diskLuminosity(float t) {
    float fall = smoothstep(holeCollapse - .34, holeCollapse, t);
    return smoothstep(.04, .80, t) * (1.0 + 2.4*fall*fall);
}

// Ember, amber, warm white, then the blue-white of the approaching limb.
static float3 heatColor(float h) {
    float3 c = mix(float3(.52,.05,.010), float3(1.0,.33,.065), smoothstep(.22,.62,h));
    c = mix(c, float3(1.0,.79,.53), smoothstep(.58,.98,h));
    return mix(c, float3(.80,.89,1.0), smoothstep(1.08,1.65,h));
}

static float4 diskMaterial(float3 hit, float3 ray, float3 n, float t, float seed) {
    float r = length(hit);
    if (r < diskInner || r > diskOuter) return 0;
    float phi = atan2(dot(hit, float3(0, n.z, -n.y)), hit.x);
    float lr = log(r);
    // Keplerian shear winds every feature into a trailing spiral.
    float a = phi + 7.0*pow(r/diskInner, -1.5)*t;
    float2 orbit = float2(cos(a), sin(a));
    float ringlets = noise(float3(orbit*1.15, lr*10.0 + seed));
    float fibers = noise(float3(orbit*3.1 + 7.0, lr*27.0 - seed));
    float clumps = noise(float3(orbit*1.7 - 3.0, lr*2.6 + .37*seed));
    float arms = .5 + .5*cos(2.0*a + 5.5*lr);
    float structure = .20 + 1.05*ringlets*ringlets + .55*fibers*clumps + .30*arms*clumps;

    float x = diskInner / r;
    float profile = 17.6 * x*x*x * (1.0 - sqrt(x));
    float edge = smoothstep(diskInner, diskInner*1.10, r) * (1.0 - smoothstep(diskOuter*.60, diskOuter, r));
    // Orbital beaming and gravitational redshift toward the observer.
    float beta = sqrt(.5 / max(r - 1.0, .8));
    float mu = dot(normalize(cross(n, hit)), -normalize(ray));
    float shift = sqrt(1.0 - beta*beta) / (1.0 - beta*mu) * sqrt(1.0 - 1.0/r);
    float heat = pow(profile, .25) * mix(1.0, shift, .65);
    float density = profile * structure;
    return float4(heatColor(heat) * (2.7*density*pow(shift, 1.7)*edge), saturate(2.6*density)*edge);
}

// Integrate each null geodesic through the disk plane. Photons follow
// r'' = -1.5 h^2 r / |r|^5 around a Schwarzschild mass.
[[host_name("closeAccretionFragment")]]
fragment float4 accretion(ScreenVertex in [[stage_in]], constant float4 &u [[buffer(0)]]) {
    float t = u.z, shadow = holeRadius(t);
    if (shadow < .0015) return 0;
    float2 p = (in.uv - holeCenter()) * metric(u);
    float2 q = rotate(float2(p.x, -p.y), diskRoll) * (criticalImpact/shadow);
    float b = length(q);
    float footprint = fwidth(b);
    if (b > diskOuter + 1.0) return 0;

    float elevation = diskElevation(t);
    float3 n = float3(0, cos(elevation), sin(elevation));
    float3 position = float3(q, 17.0), velocity = float3(0, 0, -1);
    float h2 = b*b;
    float3 radiance = 0, firstRadiance = 0;
    float transmit = 1, firstTransmit = 1;
    int crossings = 0;
    float side = dot(position, n);
    for (int i = 0; i < 110; ++i) {
        float r2 = dot(position, position);
        if (r2 < 1.0) {
            // A captured ray keeps only the near side of the disk. Its later
            // crossings are unresolved slivers inside the shadow.
            radiance = firstRadiance;
            transmit = firstTransmit;
            break;
        }
        float r = sqrt(r2);
        float dt = clamp(.10*r, .02, 1.3);
        velocity -= 1.5*h2*position/(r2*r2*r) * dt;
        float3 next = position + velocity*dt;
        float nextSide = dot(next, n);
        if (side*nextSide < 0) {
            float3 hit = mix(position, next, side/(side - nextSide));
            float4 gas = diskMaterial(hit, velocity, n, t, u.w);
            radiance += transmit*gas.rgb;
            transmit *= 1.0 - gas.a;
            if (crossings++ == 0 && hit.z > 0) {
                firstRadiance = radiance;
                firstTransmit = transmit;
            }
            if (transmit < .01) break;
        }
        position = next;
        side = nextSide;
        if (r2 > 330.0 && dot(position, velocity) > 0) break;
    }
    float luminosity = diskLuminosity(t);
    // Unresolved higher-order images pile up on the critical curve.
    float width = max(.022, 1.4*footprint);
    float ring = exp(-abs(b - criticalImpact)/width) * min(1.0, .05/width);
    radiance += transmit * ring * float3(2.3,1.72,1.18);
    return float4(radiance*luminosity, (1.0 - transmit)*smoothstep(0.0, .25, luminosity));
}

// Thin lens with compact support, so the far field stays pixel exact.
static float2 lensed(float2 p, float einstein, float range) {
    float r2 = max(dot(p,p), 1e-7);
    float f = 1.0 - smoothstep(.30*range, .80*range, sqrt(r2));
    return p * (1.0 - einstein*einstein/r2 * f*f);
}

// When the last corner of the outgoing frame has gone in.
constant float sheetGone = 1.12;

// Volume of the outgoing frame already drawn in. Radial speed falls as 1/r^2,
// so the middle stretches into streaks while the borders linger, then whip in.
static float sheetDrain(float t, float2 aspect) {
    float swallowed = (.5*length(aspect) + .12) * pow(saturate((t - .08)/(sheetGone - .08)), 1.6);
    return swallowed*swallowed*swallowed;
}

static float sheetTwist(float t) { return 2.5*pow(max(0.0, t - .04), 1.25); }

// xy: where on the undisturbed capture the material now at `beta` started.
// z: its surface density after stretching.
static float3 upstream(float2 beta, float drain, float twist) {
    float b = max(length(beta), 1e-4);
    float start = pow(b*b*b + drain, 1.0/3.0);
    return float3(rotate(beta, -twist*.0225/(b*b + .006)) * (start/b), b/start);
}

[[host_name("closeBlackHoleFragment")]]
fragment float4 blackHole(ScreenVertex in [[stage_in]], constant float4 &u [[buffer(0)]],
                          constant float &hasSuccessor [[buffer(1)]],
                          texture2d<float> source [[texture(0)]], texture2d<float> light [[texture(1)]],
                          texture2d<float> scattered [[texture(2)]], texture2d<float> successor [[texture(3)]]) {
    constexpr sampler sharp(coord::normalized, address::clamp_to_edge, filter::linear,
                            mip_filter::linear, max_anisotropy(8));
    float t = u.z;
    float2 aspect = metric(u), center = holeCenter();
    float2 p = (in.uv - center)*aspect;
    float r = length(p), shadow = holeRadius(t);
    float einstein = 1.5*shadow, range = 3.4*einstein;
    float pixel = 1.0/min(u.x,u.y);

    float drain = sheetDrain(t, aspect), twist = sheetTwist(t);
    float2 beta = lensed(p, einstein, range);
    float2 origin = upstream(beta, drain, twist).xy;
    float2 uv = center + origin/aspect;
    float2 dx = dfdx(uv), dy = dfdy(uv);
    // Expose each frame for 1/50 s of the flow, and split the lens by wavelength.
    float shutter = .02;
    float2 earlier = upstream(beta, sheetDrain(t - shutter, aspect), sheetTwist(t - shutter)).xy;
    int taps = clamp(int(length(origin - earlier)/(1.3*pixel)) + 1, 1, 9);
    if (r < range) taps = max(taps, 5);
    if (t > sheetGone) taps = 0;
    float gate = smoothstep(0.0, .012, drain);
    // The border tears into strands that travel with their material.
    float reach = length(origin);
    float2 spoke = origin/max(reach, 1e-4);
    float strands = .68*noise(float3(spoke*7.0, 1.4*reach + u.w))
                  + .32*noise(float3(spoke*19.0, 3.1*reach - u.w));
    float frayed = .02*gate*fbm(origin*6.0 + u.w*.11);
    float3 sum = 0, weights = 1e-5;
    float coverage = 0, rim = 0;
    for (int k = 0; k < taps; ++k) {
        float f = taps > 1 ? float(k)/float(taps - 1) : .5;
        float then = t - shutter*(1.0 - f);
        float3 at = upstream(lensed(p, einstein*(1.0 + .030*(f - .5)), range),
                             sheetDrain(then, aspect), sheetTwist(then));
        float2 sample = center + at.xy/aspect;
        float2 margin = min(sample, 1.0 - sample)*aspect;
        float travel = length(at.xy)*(1.0 - at.z);
        float inside = min(margin.x, margin.y) - 1.5*travel*strands - frayed;
        float border = saturate((inside + .002)/(.002 + .026*gate));
        float cover = border * smoothstep(0.0, .70, at.z);
        float3 w = float3(f, 1.0 - abs(2.0*f - 1.0), 1.0 - f) + .12;
        sum += w * cover * source.sample(sharp, sample, gradient2d(dx, dy)).rgb;
        weights += w;
        coverage += cover;
        rim += border * exp(-max(0.0, inside)/.012);
    }
    float3 color = sum/weights;
    float alpha = coverage/float(max(taps, 1));
    rim *= gate/float(max(taps, 1));

    // The revealed tab is lensed too, out to where the deflection vanishes.
    float after = t - holeCollapse;
    float wave = .03 + 1.15*(1.0 - exp(-max(0.0, after)/.20));
    float band = (r - wave)/.022;
    float ripple = after > 0 ? exp(-after/.13)*exp(-band*band) : 0.0;
    float2 bent = p * (1.0 - .010*ripple*band/max(r, .001));
    float2 green = center + lensed(bent, einstein, range)/aspect;
    float2 gx = dfdx(green), gy = dfdy(green);
    if (hasSuccessor > .5 && alpha < .999) {
        float cover = max(1.0 - smoothstep(.70*range, .80*range, r), saturate(3.0*ripple));
        if (cover > 0) {
            float2 red = center + lensed(bent, einstein*1.015, range)/aspect;
            float2 blue = center + lensed(bent, einstein*.985, range)/aspect;
            float3 behind = float3(successor.sample(sharp, red, gradient2d(gx, gy)).r,
                                   successor.sample(sharp, green, gradient2d(gx, gy)).g,
                                   successor.sample(sharp, blue, gradient2d(gx, gy)).b);
            color = color*alpha + behind*cover*(1.0 - alpha);
            alpha += cover*(1.0 - alpha);
            color /= max(alpha, .0001);
        }
    }
    color *= alpha;

    // Light leaving the well is dimmed long before it is captured.
    float presence = smoothstep(0.0, .03, shadow);
    float dim = .80*presence*exp(-max(0.0, r - shadow)/(1.15*shadow + .012));
    float edge = fwidth(r);
    float occult = presence*(1.0 - smoothstep(shadow - edge, shadow + edge, r));
    float4 gas = light.sample(film, in.uv, level(0));
    float keep = (1.0 - dim)*(1.0 - occult)*(1.0 - gas.a);
    color *= keep;
    alpha = 1.0 - (1.0 - alpha)*keep;

    float3 radiance = gas.rgb + .70*scattered.sample(film, in.uv, level(0)).rgb;
    radiance += rim * float3(.50,.26,.10);
    // The singularity closes into a point source, a flare and a pressure wave.
    float charge = smoothstep(holeCollapse - .30, holeCollapse, t);
    float pulse = charge*charge*(after > 0 ? exp(-after/.09) : 1.0);
    float spread = max(0.0, after);
    float core = exp(-r*r/(.00006 + .0011*pulse + .02*spread*spread));
    float halo = exp(-r/(.035 + .30*spread));
    float streak = exp(-abs(p.y)/(.0022 + pixel + .012*spread)) * exp(-abs(p.x)/(.16 + .9*pulse));
    radiance += pulse*(core*float3(5.2,4.5,3.6) + halo*float3(.85,.42,.16) + streak*float3(.85,1.15,1.9));
    radiance += ripple*float3(.36,.27,.18)/(1.0 + 9.0*spread);

    float3 glow = 1.0 - exp(-radiance);
    color = color*(1.0 - glow) + glow;
    alpha += (1.0 - alpha)*max(glow.r, max(glow.g, glow.b));
    return float4(color, alpha);
}

} // namespace tab_close
