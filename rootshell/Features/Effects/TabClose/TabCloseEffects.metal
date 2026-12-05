#include "TabCloseShaderCommon.h"

namespace tab_close {
[[host_name("closeScreenVertex")]]
vertex ScreenVertex screenVertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    return {float4(uv * float2(2,-2) + float2(-1,1), 0, 1), uv};
}

// Schwarzschild null geodesics, in units of the Schwarzschild radius.
// Each column follows one impact parameter from the observer to the horizon
// or back out to infinity. The disk shader can then resolve multiple images
// of the same orbit without integrating a ray for every pixel of every frame.
constant float maxImpact = 32.0;
constant float maxAngle = 3.0 * M_PI_F;
// Concentrate angular resolution where the deflection diverges at the photon
// sphere. A uniform impact grid produces broken secondary rings in motion.
float impactForColumn(float x) {
    if (x < .20) return 2.48*x/.20;
    if (x < .49) return 2.48 + (x-.20)*(.28/.29);
    if (x < .82) return 2.76 + (x-.49)*(5.24/.33);
    return 8.0 + (x-.82)*((maxImpact-8.0)/.18);
}

float columnForImpact(float b) {
    if (b < 2.48) return b*(.20/2.48);
    if (b < 2.76) return .20 + (b-2.48)*(.29/.28);
    if (b < 8.0) return .49 + (b-2.76)*(.33/5.24);
    return .82 + (b-8.0)*(.18/(maxImpact-8.0));
}

float2 orbitDerivative(float2 state) {
    return float2(state.y, 1.5 * state.x * state.x - state.x);
}

[[host_name("closeTracePhotonOrbits")]]
kernel void tracePhotonOrbits(texture2d<float, access::write> paths [[texture(0)]],
                              uint ray [[thread_position_in_grid]]) {
    if (ray >= paths.get_width()) return;
    float b = max(.02, impactForColumn(float(ray) / float(paths.get_width()-1)));
    float h = maxAngle / float(paths.get_height()-1);
    float2 state(0, 1/b);
    bool live = true;
    float endpoint = 0;
    for (uint i = 0; i < paths.get_height(); ++i) {
        paths.write(float4(live ? state.x : endpoint), uint2(ray,i));
        float2 k1 = orbitDerivative(state);
        float2 k2 = orbitDerivative(state + .5*h*k1);
        float2 k3 = orbitDerivative(state + .5*h*k2);
        float2 k4 = orbitDerivative(state + h*k3);
        state += h/6 * (k1 + 2*k2 + 2*k3 + k4);
        if (live && state.x >= 1) endpoint = 1;
        live = live && state.x > 0 && state.x < 1;
        if (!live) state = 0;
    }
}

// Hot, optically thick inner orbits and a cooler, patchy outer atmosphere.
// Sample in a co-rotating frame: structure shears with orbital radius and
// persists from frame to frame, including in the secondary and tertiary images.
float4 diskMaterial(texture2d<float> flow, float radius, float angle, float t, float seed, float inclination,
                    float height, float columnDepth) {
    constexpr sampler polar(coord::normalized,s_address::repeat,t_address::clamp_to_edge,filter::linear);
    float2 flowUV = float2(angle/(2*pi)+.5,log(radius/2.6)/2.18);
    float4 gas = flow.sample(polar,flowUV + float2(.004*height,.006*height),level(0));
    float speed = 12.5 / pow(max(radius/3, .8), 1.5);
    float a = angle + t * speed + .62*log(radius);
    float2 orbit(cos(a), sin(a));
    float2 eddy = orbit * (1.7 + radius*.15) + seed;
    float warp = fbm(eddy + radius*.43);
    float radial = radius + (warp-.5)*1.17 + (gas.x-.42)*1.65;
    float knots = fbm(float2(radial*2.7, orbit.x*2.2 + orbit.y*3.1) + warp*1.5);
    float fibers = noise(float2(radial*13.5 + 2.4*knots, dot(orbit,float2(4,3)) + warp));
    float lanes = pow(saturate(.07 + .94*knots + .34*fibers), 3.7);
    float inner = smoothstep(2.86,3.28,radial);
    float outer = exp(-.18*max(0.0,radial-4.0)) * (1-smoothstep(13.0,21.0,radial));
    float filaments = smoothstep(.18,.74,gas.x);
    float density = inner * outer * (.18+2.25*lanes+.62*filaments);
    float photosphere = mix(.77,1.25,gas.y);
    float doppler = pow(1.0 / (1.0 - .38*cos(angle)*inclination*sqrt(3.0/max(radius,3.0))), 2.6);
    float heat = density * doppler * (.17+2.7*lanes+.53*filaments) * photosphere;
    float3 spectrum = mix(float3(.50,.065,.021), float3(1.0,.40,.115), saturate(heat*.75));
    spectrum = mix(spectrum,float3(1.0,.89,.72),smoothstep(1.0,4.3,heat));
    float opacity = saturate(1.0-exp(-2.8*density*columnDepth));
    // The near atmosphere absorbs blue first, leaving rusty interleaving lanes.
    spectrum *= exp(-float3(.015,.16,.42)*density*max(0.0,height));
    return float4(spectrum * heat * opacity,opacity);
}

[[host_name("closeAccretionFragment")]]
fragment float4 accretion(ScreenVertex in [[stage_in]], constant float4 &u [[buffer(0)]],
                          texture2d<float> paths [[texture(0)]], texture2d<float> flow [[texture(1)]]) {
    float t = u.z, radius = shadowRadius(t);
    float2 p = rotate((in.uv-holeCenter(t))*metric(u), .18);
    float r = length(p);
    float b = 2.598076 * r / max(.0001,radius);
    if (radius < .0004 || b > maxImpact) return 0;
    float2 dir = float2(p.x,-p.y)/max(r,.00001);
    // Normal to the disk is tilted toward the camera. Each successive plane
    // crossing is another half-turn around the mass, in true visibility order.
    float tilt = mix(.245,.17,smoothstep(.16,.75,t));
    float phi = atan2(tilt, -dir.y);
    float3 radiance = 0;
    float transmit = 1;
    float2 dimensions(paths.get_width(),paths.get_height());
    for (int i = 0; i < 3; ++i, phi += pi) {
        // Sample three optical depths through the flared disk. The angular
        // thickness grows for grazing rays, allowing the near atmosphere to
        // occult the midplane and the far-side image behind it.
        float opening = .027/max(.22,length(float2(dir.y,tilt)));
        for (int slice=0; slice<3; ++slice) {
            float height = 1.0 - float(slice);
            float theta = phi - height*opening;
            float2 lookup = float2(columnForImpact(b),theta/maxAngle);
            float inv = paths.sample(film,(lookup*(dimensions-1)+.5)/dimensions,level(0)).r;
            if (inv < 1.0/22.0 || inv > 1.0/2.75) continue;
            float3 hit = float3(dir*sin(theta),cos(theta));
            float angle = atan2(dot(hit,float3(0,-tilt,1))/sqrt(1+tilt*tilt),hit.x);
            float depth = slice == 1 ? .64 : .18;
            float4 gas = diskMaterial(flow,1/inv,angle,t,u.w*.025,rsqrt(1+tilt*tilt),height,depth);
            radiance += transmit*gas.rgb;
            transmit *= 1-gas.a;
        }
    }
    // Subpixel photon ring. Size its filter footprint in screen space.
    float bw = max(.010, 1.5*fwidth(b));
    float ring = exp(-abs(b-2.598076)/bw) * min(1.0,.030/bw);
    radiance += transmit * ring * float3(1.4,.90,.59);
    float envelope = smoothstep(.018,.22,t);
    return float4(radiance*envelope, (1-transmit)*envelope);
}

[[host_name("closeBlackHoleFragment")]]
fragment float4 blackHole(ScreenVertex in [[stage_in]], constant float4 &u [[buffer(0)]],
                          texture2d<float> source [[texture(0)]], texture2d<float> light [[texture(1)]],
                          texture2d<float> scattered [[texture(2)]]) {
    float t = u.z;
    float2 aspect = metric(u), center = holeCenter(t);
    float2 p = (in.uv-center)*aspect;
    float r = length(p), shadow = shadowRadius(t);
    float2 dir = p/max(.0001,r);
    float growth = smoothstep(.01,.5,t);
    // Advect the outgoing frame into an inward flow. The exterior keeps its
    // orientation; only light close to the mass winds around the shadow.
    float swallowed = .74*growth;
    float originalRadius = pow(r*r*r + swallowed*swallowed*swallowed,1.0/3.0);
    float deflection = growth*exp(-2.9*r)/(r+.17);
    float2 uv = center + rotate(dir,deflection) * originalRadius / aspect;
    float2 tangent = rotate(dir,deflection+.5*pi) / aspect;
    float smear = .011 * growth * exp(-3.2*r);
    float3 outgoing = (source.sample(film,uv).rgb * 2
                     + source.sample(film,uv+tangent*smear).rgb
                     + source.sample(film,uv-tangent*smear).rgb)*.25;
    // Evaporate the boundary into differential streams before the successor is
    // exposed. Clamping an intact snapshot here produces a rotating rectangle.
    float reach = length(aspect)*.58;
    float sweep = reach * (1-smoothstep(.18,.85,t));
    float stream = noise(rotate(dir,deflection)*4.0 + originalRadius*7.0 + u.w*.01);
    float outgoingA = 1.0 - smoothstep(sweep-.14, sweep+.12, r + growth*.11*(stream-.5));
    outgoingA = mix(1.0,outgoingA,smoothstep(.17,.44,t)) * (1-smoothstep(.65,.82,t));
    outgoing *= 1-.77*growth*exp(-r*1.4);
    float occult = (1-smoothstep(shadow-fwidth(r),shadow+fwidth(r),r))*smoothstep(.01,.13,t);
    float4 gas = light.sample(film,in.uv,level(0));
    float3 bloom = scattered.sample(film,in.uv,level(0)).rgb;
    float3 linearLight = gas.rgb + bloom*.62;
    // As the last orbit closes, the unresolved disk becomes a compact optical
    // source. A warm ring moves beyond its core and loses energy as it expands.
    float collapse = smoothstep(.84,.994,t);
    float after = saturate((t-.994)/.266);
    float aperture = max(1/min(u.x,u.y),.001);
    float coreWidth = .004 + .016*(1-collapse);
    float core = exp(-r*r/(coreWidth*coreWidth + aperture*aperture));
    float halo = exp(-r/(.012+.013*after));
    float2 oval = rotate(p,.18)*float2(.93,1.12);
    float ringR = .008 + .11*(1-pow(1-after,1.6));
    float thickness = .0025 + .004*after + aperture;
    float echo = exp(-pow((length(oval)-ringR)/thickness,2.0))
               * smoothstep(0.0,.13,after) / (1+9*after);
    float residue = collapse*(1-smoothstep(.04,1.0,after));
    linearLight += residue * (core*float3(2.2,1.35,.67) + halo*float3(.52,.19,.061)
                            + echo*float3(.60,.23,.082));
    occult *= 1-smoothstep(.995,1.01,t);
    float3 glow = 1-exp(-linearLight*1.25);
    float alpha = 1-(1-outgoingA)*(1-occult)*(1-gas.a);
    float3 color = outgoing * outgoingA * (1-occult) * (1-gas.a) * (1-glow) + glow;
    float glowA = max(glow.x,max(glow.y,glow.z));
    return float4(color,alpha+(1-alpha)*glowA);
}

} // namespace tab_close
