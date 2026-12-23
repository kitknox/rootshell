// SolarClouds.metal
// rootshell
// The Solar scene's clouds. A keyframe is ray marched at offline quality, a
// tile at a time over many frames, then only reprojected and blended with the
// next one while the scene plays.

#include "SolarShared.h"
using namespace solar;

constexpr sampler volumeSampler(coord::normalized, address::repeat, filter::linear);

// MARK: - Noise volumes

static float3 wrapped(float3 cell, float period) { return cell - period * floor(cell / period); }

static float worley(float3 p, float period) {
    float3 q = p * period, cell = floor(q), f = fract(q);
    float best = 1.0f;
    for (int z = -1; z <= 1; ++z)
    for (int y = -1; y <= 1; ++y)
    for (int x = -1; x <= 1; ++x) {
        float3 o = float3(x, y, z);
        float3 r = o + hash33(wrapped(cell + o, period) + 0.5f) - f;
        best = min(best, dot(r, r));
    }
    return 1.0f - saturate(sqrt(best));
}
static float gradientAt(float3 cell, float3 corner, float3 f, float period) {
    float3 g = hash33(wrapped(cell + corner, period) + 0.37f) * 2.0f - 1.0f;
    return dot(g / max(length(g), 1e-3f), f - corner);
}
static float perlin(float3 p, float period) {
    float3 q = p * period, i = floor(q), f = fract(q);
    float3 w = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
    float n000 = gradientAt(i, float3(0, 0, 0), f, period), n100 = gradientAt(i, float3(1, 0, 0), f, period);
    float n010 = gradientAt(i, float3(0, 1, 0), f, period), n110 = gradientAt(i, float3(1, 1, 0), f, period);
    float n001 = gradientAt(i, float3(0, 0, 1), f, period), n101 = gradientAt(i, float3(1, 0, 1), f, period);
    float n011 = gradientAt(i, float3(0, 1, 1), f, period), n111 = gradientAt(i, float3(1, 1, 1), f, period);
    return mix(mix(mix(n000, n100, w.x), mix(n010, n110, w.x), w.y),
               mix(mix(n001, n101, w.x), mix(n011, n111, w.x), w.y), w.z);
}
static float perlinFBM(float3 p, float period, int octaves) {
    float sum = 0.0f, amplitude = 1.0f, total = 0.0f;
    for (int i = 0; i < octaves; ++i) {
        sum += perlin(p, period) * amplitude;
        total += amplitude;
        amplitude *= 0.5f;
        period *= 2.0f;
    }
    return sum / total;
}

/// r billowing Perlin-Worley, g Worley fBm, b smooth fBm, a ridged wisps.
kernel void solarShapeNoise(texture3d<float, access::write> out [[texture(0)]], uint3 gid [[thread_position_in_grid]]) {
    float3 p = (float3(gid) + 0.5f) / float(out.get_width());
    float smooth = perlinFBM(p, 4.0f, 5);
    float billow = worley(p, 4) * 0.625f + worley(p, 8) * 0.25f + worley(p, 16) * 0.125f;
    float base = saturate(smooth * 0.9f + 0.5f);
    float mixed = billow + base * (1.0f - billow);
    float fine = worley(p, 8) * 0.625f + worley(p, 16) * 0.25f + worley(p, 32) * 0.125f;
    float ridge = 0.0f, amplitude = 0.5f, period = 4.0f;
    for (int i = 0; i < 4; ++i) {
        ridge += (1.0f - abs(perlin(p + 0.31f, period)) * 2.2f) * amplitude;
        amplitude *= 0.5f;
        period *= 2.0f;
    }
    out.write(float4(saturate((mixed - 0.53f) / 0.37f), saturate((fine - 0.21f) / 0.54f),
                     saturate(smooth * 1.15f + 0.5f), saturate(ridge)), gid);
}
kernel void solarDetailNoise(texture3d<float, access::write> out [[texture(0)]], uint3 gid [[thread_position_in_grid]]) {
    float3 p = (float3(gid) + 0.5f) / float(out.get_width());
    float fine = worley(p, 4) * 0.625f + worley(p, 8) * 0.25f + worley(p, 16) * 0.125f;
    float curl = perlinFBM(p + 0.17f, 4.0f, 3) * 1.2f + 0.5f;
    out.write(float4(saturate((fine - 0.22f) / 0.53f), saturate(curl), 0.0f, 1.0f), gid);
}

// MARK: - Cumulus

struct Field {
    float2 drift;
    float evolve, seed, cover, thickness, base, stratus;
    float real;         // 1 when the weather sets the cover, which then has to be even
    float extinction;   // per km at full density
};

/// Height above the sea on a round earth, so the deck sinks to the horizon.
static float heightAt(float3 p) { return length(p + float3(0.0f, earth, 0.0f)) - earth; }

static float cumulus(float3 p, float height, thread const Field &f, texture3d<float> shape, texture3d<float> detail, int fineness) {
    float h = (height - f.base) / f.thickness;
    if (h <= 0.0f || h >= 1.0f) return 0.0f;
    float2 xz = p.xz - f.drift;
    // Streets and clusters: where the air rises at all.
    float2 field = shape.sample(volumeSampler, float3(xz * mix(0.0175f, 0.040f, f.real), f.seed)).bg;
    // Left to itself the sky stays mostly open overhead; the show is lower down, behind the horizon.
    float cover = f.cover * mix(mix(0.62f, 1.0f, smoothstep(0.55f, 0.85f, f.cover)), 1.0f, max(f.real, smoothstep(3.0f, 11.0f, p.z)));
    float region = saturate((field.x * 0.8f + field.y * 0.2f - (1.0f - cover)) / 0.30f);
    if (region <= 0.0f) return 0.0f;
    float3 q = float3(xz.x, height, xz.y);
    float2 n = shape.sample(volumeSampler, q * float3(0.125f, 0.16f, 0.125f) + float3(0.0f, f.evolve, f.seed * 3.0f)).rg;
    float body = n.x * 0.66f + n.y * 0.34f;
    // Strong cells tower, weak ones stay flat; every base is level.
    float tall = mix(0.24f, 1.0f, region * region);
    float top = 1.0f - smoothstep(0.18f * tall, tall, h);
    // A sheet fills in the gaps between its heaps and levels their tops.
    top = mix(top, 1.0f - smoothstep(0.45f, 1.0f, h), f.stratus);
    float density = body - (1.0f - region * 0.84f * top) + 0.30f * f.stratus * region * top;
    if (density <= -0.02f) return 0.0f;
    if (fineness > 0) {
        // Cauliflower on top, torn wisps under the base, at two scales.
        float billow = saturate(h * 7.0f);
        float2 e = detail.sample(volumeSampler, q * 0.85f + float3(0.0f, f.evolve * 4.0f, 0.0f)).rg;
        density -= mix(e.x, 1.0f - e.x, billow) * 0.20f;
        if (fineness > 1) {
            float2 g = detail.sample(volumeSampler, q * 2.7f + float3(e.g * 0.10f, f.evolve * 9.0f, 0.0f)).rg;
            density -= mix(g.x, 1.0f - g.x, billow) * 0.100f;
            if (fineness > 2) density -= (1.0f - detail.sample(volumeSampler, q * 7.9f + float3(0.0f, f.evolve * 17.0f, g.g * 0.16f)).r) * 0.034f;
        }
    } else {
        density -= 0.17f;
    }
    return saturate(density * 7.5f) * smoothstep(0.0f, 0.06f, h);
}

struct CloudSample { float key; float cirrus; float ambient; float alpha; };

static CloudSample marchCumulus(float3 d, float jitter, float3 key, thread const Field &f,
                                texture3d<float> shape, texture3d<float> detail) {
    CloudSample out = { 0.0f, 0.0f, 0.0f, 0.0f };
    float R = earth;
    float b = R * d.y;
    float t0 = sqrt(b * b + 2.0f * R * f.base + f.base * f.base) - b;
    float topHeight = f.base + f.thickness;
    float t1 = sqrt(b * b + 2.0f * R * topHeight + topHeight * topHeight) - b;
    if (t0 > 90.0f) return out;
    t1 = min(t1, t0 + 22.0f);
    const int steps = 56;
    float dt = (t1 - t0) / float(steps);
    float cosKey = dot(d, key);
    // Wide forward lobe, tight silver lining, and a little back scatter.
    float phase = hg(cosKey, 0.60f) * 0.66f + hg(cosKey, 0.86f) * 0.04f + hg(cosKey, -0.25f) * 0.30f;
    float through = 1.0f, direct = 0.0f, ambient = 0.0f, reach = 0.0f, weight = 0.0f;
    const float sigma = f.extinction;
    for (int i = 0; i < steps && through > 0.015f; ++i) {
        float t = t0 + (float(i) + jitter) * dt;
        float3 p = d * t;
        float height = heightAt(p);
        float density = cumulus(p, height, f, shape, detail, t < 12.0f ? 3 : (t < 34.0f ? 2 : 1));
        if (density <= 0.001f) continue;
        float extinction = density * sigma;
        // Towards the light, with growing strides.
        float depth = 0.0f, stride = 0.030f;
        float3 q = p;
        for (int j = 0; j < 5; ++j) {
            q += key * stride;
            depth += cumulus(q, heightAt(q), f, shape, detail, j == 0 ? 2 : (j < 3 ? 1 : 0)) * sigma * stride;
            stride *= 1.85f;
        }
        // Octaves of multiple scattering keep thick cloud luminous.
        float beer = exp(-depth) + 0.42f * exp(-depth * 0.28f) + 0.16f * exp(-depth * 0.07f);
        float powder = 1.0f - 0.72f * exp(-extinction * 0.10f - depth * 0.6f);
        float h = saturate((height - f.base) / f.thickness);
        float stepThrough = exp(-extinction * dt);
        float seen = through * (1.0f - stepThrough);
        direct += seen * beer * mix(powder, 1.0f, saturate(cosKey)) * mix(phase, 1.0f / (4.0f * pi), saturate(depth * 0.12f));
        ambient += seen * (0.30f + 0.70f * smoothstep(0.0f, 0.75f, h)) * (1.0f - 0.45f * density);
        reach += seen * t;
        weight += seen;
        through *= stepThrough;
    }
    float alpha = 1.0f - through;
    if (alpha <= 0.0f) return out;
    float distance = reach / max(weight, 1e-4f);
    // Far cloud sinks into the sky behind it: keep only what the air lets through.
    float clear = exp(-distance / 38.0f) * (1.0f - smoothstep(55.0f, 90.0f, t0));
    if (f.stratus > 0.0f) {
        // The underside of a deck: broad rolls and torn, darker scud.
        float2 at = (d.xz * distance - f.drift);
        float rolls = shape.sample(volumeSampler, float3(at * float2(0.050f, 0.085f), f.seed + 0.21f)).b;
        float scud = shape.sample(volumeSampler, float3(at * 0.21f, f.seed + 0.63f)).r;
        float shade = mix(1.0f, 0.42f + 1.05f * smoothstep(0.22f, 0.80f, rolls * 0.68f + scud * 0.32f), f.stratus * 0.85f);
        direct *= shade;
        ambient *= shade;
    }
    out.key = direct * clear;
    out.ambient = ambient * clear;
    out.alpha = alpha * clear;
    return out;
}

// MARK: - High cloud

/// Cirrus combed out by the wind, and rippled altocumulus below it.
static CloudSample highCloud(float3 d, float3 key, constant SolarUniforms &u, thread const Field &f,
                             texture3d<float> shape, texture3d<float> detail) {
    CloudSample out = { 0.0f, 0.0f, 0.0f, 0.0f };
    float cosKey = dot(d, key);
    float b = earth * d.y;
    float through = 1.0f;
    float mid = u.cloudShape.z;
    if (mid > 0.0f) {
        const float height = 4.2f;
        float t = sqrt(b * b + 2.0f * earth * height) - b;
        float2 w = (d.xz * t - f.drift * height / f.base);
        float patch = shape.sample(volumeSampler, float3(w * mix(0.0125f, 0.021f, f.real) + 0.4f, f.seed + 0.27f)).b;
        float field = saturate((patch - (1.0f - mid)) / 0.30f);
        if (field > 0.0f) {
            float2 warp = shape.sample(volumeSampler, float3(w * 0.05f, 0.61f)).bg - 0.5f;
            float2 q = w + warp * 1.6f;
            float cells = detail.sample(volumeSampler, float3(q * float2(0.20f, 0.42f), 0.29f + f.evolve * 2.0f)).r;
            float fine = detail.sample(volumeSampler, float3(q * float2(0.9f, 1.3f), 0.73f)).r;
            float far = smoothstep(14.0f, 50.0f, t);
            float c = mix(smoothstep(0.34f, 0.72f, cells * 0.78f + fine * 0.22f), 0.45f, far);
            // Altostratus: the cells close up and only their texture is left.
            c = mix(c, 0.70f + 0.30f * c, u.cloudForm.w) * field;
            float thick = c * 1.9f;
            float shade = exp(-thick * 0.75f);
            float alpha = (1.0f - exp(-thick)) * exp(-t / 75.0f) * smoothstep(0.01f, 0.07f, d.y);
            float phase = hg(cosKey, 0.66f) * 0.7f + hg(cosKey, -0.2f) * 0.3f;
            out.cirrus += alpha * phase * (0.35f + 0.85f * shade);
            out.ambient += alpha * 0.62f;
            through *= 1.0f - alpha;
        }
    }
    float high = u.cloudShape.w;
    if (high > 0.0f) {
        const float height = 9.0f;
        float t = sqrt(b * b + 2.0f * earth * height) - b;
        float2 w = (d.xz * t - f.drift * height / f.base);
        // Mares' tails: patches of ice combed along the wind, frayed at every scale.
        float2 along = normalize(float2(0.94f, -0.34f));
        float2 q = float2(dot(w, along), dot(w, float2(-along.y, along.x)));
        float2 swirl = shape.sample(volumeSampler, float3(q * 0.0105f, f.seed + 0.55f)).bg - 0.5f;
        q += float2(swirl.y * 5.0f, swirl.x * 9.0f);
        float veil = shape.sample(volumeSampler, float3(q * float2(0.0065f, 0.012f), f.seed + 0.13f)).b;
        float clump = shape.sample(volumeSampler, float3(q * float2(0.021f, 0.047f), 0.71f + f.evolve)).b;
        float fibre = shape.sample(volumeSampler, float3(q * float2(0.017f, 0.115f), 0.37f + f.evolve)).b;
        float hair = shape.sample(volumeSampler, float3(q * float2(0.045f, 0.37f), 0.83f)).b;
        float field = saturate((veil * 0.72f + clump * 0.28f - (1.0f - high) * 0.96f) / 0.36f);
        float strands = saturate(clump * 0.45f + fibre * 0.75f + hair * 0.42f - 0.42f);
        float c = field * (0.16f * field + 1.55f * strands * strands);
        float alpha = (1.0f - exp(-c * 0.95f)) * smoothstep(0.015f, 0.12f, d.y);
        float phase = hg(cosKey, 0.72f) * 0.55f + hg(cosKey, 0.1f) * 0.45f;
        out.cirrus += through * alpha * phase * 1.25f;
        out.ambient += through * alpha * 0.55f;
        through *= 1.0f - alpha;
    }
    out.alpha = 1.0f - through;
    return out;
}

/// Paints one tile of a keyframe. Four jittered rays a texel leave no noise.
kernel void solarCloudTile(texture2d<float, access::write> out [[texture(0)]],
                           texture3d<float> shape [[texture(1)]], texture3d<float> detail [[texture(2)]],
                           constant SolarUniforms &u [[buffer(0)]], constant uint4 &tile [[buffer(1)]],
                           uint2 tid [[thread_position_in_grid]]) {
    uint2 gid = tid + tile.xy;
    float2 size = float2(out.get_width(), out.get_height());
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    Field f;
    f.drift = u.cloudField.xy;
    f.evolve = u.cloudField.z;
    f.seed = u.cloudField.w;
    f.cover = u.cloudShape.x;
    f.thickness = u.cloudShape.y;
    f.base = u.cloudForm.x;
    f.stratus = u.hazeTint.w;
    f.real = u.cloudForm.y;
    f.extinction = mix(42.0f, mix(22.0f, 48.0f, u.cloudForm.z), f.real);
    float3 key = u.cloudLight.w > 0.5f ? u.moon.xyz : u.sun.xyz;
    float4 sum = 0.0f;
    const int rays = 4;
    float start = hash12(float2(gid) + 0.5f);
    for (int i = 0; i < rays; ++i) {
        float2 offset = float2((float(i) + 0.5f) / float(rays), fract(float(i) * 0.61803f + 0.31f));
        float3 d = cloudRay((float2(gid) + offset) / size, u);
        CloudSample high = highCloud(d, key, u, f, shape, detail);
        CloudSample low = { 0.0f, 0.0f, 0.0f, 0.0f };
        if (f.cover > 0.0f) low = marchCumulus(d, fract(start + float(i) / float(rays)), key, f, shape, detail);
        float clear = 1.0f - low.alpha;
        sum += float4(low.key + high.key * clear, low.cirrus + high.cirrus * clear,
                      low.ambient + high.ambient * clear, low.alpha + high.alpha * clear);
    }
    out.write(sum / float(rays), gid);
}
