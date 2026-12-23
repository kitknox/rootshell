// SolarShared.h
// rootshell
// Types and helpers shared by the Solar scene's shaders.
//
// Scene space: x right, y up, z away from the viewer, metres on the water and
// kilometres in the air. The horizon is y = 0, so the lens is shifted rather
// than pitched and the horizon stays a straight line at stage.z pixels.

#pragma once
#include <metal_stdlib>
using namespace metal;

/// Mirrors SolarUniforms in SolarGPUTypes.swift.
struct SolarUniforms {
    float4 view;          // target width, height (px), its top in scene px, px per point
    float4 stage;         // scene width, visible height, horizon y, focal length (px)
    float4 clock;         // water time, sky time (s), frame index, share of direct light through the weather
    float4 sun;           // direction as drawn, true altitude (rad)
    float4 moon;          // direction as drawn, lit strength
    float4 sunDisc;       // centre (px), radius (px), visibility
    float4 moonDisc;      // centre (px), radius (px), visibility
    float4 sunLight;      // sunlight reaching the sea, exposure
    float4 cloudLight;    // key light on low cloud, 1 when the moon is the key
    float4 cirrusLight;   // key light on high cloud, how far clouds have faded in
    float4 skyLight;      // ambient for cloud and sea, night 0...1
    float4 moonLight;     // moonlight radiance, star visibility
    float4 composition;   // sky coverage, sea coverage, light theme, glare
    float4 cloudCamera;   // scene width, horizon y, focal length the keyframes were painted for, A to B blend
    float4 cloudShift;    // drift since keyframe A xz, since B xz, over the layer's height
    float4 cloudField;    // drift origin of the keyframe being painted xz (km), evolution, seed
    float4 cloudShape;    // cumulus cover, height (km), altocumulus cover, cirrus cover
    float4 water;         // camera height (m), wave amplitude, reflection, foam
    float4 cascades;      // patch sizes (m)
    float4 wind;          // direction xz, speed (m/s), swell
    float4 whale;         // foam round the whale: centre xz, half length (m), strength
    float4 whaleSplash;   // where a breach landed: centre xz (m), age (s), strength
    float4 whaleHeading;  // heading xz, flipper and fluke angles
    float4 equatorialX;   // rows taking equatorial vectors to scene space
    float4 equatorialY;
    float4 equatorialZ;
    float4 moonAxes;      // north pole on screen (cos, sin), bright limb (cos, sin)
    float4 moonPhase;     // cos and sin of the phase angle, earthshine, maria
    float4 air;           // aerosol amount, ocean on, arc track, twinkle
    float4 arc;           // centre x, horizon y, radii (px)
    float4 meteor;        // head (px), direction; length and brightness in meteorTail
    float4 meteorTail;    // length (px), brightness, unused, unused
    float4 weather;       // overcast, fog, rain, snow
    float4 hazeTint;      // rgb, how far heaps have melted into a sheet
    float4 joint;         // where the two layers cross-fade: top, height (px), 1 upper or 2 lower layer
    float4 cloudForm;     // low base (km), 1 for a real sky, density, middle cloud melted into a sheet
    float4 flash;         // lightning: where it leaves the cloud (px), radiance, brightness 0...1
};

struct SolarScreen {
    float4 position [[position]];
    float2 scene;         // scene px
};

namespace solar {

constexpr constant float pi = 3.14159265f;
constexpr constant float earth = 6360.0f;
constexpr constant float airTop = 6460.0f;
constexpr constant float3 luma = float3(0.2126f, 0.7152f, 0.0722f);

// MARK: Hashes

static inline float hash11(float p) {
    p = fract(p * 0.1031f);
    p *= p + 33.33f;
    p *= p + p;
    return fract(p);
}
static inline float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031f);
    p3 += dot(p3, p3.yzx + 33.33f);
    return fract((p3.x + p3.y) * p3.z);
}
static inline float2 hash22(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031f, 0.1030f, 0.0973f));
    p3 += dot(p3, p3.yzx + 33.33f);
    return fract((p3.xx + p3.yz) * p3.zy);
}
static inline float3 hash33(float3 p) {
    p = fract(p * float3(0.1031f, 0.1030f, 0.0973f));
    p += dot(p, p.yxz + 33.33f);
    return fract((p.xxy + p.yxx) * p.zyx);
}

// MARK: Camera

static inline float3 ray(float2 scene, constant SolarUniforms &u) {
    return normalize(float3(scene.x - u.stage.x * 0.5f, u.stage.z - scene.y, u.stage.w));
}
/// Scene px of a direction or position in front of the camera.
static inline float2 project(float3 p, constant SolarUniforms &u) {
    return float2(u.stage.x * 0.5f + p.x / p.z * u.stage.w, u.stage.z - p.y / p.z * u.stage.w);
}
static inline float4 clip(float2 scene, float depth, constant SolarUniforms &u) {
    float2 uv = float2(scene.x, scene.y - u.view.z) / u.view.xy;
    return float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, depth, 1.0f);
}
/// Depth for a distance in metres; reversed so far things keep precision.
static inline float depthFor(float distance) { return saturate(2.0f / max(distance, 2.0f)); }

// MARK: Light

/// Henyey-Greenstein.
static inline float hg(float c, float g) {
    float g2 = g * g;
    return (1.0f - g2) / (4.0f * pi * pow(max(1.0f + g2 - 2.0f * g * c, 1e-4f), 1.5f));
}
/// Aerosol phase: a broad haze lobe and a tight aureole around the light.
static inline float aerosolPhase(float c) {
    return hg(c, 0.76f) * 0.82f + hg(c, 0.955f) * 0.18f;
}

static inline float3 srgb(float3 linear) {
    return select(1.055f * pow(max(linear, 0.0f), float3(1.0f / 2.4f)) - 0.055f, 12.92f * linear, linear <= 0.0031308f);
}

/// AgX (Troy Sobotka) in Benjamin Wrensch's polynomial form, with a slightly
/// punchier look. Bright sunset light rolls to pale gold instead of clipping.
static inline float3 filmic(float3 color) {
    const float3x3 inset = float3x3(float3(0.842479062253094f, 0.0423282422610123f, 0.0423756549057051f),
                                    float3(0.0784335999999992f, 0.878468636469772f, 0.0784336f),
                                    float3(0.0792237451477643f, 0.0791661274605434f, 0.879142973793104f));
    const float3x3 outset = float3x3(float3(1.19687900512017f, -0.0528968517574562f, -0.0529716355144438f),
                                     float3(-0.0980208811401368f, 1.15190312990417f, -0.0980434501171241f),
                                     float3(-0.0990297440797205f, -0.0989611768448433f, 1.15107367264116f));
    float3 x = inset * max(color, 1e-7f);
    x = saturate((log2(max(x, 1e-7f)) + 12.47393f) / 16.5f);
    float3 x2 = x * x, x4 = x2 * x2;
    x = 15.5f * x4 * x2 - 40.14f * x4 * x + 31.96f * x4 - 6.868f * x2 * x + 0.4298f * x2 + 0.1191f * x - 0.00232f;
    // Look: a touch of contrast and saturation.
    x = pow(max(x, 0.0f), float3(1.22f));
    float l = dot(x, luma);
    x = l + (x - l) * 1.5f;
    return saturate(outset * x);
}

/// Effects blend plusLighter on dark themes and multiply on light ones, where
/// lifting toward white keeps the text clear.
static inline float3 themed(float3 display, constant SolarUniforms &u) {
    return u.composition.z > 0.5f ? mix(float3(1.0f), saturate(display * 0.92f + 0.04f), 0.80f) : display;
}

/// 0 behind the text, 1 in the band of water below its last row.
static inline float clearOfText(float sceneY, constant SolarUniforms &u) {
    float span = max(u.stage.y - u.stage.z, 1.0f);
    return smoothstep(0.05f, 0.80f, (sceneY - u.stage.z) / span);
}
/// Opacity over the terminal: the open water holds more of the picture than
/// the sky behind the text.
static inline float coverage(float sceneY, constant SolarUniforms &u) {
    return mix(u.composition.x, u.composition.y, clearOfText(sceneY, u));
}

/// Opacity for the sun, the moon, and glitter: a step above the scene round
/// them, never more, so turning the effect down turns them down as well.
static inline float highlight(float alpha) {
    float a = alpha * 1.65f, b = a * a;
    return a / sqrt(sqrt(1.0f + b * b));
}
/// Opacity for stars and meteors, which are too small to be in the way.
static inline float pinpoint(float alpha) { return min(alpha * mix(2.7f, 1.0f, alpha), 1.0f); }

/// Distance from the sun's centre in radii, the disc being squashed near the
/// horizon by refraction as the real one is.
static inline float2 fromSun(float2 scene, constant SolarUniforms &u) {
    float radius = max(u.sunDisc.z, 1.0f);
    float low = saturate(1.0f - (u.stage.z - u.sunDisc.y) / (radius * 5.0f));
    return (scene - u.sunDisc.xy) / (radius * float2(1.0f, 1.0f - 0.13f * low * low));
}

/// Rounds light added over the scene to whole steps by chance, so a faint glow
/// thins out instead of falling in rings. Exactly nothing stays nothing.
static inline float3 settled(float3 rgb, float2 pixel) {
    return floor(rgb * 255.0f + hash12(pixel + 23.7f)) / 255.0f;
}

/// Scene radiance to premultiplied output, with a one-step triangular dither.
static inline half4 present(float3 radiance, float2 pixel, float sceneY, constant SolarUniforms &u) {
    float3 display = themed(filmic(radiance * u.sunLight.w), u);
    float alpha = coverage(sceneY, u);
    if (u.composition.z < 0.5f) {
        float punch = smoothstep(0.78f, 0.97f, dot(display, luma));
        if (sceneY > u.stage.z) {
            // Glitter behind the last rows would fight the prompt.
            punch *= mix(0.6f, 1.0f, clearOfText(sceneY, u));
        } else {
            // In the sky only the sun, with its glow a step below it so the disc
            // still shows, and dying away too gently to leave an edge of its own.
            float r = length(fromSun(float2(pixel.x, sceneY), u)), soft = 1.3f / max(u.sunDisc.z, 1.0f), away = max(r - 1.0f, 0.0f);
            punch *= mix(0.42f * exp(-0.45f * away * away), 1.0f, smoothstep(1.0f + soft, 1.0f - soft, r)) * u.sunDisc.w;
        }
        alpha = mix(alpha, highlight(alpha), punch);
        // White turned down is grey; sunlight turned down is still warm, and gold when low.
        float day = smoothstep(-0.02f, 0.05f, u.sun.w);
        float3 warmth = mix(float3(1.0f, 0.74f, 0.42f), float3(1.0f, 0.93f, 0.79f), smoothstep(0.02f, 0.30f, u.sun.w));
        display *= mix(float3(1.0f), warmth, punch * day * (1.0f - alpha));
    }
    float noise = hash12(pixel) + hash12(pixel + 71.3f) - 1.0f;
    float dither = noise * saturate(alpha * 32.0f) / 255.0f;
    float3 rgb = display * alpha + dither;
    // Opacity carries the same dither, or white would show its steps. Multiplied
    // into a light theme the two would cancel, so there only the colour does.
    if (u.composition.z < 0.5f) alpha += dither;
    return half4(half3(clamp(rgb, 0.0f, alpha)), half(alpha));
}

// MARK: Sky lookups

/// Sky-view table coordinates: azimuth from the light, altitude with most of
/// the rows near the horizon.
static inline float2 skyUV(float3 d, float3 light) {
    float2 a = normalize(d.xz + float2(0.0f, 1e-5f)), b = normalize(light.xz + float2(0.0f, 1e-5f));
    float azimuth = acos(clamp(dot(a, b), -1.0f, 1.0f)) / pi;
    float altitude = sqrt(saturate(asin(clamp(d.y, 0.0f, 1.0f)) / (pi * 0.5f)));
    return float2(mix(0.5f / 128.0f, 1.0f - 0.5f / 128.0f, azimuth), mix(0.5f / 128.0f, 1.0f - 0.5f / 128.0f, altitude));
}

// MARK: Clouds

constexpr constant float2 cloudOverscan = float2(1.24f, 1.12f);

/// Texture position of a cloud keyframe for a point on the plane one unit up.
static inline float2 cloudUV(float2 plane, constant SolarUniforms &u) {
    float2 offset = float2(plane.x, 1.0f) / max(plane.y, 0.05f) * u.cloudCamera.z;
    return float2(0.5f + offset.x / (u.cloudCamera.x * cloudOverscan.x), 1.0f - offset.y / (u.cloudCamera.y * cloudOverscan.y));
}
/// The inverse, for painting a keyframe.
static inline float3 cloudRay(float2 uv, constant SolarUniforms &u) {
    return normalize(float3((uv.x - 0.5f) * u.cloudCamera.x * cloudOverscan.x, (1.0f - uv.y) * u.cloudCamera.y * cloudOverscan.y,
                            u.cloudCamera.z));
}

/// Clouds as light received rather than final colour, so they follow the sun's
/// colour between keyframes: r key light on cumulus, g key light on cirrus,
/// b ambient, a opacity. Every layer drifts at the same angular rate, which
/// makes one plane's reprojection exact for all of them.
static inline float4 clouds(float3 d, constant SolarUniforms &u, texture2d<float> a, texture2d<float> b) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 plane = d.xz / max(d.y, 0.0025f);
    float4 now = a.sample(s, cloudUV(plane - u.cloudShift.xy, u));
    if (u.cloudCamera.w > 0.0f) now = mix(now, b.sample(s, cloudUV(plane - u.cloudShift.zw, u)), u.cloudCamera.w);
    return now * smoothstep(0.0f, 0.004f, d.y) * u.cirrusLight.w;
}
/// Share of a point light seen through cloud. Even thin cloud scatters most of
/// the disc away, and far cloud is denser than its hazed opacity says.
static inline float throughCloud(float alpha) { return 1.0f - smoothstep(0.06f, 0.52f, alpha); }
static inline float3 cloudColor(float4 c, constant SolarUniforms &u) {
    return c.r * u.cloudLight.rgb + c.g * u.cirrusLight.rgb + c.b * u.skyLight.rgb;
}

// MARK: Weather

/// Sky colour under a deck, in fog, and behind falling rain or snow.
static inline float3 weathered(float3 color, float2 scene, float3 d, constant SolarUniforms &u, texture3d<float> noise) {
    float overcast = u.weather.x, fog = u.weather.y, fall = saturate(u.weather.z + u.weather.w);
    if (overcast + fog + fall < 0.002f) return color;
    constexpr sampler s(coord::normalized, address::repeat, filter::linear);
    float3 grey = u.skyLight.rgb;
    // Whatever shows under or between the clouds has lost its colour.
    float shown = dot(color, luma), dull = max(dot(grey, luma), 1e-6f);
    float3 leaden = min(shown, dull * 1.5f) * float3(0.95f, 0.98f, 1.03f);
    color = mix(color, leaden, overcast * 0.82f);
    float low = exp(-max(d.y, 0.0f) * 7.0f);
    if (fall > 0.0f) {
        // Soft shafts under the far cloud, leaning with the wind.
        float2 p = scene / u.stage.w;
        float lean = p.x + p.y * 0.30f;
        float cell = noise.sample(s, float3(lean * 0.34f - u.clock.y * 0.0007f, 0.10f, 0.41f)).b;
        float veil = noise.sample(s, float3(lean * 1.7f, p.y * 0.22f - u.clock.y * 0.012f, 0.77f)).b;
        float curtain = smoothstep(0.42f, 0.70f, cell + (veil - 0.5f) * 0.28f) * exp(-max(d.y, 0.0f) * 5.5f) * smoothstep(0.0f, 0.03f, d.y + 0.02f);
        color = mix(color, grey * mix(0.70f, 1.30f, u.weather.w), saturate((curtain * 0.62f + low * 0.55f) * fall));
    }
    if (fog > 0.0f) {
        float bank = noise.sample(s, float3(scene.x / u.stage.w * 0.42f + u.clock.y * 0.0016f, scene.y / u.stage.w * 0.9f, u.clock.y * 0.0009f)).b;
        color = mix(color, grey * 1.35f, saturate(fog * (0.66f + 0.80f * low) * (0.78f + 0.44f * bank)));
    }
    return color;
}

/// Lightning in the deck, lighting it unevenly round the stroke.
static inline float3 lightning(float2 scene, float cover, constant SolarUniforms &u, texture3d<float> noise) {
    if (u.flash.z <= 0.0f) return 0.0f;
    constexpr sampler s(coord::normalized, address::repeat, filter::linear);
    float2 away = (scene - u.flash.xy) / u.stage.z;
    float mass = noise.sample(s, float3(scene / u.stage.w * float2(0.9f, 1.3f), 0.83f)).b;
    float glow = exp(-length(away * float2(1.0f, 1.5f)) / 0.20f) * (0.15f + 1.7f * mass * mass);
    return float3(0.70f, 0.76f, 1.0f) * u.flash.z * (glow * (0.15f + 0.85f * cover) + 0.05f);
}

} // namespace solar
