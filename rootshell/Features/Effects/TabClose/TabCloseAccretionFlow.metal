#include "TabCloseShaderCommon.h"

namespace tab_close {
constexpr sampler flowSampler(coord::normalized, s_address::repeat, t_address::clamp_to_edge, filter::linear);

static float2 flowUV(uint2 id, uint width, uint height) {
    return (float2(id)+.5)/float2(width,height);
}

static float diskRadius(float logRadius) {
    return 2.6 * exp(logRadius*2.18);
}

static float2 polarUnit(float azimuth) {
    float a = azimuth*(2*pi);
    return float2(cos(a),sin(a));
}

static float4 seedMaterial(float2 uv, float seed) {
    float r = diskRadius(uv.y);
    float2 unit = polarUnit(uv.x);
    float2 large = rotate(unit,.71*log(r))*(2.3+uv.y*4) + seed*.013;
    float gyre = fbm(large + r*.16);
    float cord = uv.y + .113*(gyre-.5);
    float bank = fbm(float2(cord*12.2, dot(unit,float2(3.2,2.4)))+gyre);
    float fine = fbm(float2(cord*49.0+bank, dot(unit,float2(2.6,-5.4))+gyre*4));
    float vein = pow(saturate(1-2.5*abs(fine-.52)),4.0);
    float density = saturate(.49*bank+.37*gyre+.21*fine-.10 + .17*vein);
    float temperature = saturate(.19 + .70*vein*bank + .45*fine);
    float radialVelocity = (gyre-.5)*.033;
    float angularVelocity = (bank-.5)*.12;
    return float4(density,temperature,radialVelocity,angularVelocity);
}

static float2 drift(float2 uv, float4 parcel) {
    float r = diskRadius(uv.y);
    float kepler = .79 * pow(r/3,-1.5);
    return float2(kepler + parcel.w, -.022 + parcel.z);
}

static float2 trace(texture2d<float> field, float2 uv, float dt) {
    float4 parcel = field.sample(flowSampler,uv,level(0));
    float2 midpoint = uv - .5*dt*drift(uv,parcel);
    float4 halfParcel = field.sample(flowSampler,midpoint,level(0));
    return uv - dt*drift(midpoint,halfParcel);
}

[[host_name("closeSeedFlow")]]
kernel void seedFlow(texture2d<float,access::write> out [[texture(0)]],
                     constant float4 &u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    float2 uv = flowUV(id,out.get_width(),out.get_height());
    out.write(seedMaterial(uv,u.z),id);
}

[[host_name("closeAdvectFlow")]]
kernel void advectFlow(texture2d<float> source [[texture(0)]],
                       texture2d<float,access::write> prediction [[texture(1)]],
                       constant float4 &u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    float2 uv = flowUV(id,prediction.get_width(),prediction.get_height());
    float2 departure = trace(source,uv,u.y);
    prediction.write(source.sample(flowSampler,departure,level(0)),id);
}

// Correct semi-Lagrangian diffusion with a reverse trace. Limit the correction
// to its source neighborhood to keep bright shocks from ringing below zero.
[[host_name("closeCorrectFlow")]]
kernel void correctFlow(texture2d<float> source [[texture(0)]], texture2d<float> prediction [[texture(1)]],
                        texture2d<float,access::write> result [[texture(2)]],
                        constant float4 &u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    float2 dims = float2(result.get_width(),result.get_height());
    float2 uv = (float2(id)+.5)/dims;
    float2 departure = trace(source,uv,u.y);
    float2 back = trace(prediction,uv,-u.y);
    float4 initial = source.sample(flowSampler,uv,level(0));
    float4 estimated = prediction.sample(flowSampler,uv,level(0));
    float4 reversed = prediction.sample(flowSampler,back,level(0));
    float4 corrected = estimated + .5*(initial-reversed);

    float2 corner = (floor(departure*dims-.5)+.5)/dims;
    float4 a = source.sample(flowSampler,corner,level(0));
    float4 b = source.sample(flowSampler,corner+float2(1,0)/dims,level(0));
    float4 c = source.sample(flowSampler,corner+float2(0,1)/dims,level(0));
    float4 d = source.sample(flowSampler,corner+1/dims,level(0));
    corrected = clamp(corrected,min(min(a,b),min(c,d)),max(max(a,b),max(c,d)));

    // Differential rotation stretches filaments. Neighboring velocity lanes
    // exchange energy at their interface and feed intermittent hot knots.
    float4 north = source.sample(flowSampler,departure+float2(0,1)/dims,level(0));
    float4 south = source.sample(flowSampler,departure-float2(0,1)/dims,level(0));
    float shear = abs(north.w-south.w)*10.0 + abs(north.x-south.x)*2.5;
    float2 unit = polarUnit(uv.x);
    float2 vortex = unit*(2.1+uv.y*3.0) + float2(uv.y*11+u.z*.019,u.x*.62);
    float curlA = noise(vortex+float2(.08,0))-noise(vortex-float2(.08,0));
    float curlR = noise(vortex+float2(0,.08))-noise(vortex-float2(0,.08));
    corrected.zw += u.y*(float2(curlR*.23,-curlA*.78)-corrected.zw*.8);
    corrected.y += u.y*(.7*shear + .55*corrected.x - .48*corrected.y);
    corrected.xy = saturate(corrected.xy);
    result.write(corrected,id);
}
}
