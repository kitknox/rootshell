// SolarWater.metal
// rootshell
// The Solar scene's sea. A wind spectrum is animated and transformed with
// four small FFTs a frame, each covering its own band of wavelengths. Slopes
// keep their variance down the mip chain, so waves too small to see still
// spread the reflection and the glitter by the right amount.

#include "SolarShared.h"
using namespace solar;

constant uint waveSize = 128;
constant float gravity = 9.81f;
constant float choppiness = 1.15f;

struct WaveParams {
    float4 cascades;   // patch sizes (m)
    float4 wind;       // direction xz, speed (m/s), swell height
    float4 step;       // time (s), dt (s), foam decay, seed
};

// Each patch lies at its own angle. Square to the view, its repeats would stack
// into columns up the middle of the picture.
constant float2 patchTurn[4] = {   // cos, sin
    float2(0.9211f, 0.3894f), float2(0.5328f, 0.8463f), float2(-0.2392f, 0.9710f), float2(-0.8628f, 0.5055f),
};
static float2 toPatch(float2 v, uint i) { float2 r = patchTurn[i]; return float2(r.x * v.x + r.y * v.y, r.x * v.y - r.y * v.x); }
static float2 fromPatch(float2 v, uint i) { float2 r = patchTurn[i]; return float2(r.x * v.x - r.y * v.y, r.y * v.x + r.x * v.y); }

static float2 cmul(float2 a, float2 b) { return float2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x); }
static float omegaFor(float k) { return sqrt(gravity * k * (1.0f + k * k / (370.0f * 370.0f))); }
static float2 waveVector(uint2 index, float patch) {
    int2 n = int2(index);
    n = select(n, n - int(waveSize), n >= int(waveSize / 2));
    return float2(n) * (2.0f * pi / patch);
}

// MARK: - Spectrum

static float2 gaussian(float2 u) {
    float r = sqrt(-2.0f * log(max(u.x, 1e-6f)));
    return r * float2(cos(2.0f * pi * u.y), sin(2.0f * pi * u.y));
}

/// Wave energy for a wave vector: a wind sea (JONSWAP) and an old swell.
static float energy(float2 kv, constant WaveParams &p) {
    float k = length(kv);
    if (k < 1e-5f) return 0.0f;
    float omega = omegaFor(k);
    float slopeOmega = gravity * (1.0f + 3.0f * k * k / (370.0f * 370.0f)) / (2.0f * omega);
    float U = max(p.wind.z, 0.5f);
    const float fetch = 180000.0f;
    float alpha = 0.076f * pow(U * U / (fetch * gravity), 0.22f);
    float peak = 22.0f * pow(gravity * gravity / (U * fetch), 1.0f / 3.0f);
    float sigma = omega <= peak ? 0.07f : 0.09f;
    float r = exp(-pow(omega - peak, 2.0f) / (2.0f * sigma * sigma * peak * peak));
    float S = alpha * gravity * gravity / pow(omega, 5.0f) * exp(-1.25f * pow(peak / omega, 4.0f)) * pow(3.3f, r);
    float2 dir = kv / k;
    float along = dot(dir, p.wind.xy);
    // Long waves keep to the wind; short ones spread out.
    float ratio = omega / peak;
    float s = ratio < 1.0f ? 6.97f * pow(ratio, 4.06f) : 9.77f * pow(ratio, -2.33f - 1.45f * (U * peak / gravity - 1.17f));
    s = clamp(s, 0.4f, 24.0f);
    float angle = acos(clamp(along, -1.0f, 1.0f));
    float spread = pow(max(cos(angle * 0.5f), 1e-4f), 2.0f * s) * (0.32f + 0.17f * sqrt(s) * 1.7f) * 0.5f;
    float wave = S * spread;
    // Swell from a distant storm, crossing the wind.
    float2 swellDir = normalize(float2(p.wind.x * 0.82f - p.wind.y * 0.57f, p.wind.y * 0.82f + p.wind.x * 0.57f));
    float swellPeak = omegaFor(2.0f * pi / 74.0f);
    float band = exp(-pow((omega - swellPeak) / (0.09f * swellPeak), 2.0f));
    wave += p.wind.w * p.wind.w * 0.62f * band * pow(saturate(dot(dir, swellDir)), 34.0f);
    return wave * slopeOmega / k;
}

kernel void solarWaveSpectrum(device float4 *spectrum [[buffer(0)]], constant WaveParams &p [[buffer(1)]],
                              uint3 gid [[thread_position_in_grid]]) {
    float patch = p.cascades[gid.z];
    float dk = 2.0f * pi / patch;
    float2 k = waveVector(gid.xy, patch);
    float magnitude = length(k);
    // Bands meet where the next patch down holds five of the wave.
    float low = gid.z == 0 ? 0.0f : 2.0f * pi / patch * 5.0f;
    float high = gid.z == 3 ? 1e9f : 2.0f * pi / p.cascades[gid.z + 1] * 5.0f;
    float4 result = 0.0f;
    if (magnitude > max(low, 1e-5f) && magnitude <= high) {
        float2 key = float2(gid.xy) + float2(gid.z * 191.0f, p.step.w);
        float2 mirrorKey = float2((waveSize - gid.xy) % waveSize) + float2(gid.z * 191.0f, p.step.w);
        float2 a = gaussian(hash22(key + 0.5f)) * sqrt(energy(fromPatch(k, gid.z), p) * 0.5f) * dk;
        float2 b = gaussian(hash22(mirrorKey + 0.5f)) * sqrt(energy(fromPatch(-k, gid.z), p) * 0.5f) * dk;
        result = float4(a, b.x, -b.y);
    }
    spectrum[gid.z * waveSize * waveSize + gid.y * waveSize + gid.x] = result;
}

// MARK: - Transform

/// Radix-2 Stockham across one line held in threadgroup memory.
static void transformLine(threadgroup float4 *a, threadgroup float4 *b, uint j) {
    for (uint span = 1; span < waveSize; span *= 2) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        uint k = j % span;
        float angle = pi * float(k) / float(span);
        float2 w = float2(cos(angle), sin(angle));
        uint out = (j / span) * span * 2 + k;
        for (uint field = 0; field < 2; ++field) {
            uint base = field * waveSize;
            float4 v0 = a[base + j], v1 = a[base + j + waveSize / 2];
            float4 t = float4(cmul(v1.xy, w), cmul(v1.zw, w));
            b[base + out] = v0 + t;
            b[base + out + span] = v0 - t;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint field = 0; field < 2; ++field) {
            uint base = field * waveSize;
            a[base + j] = b[base + j];
            a[base + j + waveSize / 2] = b[base + j + waveSize / 2];
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
}

/// Advances the spectrum and transforms its rows.
kernel void solarWaveRows(const device float4 *spectrum [[buffer(0)]], constant WaveParams &p [[buffer(1)]],
                          device half4 *work [[buffer(2)]],
                          threadgroup float4 *a [[threadgroup(0)]], threadgroup float4 *b [[threadgroup(1)]],
                          uint3 group [[threadgroup_position_in_grid]], uint tid [[thread_index_in_threadgroup]]) {
    uint row = group.x, cascade = group.y;
    uint base = cascade * waveSize * waveSize + row * waveSize;
    float patch = p.cascades[cascade];
    for (uint half_ = 0; half_ < 2; ++half_) {
        uint x = tid + half_ * waveSize / 2;
        float4 h0 = spectrum[base + x];
        float2 k = waveVector(uint2(x, row), patch);
        float magnitude = max(length(k), 1e-5f);
        float phase = fmod(omegaFor(magnitude) * p.step.x, 2.0f * pi);
        float2 e = float2(cos(phase), sin(phase));
        // Phase runs against the wave vector, so waves travel along it.
        float2 h = cmul(h0.xy, float2(e.x, -e.y)) + cmul(h0.zw, e);
        float2 ih = float2(-h.y, h.x);
        float2 n = k / magnitude;
        float2 dx = ih * n.x, dz = ih * n.y;
        float2 sx = ih * k.x, sz = ih * k.y;
        float2 dxx = -h * k.x * n.x, dzz = -h * k.y * n.y, dxz = -h * k.x * n.y;
        a[x] = float4(dx.x - dz.y, dx.y + dz.x, h.x - dxz.y, h.y + dxz.x);
        a[waveSize + x] = float4(sx.x - sz.y, sx.y + sz.x, dxx.x - dzz.y, dxx.y + dzz.x);
    }
    transformLine(a, b, tid);
    uint page = 4 * waveSize * waveSize;
    for (uint half_ = 0; half_ < 2; ++half_) {
        uint x = tid + half_ * waveSize / 2;
        work[base + x] = half4(a[x]);
        work[page + base + x] = half4(a[waveSize + x]);
    }
}

/// Transforms the columns and writes what the water shader samples.
kernel void solarWaveColumns(constant WaveParams &p [[buffer(1)]], const device half4 *work [[buffer(2)]],
                             device float *foam [[buffer(3)]],
                             texture2d_array<float, access::write> displacement [[texture(0)]],
                             texture2d_array<float, access::write> slope [[texture(1)]],
                             threadgroup float4 *a [[threadgroup(0)]], threadgroup float4 *b [[threadgroup(1)]],
                             uint3 group [[threadgroup_position_in_grid]], uint tid [[thread_index_in_threadgroup]]) {
    uint column = group.x, cascade = group.y;
    uint base = cascade * waveSize * waveSize + column;
    uint page = 4 * waveSize * waveSize;
    for (uint half_ = 0; half_ < 2; ++half_) {
        uint y = tid + half_ * waveSize / 2;
        a[y] = float4(work[base + y * waveSize]);
        a[waveSize + y] = float4(work[page + base + y * waveSize]);
    }
    transformLine(a, b, tid);
    for (uint half_ = 0; half_ < 2; ++half_) {
        uint y = tid + half_ * waveSize / 2;
        float4 d = a[y], s = a[waveSize + y];
        float3 move = float3(d.x * choppiness, d.z, d.y * choppiness);
        float xx = 1.0f + s.z * choppiness, zz = 1.0f + s.w * choppiness, xz = d.w * choppiness;
        // Where the surface folds over itself it breaks, and foam outlives the crest.
        float fold = xx * zz - xz * xz;
        uint index = base + y * waveSize;
        float fresh = saturate((mix(0.56f, 0.84f, saturate((p.wind.z - 5.0f) / 7.5f)) - fold) * 2.8f);
        float old = foam[index] * p.step.z;
        float now = max(old, fresh);
        foam[index] = now;
        float2 slopes = s.xy / max(float2(xx, zz), 0.35f);
        uint2 at = uint2(column, y);
        displacement.write(float4(move, now), at, cascade);
        slope.write(float4(slopes, slopes * slopes), at, cascade);
    }
}

/// Averages four mip levels at once, in the wave pass itself; separate blits
/// would cost more than the waves do.
kernel void solarWaveMips(constant uint &levels [[buffer(0)]],
                          texture2d_array<float, access::read> move [[texture(0)]], texture2d_array<float, access::read> slope [[texture(1)]],
                          texture2d_array<float, access::write> move1 [[texture(2)]], texture2d_array<float, access::write> slope1 [[texture(3)]],
                          texture2d_array<float, access::write> move2 [[texture(4)]], texture2d_array<float, access::write> slope2 [[texture(5)]],
                          texture2d_array<float, access::write> move3 [[texture(6)]], texture2d_array<float, access::write> slope3 [[texture(7)]],
                          texture2d_array<float, access::write> move4 [[texture(8)]], texture2d_array<float, access::write> slope4 [[texture(9)]],
                          threadgroup float4 *a [[threadgroup(0)]], threadgroup float4 *b [[threadgroup(1)]],
                          uint3 group [[threadgroup_position_in_grid]], uint3 tid [[thread_position_in_threadgroup]]) {
    uint slice = group.z;
    uint2 at = tid.xy;
    uint2 out = group.xy * 8 + at, in = out * 2;
    float4 m = 0.0f, s = 0.0f;
    if (all(in < uint2(move.get_width(), move.get_height()))) {
        m = (move.read(in, slice) + move.read(in + uint2(1, 0), slice) + move.read(in + uint2(0, 1), slice) + move.read(in + 1, slice)) * 0.25f;
        s = (slope.read(in, slice) + slope.read(in + uint2(1, 0), slice) + slope.read(in + uint2(0, 1), slice) + slope.read(in + 1, slice)) * 0.25f;
        move1.write(m, out, slice);
        slope1.write(s, out, slice);
    }
    uint cell = at.y * 8 + at.x;
    a[cell] = m;
    b[cell] = s;
    for (uint level_ = 1; level_ < 4; ++level_) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        uint stride = 1u << level_;
        if (level_ >= levels || any(at % stride != 0)) continue;
        uint half_ = stride / 2;
        m = (a[cell] + a[cell + half_] + a[cell + half_ * 8] + a[cell + half_ * 9]) * 0.25f;
        s = (b[cell] + b[cell + half_] + b[cell + half_ * 8] + b[cell + half_ * 9]) * 0.25f;
        a[cell] = m;
        b[cell] = s;
        uint2 to = out / stride;
        if (level_ == 1 && all(to < uint2(move2.get_width(), move2.get_height()))) { move2.write(m, to, slice); slope2.write(s, to, slice); }
        if (level_ == 2 && all(to < uint2(move3.get_width(), move3.get_height()))) { move3.write(m, to, slice); slope3.write(s, to, slice); }
        if (level_ == 3) { move4.write(m, to, slice); slope4.write(s, to, slice); }
    }
}

// MARK: - Surface

struct SeaVertex {
    float4 position [[position]];
    float2 water;             // undisplaced position (m)
    float3 world;
    float2 scene;
    float2 clear [[flat]];    // sun and moon left by the clouds
};

constant uint seaColumns = 256;

vertex SeaVertex solarSeaVertex(uint vid [[vertex_id]], uint row [[instance_id]], constant SolarUniforms &u [[buffer(0)]],
                                constant float2 &mesh [[buffer(1)]], texture2d_array<float> displacement [[texture(0)]],
                                texture2d<float> cloudA [[texture(2)]], texture2d<float> cloudB [[texture(3)]]) {
    constexpr sampler s(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
    float span = max(u.stage.y - u.stage.z, 1.0f);
    float rows = mesh.x, overrun = mesh.y;
    float t = float(row + (vid & 1u)) / rows;
    // Rows crowd toward the horizon.
    float below = span * overrun * pow(t, 1.7f) + 0.35f * u.view.w;
    float focal = u.stage.w, height = u.water.x;
    float z = height * focal / below;
    // Overhangs the sides by as many metres as the waves can carry its edge in.
    float margin = clamp(0.4f + 0.022f * u.wind.z * u.wind.z, 0.5f, 5.0f);
    float width = 1.12f * u.stage.x + 2.0f * margin * focal / z;
    float across = (float(vid >> 1u) / float(seaColumns) - 0.5f) * width;
    float3 flat_ = float3(across * z / focal, -height, z);
    float dx = z / focal * width / float(seaColumns);
    float dz = z * z / (height * focal) * span * overrun * 1.7f * pow(t, 0.7f) / rows;
    float spacing = max(dx, dz * 0.12f);
    float3 move = 0.0f;
    for (uint i = 0; i < 3; ++i) {
        float lod = log2(max(spacing * float(waveSize) / u.cascades[i], 1.0f));
        if (lod >= 6.0f) continue;
        float3 m = displacement.sample(s, toPatch(flat_.xz, i) / u.cascades[i], i, level(lod)).xyz;
        move += float3(fromPatch(m.xz, i), m.y).xzy;
    }
    // Storm crests close by stop well short of the eye, or there'd be nothing under them.
    float knee = 0.25f * height * mix(1.0f, 12.0f, smoothstep(30.0f, 120.0f, z));
    if (move.y > knee) move.y = knee * (2.0f - exp(1.0f - move.y / knee));
    float far = 1.0f - smoothstep(600.0f, 3000.0f, z);
    float3 world = flat_ + move * float3(far, 1.0f, far);
    world.z = max(world.z, 1.0f);
    SeaVertex out;
    float2 scene = project(world, u);
    float4 clipped = clip(scene, depthFor(world.z), u);
    out.position = float4(clipped.xyz * world.z, world.z);
    out.water = flat_.xz;
    out.world = world;
    out.scene = scene;
    out.clear = 1.0f;
    if (u.cirrusLight.w > 0.0f) {
        out.clear.x = mix(0.10f, 1.0f, throughCloud(clouds(u.sun.xyz, u, cloudA, cloudB).a));
        out.clear.y = mix(0.10f, 1.0f, throughCloud(clouds(u.moon.xyz, u, cloudA, cloudB).a));
    }
    return out;
}

/// Gaussian slope glitter (Bruneton 2010) of a light off waves of a given
/// mean slope and leftover variance.
static float glitter(float3 v, float3 light, float2 mean, float2 variance, float cosV) {
    float3 h = normalize(v + light);
    if (h.y <= 0.02f) return 0.0f;
    float2 z = -h.xz / h.y - mean;
    float p = exp(-0.5f * dot(z * z, 1.0f / variance)) / (2.0f * pi * sqrt(variance.x * variance.y));
    float fresnel = 0.02f + 0.98f * pow(1.0f - saturate(dot(v, h)), 5.0f);
    return p * fresnel / (4.0f * pow(h.y, 4.0f) * max(cosV, 0.06f));
}

fragment half4 solarSea(SeaVertex in [[stage_in]], constant SolarUniforms &u [[buffer(0)]],
                        texture2d_array<float> displacement [[texture(0)]], texture2d_array<float> slope [[texture(1)]],
                        texture2d<float> mirror [[texture(2)]], texture3d<float> shape [[texture(3)]]) {
    constexpr sampler wave(coord::normalized, address::repeat, filter::linear, mip_filter::linear, max_anisotropy(8));
    constexpr sampler rep(coord::normalized, address::repeat, filter::linear);
    constexpr sampler soft(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float3 v = normalize(-in.world);
    float distance = length(in.world);
    float2 dx = dfdx(in.water), dy = dfdy(in.water);
    float footprint = max(length(dx), length(dy));

    // Gusts roughen the water in drifting patches; slicks stay smooth.
    float2 drift = u.wind.xy * u.clock.x;
    float gust = shape.sample(rep, float3((in.water - drift * 2.2f) * float2(0.0016f, 0.0036f), 0.42f)).b * 0.6f
               + shape.sample(rep, float3((in.water - drift * 1.3f) * float2(0.0075f, 0.014f), 0.77f)).b * 0.4f;
    gust = mix(0.42f, 1.5f, smoothstep(0.3f, 0.72f, gust));

    float2 mean = 0.0f, variance = 0.0f;
    float foam = 0.0f;
    float4 scale = float4(1.0f, 1.0f, gust, gust);
    for (uint i = 0; i < 4; ++i) {
        float size = u.cascades[i];
        float2 uv = toPatch(in.water, i) / size;
        gradient2d grain = gradient2d(toPatch(dx, i) / size, toPatch(dy, i) / size);
        float4 s = slope.sample(wave, uv, i, grain);
        mean += fromPatch(s.xy, i) * scale[i];
        float2 spare = max(s.zw - s.xy * s.xy, 0.0f) * scale[i] * scale[i], turn = patchTurn[i] * patchTurn[i];
        variance += float2(turn.x * spare.x + turn.y * spare.y, turn.y * spare.x + turn.x * spare.y);
        if (i < 3) foam += displacement.sample(wave, uv, i, grain).w * (i == 0 ? 1.0f : 0.72f);
    }
    // Rings spreading from a breach, and foam where the whale meets the water.
    float wake = 0.0f;
    if (u.whale.w > 0.0f || u.whaleSplash.w > 0.0f) {
        float2 heading = u.whaleHeading.xy, across = float2(-heading.y, heading.x);
        float2 q = in.water - u.whale.xy;
        float r = length(float2(dot(q, heading) / u.whale.z, dot(q, across) / 2.1f));
        wake = u.whale.w * (0.85f * exp(-pow((r - 0.85f) * 2.0f, 2.0f)) + 0.45f * exp(-r * r));
        if (u.whaleSplash.w > 0.0f) {
            float2 p = in.water - u.whaleSplash.xy;
            float age = u.whaleSplash.z, R = length(p * float2(1.0f, 0.8f));
            float reach = 4.0f + 6.5f * (1.0f - exp(-age * 0.8f)) + age * 0.35f;
            wake = max(wake, u.whaleSplash.w * smoothstep(reach, reach * 0.35f, R) * (0.50f + 0.65f * exp(-age * 0.55f)));
            float ring = sin((R - age * 3.6f) * 1.9f) * exp(-pow((R - age * 3.6f) / 4.5f, 2.0f)) * 0.22f * u.whaleSplash.w;
            mean += p / max(R, 0.1f) * ring;
        }
    }

    // Ripples finer than the smallest patch, and the sun's own width.
    variance += 0.00022f + 0.00032f * u.wind.z * gust * 0.35f + 0.0065f * u.weather.z;

    // Only facets turned toward the viewer are seen at a grazing angle.
    float2 toward = normalize(v.xz);
    float spread = dot(variance, toward * toward);
    float sigma = sqrt(spread);
    float graze = max(v.y / max(length(v.xz), 1e-3f) - dot(mean, -toward) * 0.0f, 0.002f);
    float lean = spread / (graze + 0.8f * sigma);
    float2 seen = mean - toward * lean;
    float3 n = normalize(float3(-seen.x, 1.0f, -seen.y));
    float cosV = dot(n, v);
    if (cosV < 0.03f) { n = normalize(n + v * (0.03f - cosV)); cosV = 0.03f; }

    float rough = dot(variance, float2(0.5f));
    float fresnel = 0.02f + 0.98f * pow(1.0f - cosV, 5.0f * exp(-2.69f * sqrt(rough))) / (1.0f + 22.7f * pow(rough, 0.75f));
    float3 r = reflect(-v, n);
    r.y = max(r.y, 0.012f);
    r.z = max(r.z, 0.12f);
    float2 up = project(r, u) / float2(u.stage.x, u.stage.z);
    float blur = clamp(log2(2.0f * sqrt(rough) * float(mirror.get_width()) * u.stage.w / u.stage.x + 1.0f), 0.0f, 5.0f);
    float3 reflected = mirror.sample(soft, clamp(up, 0.002f, 0.998f), level(blur)).rgb;

    // Light that entered the water and came back, greener through thin crests.
    float3 sunIn = u.sunLight.rgb * saturate(u.sun.y + 0.03f);
    float gloom = max(u.weather.x, u.weather.y);
    float3 down = sunIn + u.skyLight.rgb * pi * (1.0f + 7.0f * u.skyLight.w * (1.0f - gloom)) + u.moonLight.rgb * saturate(u.moon.y);
    // Under heavy cloud the sea goes from blue to slate.
    float3 body = mix(float3(0.0024f, 0.0110f, 0.0185f), float3(0.0075f, 0.0110f, 0.0145f), gloom * 0.8f) * down;
    float crest = saturate(in.world.y + u.water.x + 0.15f);
    float back = pow(saturate(dot(normalize(float3(v.x, 0.0f, v.z)), -normalize(float3(u.sun.x, 0.001f, u.sun.z)))), 3.0f);
    body += float3(0.0014f, 0.0082f, 0.0082f) * u.sunLight.rgb * crest * crest * (0.18f + 0.82f * back) * saturate(1.0f - cosV);

    float3 color = body * (1.0f - fresnel) + reflected * fresnel * mix(0.72f, 1.0f, u.water.z);

    // Far off, whole waves shrink below a pixel and their glitter would average
    // into a flat band. Streaks of rough and slick water carry it instead, and
    // the light of a high sun or moon sinks into the haze before the horizon.
    float remote = smoothstep(120.0f, 700.0f, distance);
    float streak = shape.sample(rep, float3((in.water - drift * 1.6f) * float2(0.0052f, 0.0011f), 0.18f)).b * 0.55f
                 + shape.sample(rep, float3((in.water - drift * 1.1f) * float2(0.0190f, 0.0032f), 0.66f)).b * 0.45f;
    streak = mix(1.0f, 1.55f * smoothstep(0.38f, 0.66f, streak), remote * 0.9f);
    float2 reach = mix(float2(1.0f), float2(exp(-distance / 420.0f)), smoothstep(0.10f, 0.30f, float2(u.sun.y, u.moon.y)));

    float3 sparkle = 0.0f;
    if (u.sun.w > -0.02f) sparkle += in.clear.x * u.clock.w * streak * reach.x * u.sunLight.rgb * glitter(v, u.sun.xyz, mean, variance + 0.00007f, cosV) * smoothstep(-0.012f, 0.004f, u.sun.y);
    if (u.moon.w > 0.0f) sparkle += 0.36f * in.clear.y * u.clock.w * streak * reach.y * u.moonLight.rgb * glitter(v, u.moon.xyz, mean, variance + 0.00007f, cosV);
    // The sides of the path thin out raggedly instead of stopping at a line.
    float3 toLight = u.sun.w > -0.02f ? u.sun.xyz : u.moon.xyz;
    float aside = dot(normalize(in.world.xz), float2(toLight.z, -toLight.x) / max(length(toLight.xz), 1e-3f));
    float ragged = shape.sample(rep, float3(in.water * float2(0.031f, 0.012f), 0.29f)).b - 0.5f;
    sparkle *= exp(-pow(aside / (0.20f + 0.16f * ragged + 0.22f * smoothstep(0.1f, 0.6f, toLight.y)), 2.0f));
    color += min(sparkle * u.water.z * mix(1.65f, 0.38f, smoothstep(0.10f, 0.55f, u.sun.w)), 60.0f * max(u.sunLight.rgb, u.moonLight.rgb));

    // Foam breaks up into lace as it ages.
    if (foam * u.water.w > 0.01f || wake > 0.01f) {
        float lace = shape.sample(rep, float3(in.water * 0.21f, 0.13f)).g * 0.55f + shape.sample(rep, float3(in.water * 0.83f, 0.57f)).g * 0.45f;
        lace = mix(lace, 0.5f, saturate(footprint * 0.5f));
        float web = 1.0f - abs(shape.sample(rep, float3(in.water * float2(0.066f, 0.050f), 0.91f)).b * 2.0f - 1.0f);
        float cover = smoothstep(0.35f, 0.95f, saturate(foam) * 0.85f + lace * 0.55f - 0.12f) * u.water.w;
        // Fresh foam is solid; as it ages only a net of streaks is left.
        cover = max(cover, smoothstep(0.42f, 0.92f, wake * 0.80f + lace * 0.46f + web * 0.34f - 0.30f) * saturate(wake * 3.0f));
        float3 white = mix(u.sunLight.rgb, float3(dot(u.sunLight.rgb, luma)), 0.5f);
        float3 lit = (white * saturate(dot(n, u.sun.xyz) * 0.6f + 0.25f * smoothstep(-0.05f, 0.2f, u.sun.y)) + u.skyLight.rgb * pi * 0.9f
                      + u.moonLight.rgb * 0.35f) * 0.78f / pi;
        color = mix(color, lit, saturate(cover) * 0.9f);
    }

    // On dark nights plankton light up where the water is stirred.
    float dark = u.skyLight.w * (1.0f - saturate(u.moon.w * 6.0f));
    if (dark > 0.01f) {
        float bloom = shape.sample(rep, float3((in.water - drift * 0.4f) * float2(0.010f, 0.017f), 0.21f)).b;
        float stirred = smoothstep(0.05f, 0.75f, foam) + 0.55f * smoothstep(0.10f, 0.34f, dot(mean, -toward)) * smoothstep(0.1f, 0.9f, crest);
        float spark = smoothstep(0.62f, 0.95f, shape.sample(rep, float3(in.water * 0.61f, 0.33f + u.clock.x * 0.05f)).g);
        color += float3(0.0006f, 0.0080f, 0.0116f) * dark * stirred * (0.35f + 1.5f * spark) * smoothstep(0.44f, 0.70f, bloom);
    }

    // Raindrops pit the near water: a ring and a glint, each there for a blink.
    float pits = u.weather.z * smoothstep(0.55f, 0.12f, footprint);
    if (pits > 0.01f) {
        float struck = 0.0f;
        for (int i = 0; i < 2; ++i) {
            float2 p = in.water * (i == 0 ? 1.7f : 2.6f) + float(i) * 13.7f, cell = floor(p);
            float beat = u.clock.y * 3.4f + hash12(cell + 7.1f * float(i)), age = fract(beat);
            float2 h = hash22(cell + floor(beat) * 17.31f);
            float r = length(p - cell - 0.25f - 0.5f * h);
            float ring = smoothstep(0.10f, 0.0f, abs(r - 0.04f - 0.34f * age)) * (1.0f - age);
            struck += step(h.x * h.y, 0.25f + 0.75f * u.weather.z) * (ring + 1.4f * smoothstep(0.13f, 0.0f, r) * smoothstep(0.35f, 0.0f, age));
        }
        color += u.skyLight.rgb * struck * pits * 0.85f;
    }

    // The far sea dissolves into the air above the horizon.
    float3 air = mirror.sample(soft, float2(clamp(in.scene.x / u.stage.x, 0.002f, 0.998f), 0.992f), level(2.0f)).rgb;
    float thick = 1.0f + 5.0f * saturate(u.weather.z + u.weather.w) + 60.0f * u.weather.y * u.weather.y;
    float veil = 1.0f - exp(-distance / (5200.0f / (0.6f + 0.4f * u.air.x) / thick));
    color = mix(color, air, veil * 0.94f);
    return present(color, in.position.xy, in.scene.y, u);
}

/// With the ocean off: still, dark water that only holds the sky's glow.
fragment half4 solarStillWater(SolarScreen in [[stage_in]], constant SolarUniforms &u [[buffer(0)]],
                               texture2d<float> mirror [[texture(2)]]) {
    if (in.scene.y < u.stage.z) discard_fragment();
    constexpr sampler soft(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float depth = (in.scene.y - u.stage.z) / max(u.stage.y - u.stage.z, 1.0f);
    float2 uv = float2(in.scene.x / u.stage.x, 1.0f - depth * 0.16f);
    float3 color = mirror.sample(soft, uv, level(1.0f + depth * 2.5f)).rgb;
    return present(color * mix(0.62f, 0.10f, smoothstep(0.0f, 1.0f, depth)), in.position.xy, in.scene.y, u);
}
