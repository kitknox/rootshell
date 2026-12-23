// SolarComposite.metal
// rootshell
// The Solar scene's sky as displayed: backdrop, clouds, sun and arc.

#include "SolarShared.h"
using namespace solar;

constexpr sampler smoothClamp(coord::normalized, address::clamp_to_edge, filter::linear);

/// The sun as a hot, limb-darkened disc in its own glare, squashed near the
/// horizon by refraction as the real one is.
static float3 sunDisc(float2 scene, constant SolarUniforms &u) {
    float radius = u.sunDisc.z;
    if (u.sunDisc.w <= 0.0f) return 0.0f;
    float low = saturate(1.0f - (u.stage.z - u.sunDisc.y) / (radius * 5.0f));
    float2 offset = fromSun(scene, u);
    float r = length(offset);
    float3 light = u.sunLight.rgb;
    float level = max(dot(light, luma), 1e-4f);
    float3 color = 0.0f;
    if (r < 1.2f) {
        float edge = 1.0f - smoothstep(1.0f - 1.3f / radius, 1.0f + 1.3f / radius, r);
        float mu = sqrt(saturate(1.0f - r * r));
        // Red light escapes from deeper at the limb than blue.
        float3 limb = pow(max(mu, 1e-3f), float3(0.38f, 0.52f, 0.68f));
        // Dim enough low down to keep its colour, blinding when high.
        float glow = mix(9.0f, 18.0f, smoothstep(0.02f, 0.30f, u.sun.w)) / u.sunLight.w;
        float3 tone = mix(light / level, float3(1.0f), 0.12f);
        float sink = saturate((offset.y + 1.0f) * 0.5f) * low;
        color += tone * mix(float3(1.0f), float3(1.05f, 0.74f, 0.45f), sink * 0.8f) * limb * edge * glow;
    }
    if (u.composition.w > 0.5f) {
        // Light spilled in the eye: a tight bloom and a long, faint tail.
        float bloom = 0.85f / (1.0f + pow(r * 0.92f, 3.0f)) + 0.055f / (1.0f + r * r * 0.030f);
        color += (light * 0.75f + level * 0.25f) * bloom;
    }
    return color * u.sunDisc.w;
}

/// Suns too faint and crowded for the star list, thickest along the Milky Way.
/// Drawn live rather than painted, so they glide with the turning sky.
static float starDust(float3 d, constant SolarUniforms &u) {
    float3 e = d.x * u.equatorialX.xyz + d.y * u.equatorialY.xyz + d.z * u.equatorialZ.xyz;
    float light = 0.0f, scale = 235.0f;
    for (int i = 0; i < 3; ++i) {
        float3 q = e * scale, cell = floor(q);
        float3 r = hash33(cell + float(i) * 31.0f);
        float3 off = q - cell - (0.25f + 0.5f * r.yzx);
        light += pow(r.x, 16.0f) * exp(-dot(off, off) * 30.0f) * (3.4f - float(i) * 0.6f);
        scale *= 1.62f;
    }
    return light;
}

/// Everything behind the water and wildlife, shared by the sky and sea passes.
static float3 skyRadiance(float2 scene, constant SolarUniforms &u, texture2d<float> backdrop, texture2d<float> haze,
                          texture2d<float> cloudA, texture2d<float> cloudB, texture3d<float> noise) {
    float2 uv = float2(scene.x / u.stage.x, min(scene.y / u.stage.z, 1.0f));
    float3 d = ray(float2(scene.x, min(scene.y, u.stage.z)), u);
    float4 painted = backdrop.sample(smoothClamp, uv);
    float3 color = painted.rgb;
    if (painted.a > 1e-5f) color += float3(1.0f, 0.95f, 0.88f) * painted.a * 4.2f * starDust(d, u);
    float3 aerosol = haze.sample(smoothClamp, uv).rgb;
    color += aerosol * mix(0.09f, aerosolPhase(dot(d, u.sun.xyz)), u.clock.w);
    float3 sun = sunDisc(scene, u);
    float cover = 0.0f;
    if (u.cirrusLight.w > 0.0f) {
        float4 cloud = clouds(d, u, cloudA, cloudB);
        color = color * (1.0f - cloud.a) + cloudColor(cloud, u);
        sun *= throughCloud(cloud.a);
        cover = cloud.a;
    }
    return weathered(color, scene, d, u, noise) + lightning(scene, cover, u, noise) + sun;
}

fragment half4 solarSky(SolarScreen in [[stage_in]], constant SolarUniforms &u [[buffer(0)]],
                        texture2d<float> backdrop [[texture(0)]], texture2d<float> haze [[texture(1)]],
                        texture2d<float> cloudA [[texture(2)]], texture2d<float> cloudB [[texture(3)]],
                        texture3d<float> noise [[texture(4)]]) {
    return present(skyRadiance(in.scene, u, backdrop, haze, cloudA, cloudB, noise), in.position.xy, in.scene.y, u);
}

/// Sky and cloud without the sun's disc, small and mipmapped, for the water to
/// reflect and for haze over the far sea.
fragment float4 solarMirror(SolarScreen in [[stage_in]], constant SolarUniforms &u [[buffer(0)]],
                            texture2d<float> backdrop [[texture(0)]], texture2d<float> haze [[texture(1)]],
                            texture2d<float> cloudA [[texture(2)]], texture2d<float> cloudB [[texture(3)]],
                        texture3d<float> noise [[texture(4)]]) {
    float2 uv = float2(in.scene.x / u.stage.x, in.scene.y / u.stage.z);
    float3 d = ray(in.scene, u);
    float3 color = backdrop.sample(smoothClamp, uv).rgb
                 + haze.sample(smoothClamp, uv).rgb * mix(0.09f, min(aerosolPhase(dot(d, u.sun.xyz)), 1.6f), u.clock.w);
    float cover = 0.0f;
    if (u.cirrusLight.w > 0.0f) {
        float4 cloud = clouds(d, u, cloudA, cloudB);
        color = color * (1.0f - cloud.a) + cloudColor(cloud, u);
        cover = cloud.a;
    }
    return float4(weathered(color, in.scene, d, u, noise) + lightning(in.scene, cover, u, noise), 1.0f);
}

/// Scales what a layer has drawn so the pair adds up to one picture where they
/// overlap: the lower layer fades in by w, and since it is blended over, the
/// upper one has to fade out by (1 - w) / (1 - alpha w). Neither shows an edge.
fragment half4 solarJoint(SolarScreen in [[stage_in]], constant SolarUniforms &u [[buffer(0)]]) {
    float t = saturate((in.scene.y - u.joint.x) / max(u.joint.y, 1.0f));
    float w = t * t * (3.0f - 2.0f * t);
    float alpha = coverage(in.scene.y, u);
    return half4(half(u.joint.z > 1.5f ? w : (1.0f - w) / (1.0f - alpha * w)));
}
