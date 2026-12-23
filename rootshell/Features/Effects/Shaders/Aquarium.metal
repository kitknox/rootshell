// Aquarium.metal
// rootshell
// The live frame: simulated caustics, open water and its surface, the relit
// reef, light shafts, suspended particles, bloom, and theme-aware compositing.

#include "AquariumLighting.h"

vertex AQScreen aquariumScreenVertex(uint vid [[vertex_id]]) {
    float2 uv = float2((vid << 1) & 2, vid & 2);
    AQScreen out;
    out.position = float4(uv * float2(2, -2) + float2(-1, 1), 0, 1);
    out.uv = uv;
    return out;
}

// MARK: Caustics

struct AQCausticVertex { float4 position [[position]]; float2 origin; };

/// Refracts a sheet of light through a rippled, tileable water surface. Where
/// the sheet folds over itself the overlapping light adds up to bright lines.
vertex AQCausticVertex aquariumCausticVertex(uint vid [[vertex_id]], constant uint &columns [[buffer(0)]],
                                             constant AQUniforms &u [[buffer(2)]]) {
    // Whole waves per tile, and frequencies in 1/256 steps so the clock can wrap.
    constexpr float4 waves[13] = {
        float4(1, 2, 0.62f, 118), float4(-2, 1, 0.55f, 109), float4(2, 2, 0.56f, 131), float4(3, -1, 0.52f, 144),
        float4(-1, -3, 0.50f, 137), float4(-3, 2, 0.46f, 152), float4(4, 1, 0.44f, 167), float4(1, -4, 0.42f, 171),
        float4(-4, -2, 0.38f, 183), float4(3, 4, 0.38f, 196), float4(-5, 2, 0.36f, 204), float4(2, -6, 0.34f, 211),
        float4(6, 5, 0.30f, 243)
    };
    float2 p = float2(vid % columns, vid / columns) / float(columns - 1) * 1.24f - 0.12f;
    float t = u.camera.w;
    float2 bend = 0;
    for (int i = 0; i < 13; ++i) {
        float2 k = waves[i].xy * 2 * M_PI_F;
        float k2 = dot(k, k);
        bend += k / k2 * waves[i].z * cos(dot(k, p) + t * waves[i].w / 256.0f + float(i) * 2.4f);
    }
    AQCausticVertex out;
    out.origin = p;
    float2 landed = p + bend;
    out.position = float4(landed * float2(2, -2) + float2(-1, 1), 0, 1);
    return out;
}
fragment float4 aquariumCausticFragment(AQCausticVertex in [[stage_in]], constant float &size [[buffer(0)]]) {
    float2 dx = dfdx(in.origin), dy = dfdy(in.origin);
    float focus = abs(dx.x * dy.y - dx.y * dy.x) * size * size;
    return float4(min(focus, 14.0f));
}

// MARK: Water surface

/// Seen from below at a shallow angle, the surface mirrors the deep water and
/// breaks into bright slivers wherever a ripple tips toward the sky.
static float3 aqSurface(float3 dir, float3 water, thread float &cover, constant AQUniforms &u) {
    cover = 0;
    if (dir.y < 0.012f) return water;
    float distance = (aqSurfaceHeight - u.camera.y) / dir.y;
    float2 p = u.camera.xz + dir.xz * distance;
    float t = u.camera.w;
    float2 slope = 0;
    constexpr float4 ripples[7] = {
        float4(0.55f, 0.9f, 0.050f, 160), float4(-0.8f, 0.6f, 0.045f, 176), float4(1.5f, 0.8f, 0.050f, 224),
        float4(-1.2f, 1.9f, 0.046f, 240), float4(2.9f, -1.1f, 0.040f, 304), float4(1.1f, 3.3f, 0.038f, 320),
        float4(-3.9f, 2.2f, 0.030f, 384)
    };
    for (int i = 0; i < 7; ++i) {
        float2 k = ripples[i].xy;
        float soft = exp(-distance * 0.018f * length(k));
        slope += normalize(k) * ripples[i].z * soft * cos(dot(k, p) + sin(dot(k.yx, p) * 0.31f) * 1.3f + t * ripples[i].w / 256.0f + float(i));
    }
    float3 n = normalize(float3(-slope.x, -1.0f, -slope.y));
    float facing = saturate(-dot(dir, n) + 0.02f);
    // Total internal reflection ends about 41 degrees from grazing.
    float sky = smoothstep(0.145f, 0.300f, facing);
    float3 mirrored = reflect(dir, n);
    float3 deep = aqWater(normalize(mirrored * float3(1, 0.6f, 1)), u);
    float3 bright = u.lightColor.rgb * u.light.w * 0.85f + u.fill.rgb * 0.9f;
    float3 color = mix(deep * 1.12f, bright, sky);
    float3 left = aqTransmit(distance * 0.80f + 4.0f, u);
    cover = 1;
    return color * left + water * (1.0f - left);
}

// MARK: Backdrop

struct AQBackdrop { half4 color [[color(0)]]; float depth [[depth(any)]]; };

struct AQPlate { float4 ambient; float3 direct; float depth; };

static AQPlate aqReadPlate(float2 full, float2 scale, texture2d<float> ambient, texture2d<float> direct, texture2d<float> depth) {
    constexpr sampler s(coord::normalized, address::mirrored_repeat, filter::linear);
    constexpr sampler nearest(coord::normalized, address::mirrored_repeat, filter::nearest);
    float2 uv = 0.5f + (full - 0.5f) * scale;
    return { ambient.sample(s, uv), direct.sample(s, uv).rgb, depth.sample(nearest, uv).r };
}
static float3 aqRelight(AQPlate plate, float3 ray, float3 water, texture2d<float> caustics, depth2d<float> shadow, constant AQUniforms &u) {
    float3 lit = 0;
    if (plate.depth < 1.0f && dot(plate.direct, aqLuma) > 0.0004f) {
        float distance = aqViewDistance(plate.depth);
        float3 world = u.camera.xyz + ray * distance;
        float lod = saturate((distance - 11.0f) * 0.10f) * 2.6f;
        float moving = distance < 26.0f ? aqMovingShadow(world, shadow, u) : 1.0f;
        lit = plate.direct * aqCausticLight(aqCausticColor(world, caustics, lod, u), u) * moving;
    }
    return plate.ambient.rgb + lit + water * (1.0f - plate.ambient.a);
}

fragment AQBackdrop aquariumBackdropFragment(AQScreen in [[stage_in]], constant AQUniforms &u [[buffer(2)]],
                                             texture2d<float> ambient [[texture(0)]], texture2d<float> direct [[texture(1)]],
                                             texture2d<float> depth [[texture(2)]], texture2d<float> nextAmbient [[texture(3)]],
                                             texture2d<float> nextDirect [[texture(4)]], texture2d<float> nextDepth [[texture(5)]],
                                             texture2d<float> caustics [[texture(6)]], depth2d<float> shadow [[texture(7)]]) {
    float2 full = float2(in.uv.x, in.uv.y + u.frame.z);
    float3 ray = aqRay(full, u);
    float3 dir = normalize(ray);
    float cover;
    float3 water = aqSurface(dir, aqWater(dir, u), cover, u);
    AQPlate shown = aqReadPlate(full, u.plate.xy, ambient, direct, depth);
    float3 color = aqRelight(shown, ray, water, caustics, shadow, u);
    float z = shown.depth;
    if (u.blend.x > 0) {
        AQPlate next = aqReadPlate(full, u.plate.zw, nextAmbient, nextDirect, nextDepth);
        color = mix(color, aqRelight(next, ray, water, caustics, shadow, u), u.blend.x);
        if (u.blend.x > 0.5f) z = next.depth;
    }
    AQBackdrop out;
    out.color = half4(half3(color), 1);
    out.depth = z;
    return out;
}

/// The out-of-focus corals against the glass, over everything that swims.
fragment half4 aquariumGlassFragment(AQScreen in [[stage_in]], constant AQUniforms &u [[buffer(2)]],
                                     texture2d<float> shown [[texture(0)]], texture2d<float> next [[texture(1)]]) {
    constexpr sampler s(coord::normalized, address::mirrored_repeat, filter::linear);
    float2 full = float2(in.uv.x, in.uv.y + u.frame.z) - 0.5f;
    float4 color = shown.sample(s, 0.5f + full * u.plate.xy);
    if (u.blend.x > 0) color = mix(color, next.sample(s, 0.5f + full * u.plate.zw), u.blend.x);
    return half4(color);
}

// MARK: Light shafts

/// Marches through the water adding the light each point receives from the
/// rippling surface above it. Drawn small; the composite softens it.
fragment half4 aquariumShaftFragment(AQScreen in [[stage_in]], constant AQUniforms &u [[buffer(2)]],
                                     texture2d<float> depth [[texture(0)]], texture2d<float> caustics [[texture(1)]]) {
    constexpr sampler nearest(coord::normalized, address::mirrored_repeat, filter::nearest);
    constexpr sampler s(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
    float2 full = float2(in.uv.x, in.uv.y + u.frame.z);
    float3 ray = aqRay(full, u);
    float z = depth.sample(nearest, 0.5f + (full - 0.5f) * u.plate.xy).r;
    float end = min(z < 1.0f ? aqViewDistance(z) : 34.0f, 34.0f);
    float start = 8.5f;
    if (end <= start) return 0;
    const int steps = 22;
    // A 4x4 ordered pattern; the composite averages exactly 4x4 texels of it away.
    constexpr float order[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
    uint2 cell = uint2(in.position.xy) & 3;
    float jitter = (order[cell.y * 4 + cell.x] + 0.5f) / 16.0f;
    float stride = (end - start) / steps;
    float sum = 0;
    for (int i = 0; i < steps; ++i) {
        float d = start + (float(i) + jitter) * stride;
        float3 p = u.camera.xyz + ray * d;
        float under = aqSurfaceHeight - p.y;
        if (under <= 0) continue;
        float2 at = aqSurfacePoint(p, u.light.xyz) / (aqCausticTile * 2.6f);
        float beam = caustics.sample(s, at, level(3.6f)).r;
        beam *= caustics.sample(s, at * 0.37f + 0.21f, level(4.0f)).r;
        // The mean is even haze, which the water color already holds.
        sum += max(min(beam, 3.2f) - 0.80f, 0.0f) * smoothstep(0.0f, 1.4f, under) * exp(-under * 0.21f)
             * exp(-(d - start) * (0.030f + u.water.w * 0.55f));
    }
    float forward = 0.65f + 0.7f * pow(saturate(dot(normalize(ray), normalize(float3(u.light.x, 0.5f, -1.0f)))), 3.0f);
    float amount = sum * stride * forward * u.fill.w * 0.0115f;
    return half4(half3((u.lightColor.rgb * 0.75f + u.water.rgb * 0.9f) * u.light.w * amount), 1);
}

/// Averages every 4x4 block of the ordered pattern, which cancels it exactly.
fragment half4 aquariumShaftSoften(AQScreen in [[stage_in]], texture2d<half> source [[texture(0)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 px = 1.0f / float2(source.get_width(), source.get_height());
    half3 sum = 0;
    // Bilinear taps on texel corners each cover four texels.
    for (int y = 0; y < 2; ++y) for (int x = 0; x < 2; ++x)
        sum += source.sample(s, in.uv + (float2(x, y) * 2.0f - 0.5f) * px).rgb * half(0.25f);
    return half4(sum, 1);
}

// MARK: Particles

struct AQParticle {
    float4 position [[position]];
    float2 uv;
    float3 world;
    float4 look [[flat]];   // kind, opacity, glint, softness
};

/// Camera-facing marine snow and bubbles. Specks catch the shafts they drift through.
vertex AQParticle aquariumParticleVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                         const device AQInstance *instances [[buffer(1)]], constant AQUniforms &u [[buffer(2)]],
                                         texture2d<float> caustics [[texture(0)]]) {
    AQInstance it = instances[iid];
    float2 corner = float2(vid & 1, vid >> 1) * 2.0f - 1.0f;
    float3 center = it.model[3].xyz;
    float size = it.model[0].x;
    float distance = length(center - u.camera.xyz);
    bool bubble = it.parameters.x < 8.5f;
    // Specks off the focus plane spread out and dim, as a lens would show them.
    float blur = bubble ? 0.0f : abs(1.0f / distance - 1.0f / 16.0f) * 0.52f;
    float spread = size + blur * size * 9.0f;
    float2 stretch = bubble ? float2(1.0f + it.detail.x, 1.0f - it.detail.x) : float2(1);
    AQParticle out;
    out.world = center + float3(1, 0, 0) * corner.x * spread * stretch.x + aqUp * corner.y * spread * stretch.y;
    out.position = u.viewProjection * float4(out.world, 1);
    out.uv = corner;
    float glint = bubble ? 1.0f : aqCaustic(center, caustics, 2.0f, u);
    float thin = (size * size) / (spread * spread);
    out.look = float4(it.parameters.x, it.detail.w * (bubble ? 1.0f : thin), glint, saturate(blur * 9.0f));
    return out;
}
fragment half4 aquariumParticleFragment(AQParticle in [[stage_in]], constant AQUniforms &u [[buffer(2)]]) {
    float r2 = dot(in.uv, in.uv);
    if (r2 > 1) discard_fragment();
    float3 left = aqTransmit(length(in.world - u.camera.xyz), u);
    float alpha;
    float3 color;
    if (in.look.x < 8.5f) {
        // A bubble bends the view behind it and mirrors the surface at its rim.
        float z = sqrt(1.0f - r2);
        float3 n = normalize(float3(in.uv.x, in.uv.y, z));
        float3 v = float3(0, 0, 1);
        float fresnel = pow(1.0f - z, 2.6f);
        float3 r = reflect(-v, n);
        float3 mirror = aqEnvironment(normalize(float3(r.x, r.y, r.z * 0.4f)), u);
        float glint = smoothstep(0.965f, 0.992f, dot(n, normalize(float3(-0.42f + u.light.x * 0.4f, 0.72f, 0.55f))));
        float back = smoothstep(0.90f, 0.985f, dot(n, normalize(float3(0.38f, -0.66f, 0.62f))));
        float edge = 1.0f - smoothstep(0.90f, 1.0f, r2);
        alpha = saturate(fresnel * 0.85f + 0.05f) * edge;
        color = mirror * (0.55f + 0.9f * fresnel) * alpha + (u.lightColor.rgb * u.light.w) * (glint * 1.5f + back * 0.28f) * edge;
        alpha = saturate(alpha + glint * 0.8f) * in.look.y;
        color *= in.look.y;
    } else {
        float soft = mix(exp(-r2 * 5.0f), 1.0f - smoothstep(0.55f, 1.0f, sqrt(r2)), in.look.w);
        alpha = soft * in.look.y;
        color = (u.lightColor.rgb * u.light.w * (0.08f + 0.26f * min(in.look.z, 2.2f)) + u.fill.rgb * 0.35f) * alpha;
    }
    return half4(half3(color * left), half(alpha));
}

// MARK: Bloom

fragment half4 aquariumBloomThreshold(AQScreen in [[stage_in]], texture2d<half> source [[texture(0)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 pixel = 1.0f / float2(source.get_width(), source.get_height());
    float3 color = 0;
    for (int y = -1; y <= 1; y += 2) for (int x = -1; x <= 1; x += 2)
        color += float3(source.sample(s, in.uv + float2(x, y) * pixel * 1.1f).rgb) * 0.25f;
    float peak = max(color.r, max(color.g, color.b));
    return half4(half3(color * smoothstep(0.55f, 1.5f, peak)), 1);
}
fragment half4 aquariumBloomBlur(AQScreen in [[stage_in]], texture2d<half> source [[texture(0)]],
                                constant float4 &direction [[buffer(0)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 offset = direction.xy;
    half3 color = source.sample(s, in.uv).rgb * half(0.227027f);
    color += (source.sample(s, in.uv + offset * 1.384615f).rgb + source.sample(s, in.uv - offset * 1.384615f).rgb) * half(0.316216f);
    color += (source.sample(s, in.uv + offset * 3.230769f).rgb + source.sample(s, in.uv - offset * 3.230769f).rgb) * half(0.070270f);
    return half4(color, 1);
}

// MARK: Composite

/// Filmic curve with a gentle shoulder, so lit corals keep their color.
static float3 aqToneMap(float3 x) {
    x *= 0.92f;
    return saturate((x * (2.51f * x + 0.03f)) / (x * (2.43f * x + 0.59f) + 0.14f));
}
static float3 aqSRGB(float3 linear) {
    return select(1.055f * pow(max(linear, 0.0f), float3(1.0f / 2.4f)) - 0.055f, 12.92f * linear, linear <= 0.0031308f);
}

fragment half4 aquariumComposite(AQScreen in [[stage_in]], constant AQUniforms &u [[buffer(2)]],
                                 texture2d<half> scene [[texture(0)]], texture2d<half> bloom [[texture(1)]],
                                 texture2d<half> shafts [[texture(2)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    float4 lit = float4(scene.sample(s, uv));
    float3 color = lit.rgb;
    float3 beams = float3(shafts.sample(s, uv).rgb) * lit.a;
    color += beams;
    color += float3(bloom.sample(s, uv).rgb) * u.grade.z * 0.70f;
    color = aqSRGB(aqToneMap(color * exp2(u.grade.x)));
    float luminance = dot(color, aqLuma);
    color = max(mix(float3(luminance), color, u.grade.y), 0.0f);
    float2 tank = float2(uv.x, uv.y / max(u.blend.y, 0.2f));
    color *= 1.0f - smoothstep(0.34f, 0.88f, length((tank - 0.5f) * float2(0.82f, 1.0f))) * 0.34f;
    // RootShell uses plusLighter on dark themes and multiply on light themes.
    // Neutral black/white and premultiplied alpha keep both paths predictable.
    if (u.composition.z > 0.5f) {
        // Multiplying onto paper mutes color, most of all blue onto cream.
        color = max(mix(float3(dot(color, aqLuma)), color, 1.45f), 0.0f);
        color = mix(float3(1), saturate(color * 0.88f + 0.035f), 0.82f);
    }
    float2 middle = (tank - float2(0.48f, 0.42f)) * float2(2.0f, 1.65f);
    float quiet = exp(-dot(middle, middle) * 2.0f);
    float alpha = u.composition.x * (1.0f - u.composition.y * quiet * 0.78f) * u.grade.w;
    // Triangular dither avoids banding in dark water; never adds noise to text.
    float dither = (aqHash(in.position.xy) + aqHash(in.position.xy + 71.3f) - 1.0f) / 255.0f;
    color = saturate(color * alpha + dither);
    return half4(half3(min(color, alpha)), half(alpha));
}
