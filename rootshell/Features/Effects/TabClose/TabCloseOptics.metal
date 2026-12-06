#include "TabCloseShaderCommon.h"

namespace tab_close {
[[host_name("closeScreenVertex")]]
vertex ScreenVertex screenVertex(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    return {float4(uv * float2(2,-2) + float2(-1,1), 0, 1), uv};
}

static float3 highlight(float3 rgb, float threshold) {
    float peak = max(rgb.r,max(rgb.g,rgb.b));
    // A soft knee avoids specular flashes appearing or vanishing at a hard
    // threshold as a plate rotates or a hot knot recedes around the disk.
    float knee = threshold*.47;
    float shoulder = clamp(peak-threshold+knee,0.0,2*knee);
    float gain = max(peak-threshold,shoulder*shoulder/(4*knee+.0001));
    return rgb * gain/max(.0001,peak);
}

[[host_name("closeBloomReduce")]]
kernel void reduceBloom(texture2d<float> source [[texture(0)]],
                        texture2d<float,access::write> output [[texture(2)]],
                        constant float4 &params [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    if (id.x >= output.get_width() || id.y >= output.get_height()) return;
    float2 uv = (float2(id)+.5)/float2(output.get_width(),output.get_height());
    float2 texel = 1.0/float2(source.get_width(),source.get_height());
    // Rotated, overlapping footprints are less sensitive to a moving
    // subpixel light than recursively taking a straight 2x2 box average.
    constexpr float2 taps[] = {
        float2(0), float2(.65,.29), float2(-.29,.65), float2(-.65,-.29), float2(.29,-.65),
        float2(1.34,.79), float2(-.79,1.34), float2(-1.34,-.79), float2(.79,-1.34)
    };
    constexpr float weights[] = {.24,.13,.13,.13,.13,.06,.06,.06,.06};
    float3 sum = 0;
    for (uint i = 0; i < 9; ++i) {
        float3 light = source.sample(film,uv+taps[i]*texel,level(0)).rgb;
        sum += (params.y > .5 ? highlight(light,params.x) : light) * weights[i];
    }
    output.write(float4(sum,1),id);
}

[[host_name("closeBloomScatter")]]
kernel void scatterBloom(texture2d<float> local [[texture(0)]], texture2d<float> wide [[texture(1)]],
                         texture2d<float,access::write> output [[texture(2)]],
                         constant float4 &params [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    if (id.x >= output.get_width() || id.y >= output.get_height()) return;
    float2 uv = (float2(id)+.5)/float2(output.get_width(),output.get_height());
    float2 texel = params.y/float2(wide.get_width(),wide.get_height());
    float3 broad = wide.sample(film,uv,level(0)).rgb*.25;
    broad += (wide.sample(film,uv+texel*float2(1,0),level(0)).rgb
            + wide.sample(film,uv+texel*float2(-1,0),level(0)).rgb
            + wide.sample(film,uv+texel*float2(0,1),level(0)).rgb
            + wide.sample(film,uv+texel*float2(0,-1),level(0)).rgb)*.125;
    broad += (wide.sample(film,uv+texel,level(0)).rgb
            + wide.sample(film,uv-texel,level(0)).rgb
            + wide.sample(film,uv+texel*float2(1,-1),level(0)).rgb
            + wide.sample(film,uv+texel*float2(-1,1),level(0)).rgb)*.0625;
    float3 core = local.sample(film,uv,level(0)).rgb;
    output.write(float4(core*.56+broad*params.x,1),id);
}

[[host_name("closeGlassComposite")]]
fragment float4 resolveGlass(ScreenVertex in [[stage_in]], constant float4 &u [[buffer(0)]],
                             constant float4 &scene [[buffer(1)]], texture2d<float> shards [[texture(0)]],
                             texture2d<float> bloom [[texture(1)]], texture2d<float> source [[texture(2)]]) {
    // Display values pass through exactly. Glints above them clip to white
    // and reach the neighbors only as scattered light.
    float4 glass = shards.sample(film, in.uv, level(0));
    float3 light = 1.0 - exp(-.55*bloom.sample(film, in.uv, level(0)).rgb);
    // Hold a dark tab back a stop while glass is in the air above it. On a
    // light theme the shadows already separate the two.
    float3 theme = source.sample(film, float2(.5), level(16)).rgb;
    float veil = mix(.34, .05, smoothstep(.22, .65, dot(theme, float3(.2126,.7152,.0722))));
    veil *= smoothstep(.10, .45, u.z)*(1.0 - smoothstep(scene.z - .50, scene.z - .08, u.z));
    float alpha = glass.a + (1.0 - glass.a)*veil;
    alpha += (1.0 - alpha)*max(light.r, max(light.g, light.b));
    return float4(min(glass.rgb, glass.a)*(1.0 - light) + light, alpha);
}
}
