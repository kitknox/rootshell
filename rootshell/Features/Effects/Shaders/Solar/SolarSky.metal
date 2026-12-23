// SolarSky.metal
// rootshell
// The Solar scene's air. Transmittance and multiple scattering are tabulated
// once (Hillaire 2020); the sky view is retabulated as the sun moves, painted
// into a half-size backdrop, and only read back while the scene plays.

#include "SolarShared.h"
using namespace solar;

constant float3 rayleighScatter = float3(5.802e-3f, 13.558e-3f, 33.1e-3f);   // per km
constant float mieScatter = 3.996e-3f;
constant float mieExtinct = 4.440e-3f;
// Red sits nearer the Chappuis peak than a 680 nm sample would put it, which
// is what keeps the hour after sunset blue rather than purple.
constant float3 ozoneAbsorb = float3(1.250e-3f, 1.800e-3f, 0.085e-3f);
constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
constexpr sampler linearRepeat(coord::normalized, address::repeat, filter::linear, mip_filter::linear);

// MARK: - Medium

struct Medium {
    float3 rayleigh;
    float mie;
    float3 extinction;
};

static Medium medium(float h, float aerosol) {
    Medium m;
    float r = exp(-h / 8.0f), a = exp(-h / 1.2f) * aerosol;
    m.rayleigh = rayleighScatter * r;
    m.mie = mieScatter * a;
    m.extinction = m.rayleigh + mieExtinct * a + ozoneAbsorb * max(0.0f, 1.0f - abs(h - 25.0f) / 15.0f);
    return m;
}

static float toTop(float r, float mu) {
    return max(0.0f, -r * mu + sqrt(max(0.0f, r * r * (mu * mu - 1.0f) + airTop * airTop)));
}
static bool hitsEarth(float r, float mu) {
    return mu < 0.0f && r * r * (mu * mu - 1.0f) + earth * earth >= 0.0f;
}

static float2 transmittanceUV(float r, float mu) {
    float H = sqrt(airTop * airTop - earth * earth);
    float rho = sqrt(max(0.0f, (r - earth) * (r + earth)));
    float d = toTop(r, mu);
    float dMin = airTop - r, dMax = rho + H;
    return float2((d - dMin) / (dMax - dMin), rho / H);
}
static float3 sunThrough(texture2d<float> table, float r, float mu) {
    // The sun is a disc, so the earth's shadow has a soft edge.
    float sinHorizon = earth / r;
    float cosHorizon = -sqrt(max(0.0f, 1.0f - sinHorizon * sinHorizon));
    float visible = smoothstep(-sinHorizon * 0.0055f, sinHorizon * 0.0055f, mu - cosHorizon);
    return table.sample(linearClamp, transmittanceUV(r, max(mu, cosHorizon + 1e-4f))).rgb * visible;
}

kernel void solarTransmittance(texture2d<float, access::write> out [[texture(0)]],
                               constant float &aerosol [[buffer(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    float2 size = float2(out.get_width(), out.get_height());
    float2 uv = float2(gid) / (size - 1.0f);
    float H = sqrt(airTop * airTop - earth * earth);
    float rho = H * uv.y;
    float r = sqrt(rho * rho + earth * earth);
    float dMin = airTop - r, dMax = rho + H;
    float d = dMin + uv.x * (dMax - dMin);
    float mu = d <= 0.0f ? 1.0f : clamp((H * H - rho * rho - d * d) / (2.0f * r * d), -1.0f, 1.0f);
    float3 depth = 0.0f;
    const int steps = 48;
    float dt = d / float(steps);
    for (int i = 0; i < steps; ++i) {
        float t = (float(i) + 0.5f) * dt;
        float h = sqrt(r * r + t * t + 2.0f * r * mu * t) - earth;
        depth += medium(max(h, 0.0f), aerosol).extinction * dt;
    }
    out.write(float4(exp(-depth), 1.0f), gid);
}

/// Light scattered more than once, as if every point saw the same average sky.
kernel void solarMultiScatter(texture2d<float, access::write> out [[texture(0)]],
                              texture2d<float> transmittance [[texture(1)]],
                              constant float &aerosol [[buffer(0)]],
                              uint2 gid [[thread_position_in_grid]]) {
    float2 uv = float2(gid) / float2(out.get_width() - 1, out.get_height() - 1);
    float sunMu = uv.x * 2.0f - 1.0f;
    float r = earth + 0.01f + uv.y * uv.y * (airTop - earth - 0.02f);
    float3 sunDir = float3(sqrt(max(0.0f, 1.0f - sunMu * sunMu)), sunMu, 0.0f);
    float3 second = 0.0f, transfer = 0.0f;
    const int rows = 8, steps = 20;
    for (int i = 0; i < rows; ++i)
    for (int j = 0; j < rows; ++j) {
        float mu = 1.0f - 2.0f * (float(i) + 0.5f) / float(rows);
        float phi = 2.0f * pi * (float(j) + 0.5f) / float(rows);
        float s = sqrt(max(0.0f, 1.0f - mu * mu));
        float3 d = float3(s * cos(phi), mu, s * sin(phi));
        bool ground = hitsEarth(r, mu);
        float length = ground ? -r * mu - sqrt(max(0.0f, r * r * (mu * mu - 1.0f) + earth * earth)) : toTop(r, mu);
        float dt = length / float(steps);
        float3 through = 1.0f, light = 0.0f, factor = 0.0f;
        float3 origin = float3(0.0f, r, 0.0f);
        for (int k = 0; k < steps; ++k) {
            float3 p = origin + d * ((float(k) + 0.3f) * dt);
            float pr = metal::length(p);
            Medium m = medium(max(pr - earth, 0.0f), aerosol);
            float3 scatter = m.rayleigh + m.mie;
            float3 stepThrough = exp(-m.extinction * dt);
            float3 weight = (1.0f - stepThrough) / max(m.extinction, 1e-9f);
            float3 sun = sunThrough(transmittance, pr, dot(p, sunDir) / pr);
            light += through * scatter * sun * weight / (4.0f * pi);
            factor += through * scatter * weight;
            through *= stepThrough;
        }
        if (ground) {
            float3 p = origin + d * length;
            float mus = dot(p, sunDir) / metal::length(p);
            light += through * sunThrough(transmittance, earth + 0.01f, mus) * saturate(mus) * 0.10f / pi;
        }
        second += light;
        transfer += factor;
    }
    second /= float(rows * rows);
    transfer /= float(rows * rows);
    out.write(float4(second / (1.0f - min(transfer, 0.95f)), 1.0f), gid);
}

/// Sky seen from the sea for one light, at unit illuminance. Aerosol single
/// scattering is kept apart: its phase is applied per pixel, sharp around the
/// light as it is drawn.
kernel void solarSkyView(texture2d<float, access::write> gas [[texture(0)]],
                         texture2d<float, access::write> haze [[texture(1)]],
                         texture2d<float> transmittance [[texture(2)]],
                         texture2d<float> multiple [[texture(3)]],
                         constant float4 &params [[buffer(0)]],   // aerosol, light altitude (rad)
                         uint2 gid [[thread_position_in_grid]]) {
    float2 uv = float2(gid) / float2(gas.get_width() - 1, gas.get_height() - 1);
    float azimuth = uv.x * pi;
    float altitude = uv.y * uv.y * pi * 0.5f;
    float3 d = float3(cos(altitude) * cos(azimuth), sin(altitude), cos(altitude) * sin(azimuth));
    float3 light = float3(cos(params.y), sin(params.y), 0.0f);
    float r = earth + 0.02f;
    float3 origin = float3(0.0f, r, 0.0f);
    float reach = toTop(r, d.y);
    float c = dot(d, light);
    float rayleighPhase = 3.0f / (16.0f * pi) * (1.0f + c * c);
    float3 through = 1.0f, a = 0.0f, b = 0.0f;
    const int steps = 40;
    float previous = 0.0f;
    for (int i = 0; i < steps; ++i) {
        // Denser near the viewer, where the air is thick.
        float end = float(i + 1) / float(steps);
        float t1 = reach * end * end;
        float dt = t1 - previous;
        float3 p = origin + d * (previous + dt * 0.4f);
        previous = t1;
        float pr = length(p);
        float mus = dot(p, light) / pr;
        Medium m = medium(max(pr - earth, 0.0f), params.x);
        float3 sun = sunThrough(transmittance, pr, mus);
        float3 ms = multiple.sample(linearClamp, float2(mus * 0.5f + 0.5f, sqrt(saturate((pr - earth) / (airTop - earth))))).rgb;
        float3 stepThrough = exp(-m.extinction * dt);
        float3 weight = through * (1.0f - stepThrough) / max(m.extinction, 1e-9f);
        a += weight * (m.rayleigh * rayleighPhase * sun + (m.rayleigh + m.mie) * ms);
        b += weight * m.mie * sun;
        through *= stepThrough;
    }
    gas.write(float4(a, 1.0f), gid);
    haze.write(float4(b, 1.0f), gid);
}

// MARK: - Screen passes

vertex SolarScreen solarScreenVertex(uint vid [[vertex_id]], constant SolarUniforms &u [[buffer(0)]]) {
    float2 uv = float2((vid << 1) & 2, vid & 2);
    SolarScreen out;
    out.position = float4(uv * float2(2, -2) + float2(-1, 1), 0.0f, 1.0f);
    out.scene = float2(uv.x * u.view.x, uv.y * u.view.y + u.view.z);
    return out;
}

/// Offscreen textures cover the whole scene whatever part is being drawn.
vertex SolarScreen solarStageVertex(uint vid [[vertex_id]], constant SolarUniforms &u [[buffer(0)]]) {
    float2 uv = float2((vid << 1) & 2, vid & 2);
    SolarScreen out;
    out.position = float4(uv * float2(2, -2) + float2(-1, 1), 0.0f, 1.0f);
    out.scene = float2(uv.x * u.stage.x, uv.y * u.stage.z);
    return out;
}

struct Backdrop {
    float4 sky [[color(0)]];      // rgb, Milky Way strength for the star dust drawn over it
    float4 haze [[color(1)]];
};

fragment Backdrop solarBackdrop(SolarScreen in [[stage_in]], constant SolarUniforms &u [[buffer(0)]],
                                texture2d<float> sunGas [[texture(0)]], texture2d<float> sunHaze [[texture(1)]],
                                texture2d<float> moonGas [[texture(2)]], texture2d<float> moonHaze [[texture(3)]],
                                texture2d<float> galaxy [[texture(4)]]) {
    float3 d = ray(in.scene, u);
    d.y = max(d.y, 0.0f);
    d = normalize(d);
    float2 uv = skyUV(d, u.sun.xyz);
    float3 sky = sunGas.sample(linearClamp, uv).rgb * 20.0f;
    Backdrop out;
    out.haze = float4(sunHaze.sample(linearClamp, uv).rgb * 20.0f * u.hazeTint.rgb, 1.0f);
    sky *= mix(float3(1.0f), u.hazeTint.rgb, 0.6f);
    float night = u.skyLight.w, crowd = 0.0f;
    if (night > 0.0f) {
        float3 moon = u.moonLight.rgb;
        float moonLevel = dot(moon, luma);
        if (moonLevel > 0.0f) {
            float2 muv = skyUV(d, u.moon.xyz);
            float c = dot(d, u.moon.xyz);
            sky += (moonGas.sample(linearClamp, muv).rgb + moonHaze.sample(linearClamp, muv).rgb * aerosolPhase(c)) * moon;
        }
        // Airglow: brightest low down, where the line of sight runs through
        // more of the glowing layer, and faintly green against the blue.
        float slant = 1.0f / sqrt(1.0f - pow(cos(asin(d.y)) * 0.975f, 2.0f));
        float extinct = exp(-0.22f / max(d.y + 0.03f, 0.03f));
        float3 glow = float3(0.00022f, 0.00031f, 0.00078f) + float3(0.00006f, 0.00009f, 0.00012f) * slant;
        sky += glow * mix(0.55f, 1.0f, extinct) * night;
        float stars = u.moonLight.w;
        if (stars > 0.0f) {
            float3 e = d.x * u.equatorialX.xyz + d.y * u.equatorialY.xyz + d.z * u.equatorialZ.xyz;
            float2 g = float2(atan2(e.y, e.x) / (2.0f * pi), 0.5f - asin(clamp(e.z, -1.0f, 1.0f)) / pi);
            // The seam in atan2 would otherwise pick the smallest mip.
            float3 milky = galaxy.sample(linearRepeat, g, level(0.0f)).rgb;
            milky *= milky * 0.0200f * stars * extinct * (1.0f - 0.75f * saturate(moonLevel * 60.0f));
            sky += milky * 0.62f;
            crowd = dot(milky, luma);
        }
    }
    out.sky = float4(sky, crowd);
    return out;
}
