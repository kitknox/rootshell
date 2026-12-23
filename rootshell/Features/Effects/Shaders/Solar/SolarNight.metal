// SolarNight.metal
// rootshell
// The Solar scene's night: a Milky Way and a near side of the moon, each
// painted once, then catalogue stars, planets, and the odd meteor.

#include "SolarShared.h"
using namespace solar;

// MARK: - Bake noise

static float valueNoise(float3 p) {
    float3 i = floor(p), f = fract(p);
    float3 w = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
    float n = 0.0f;
    for (int z = 0; z < 2; ++z)
    for (int y = 0; y < 2; ++y)
    for (int x = 0; x < 2; ++x) {
        float3 c = float3(x, y, z);
        float3 k = mix(1.0f - w, w, c);
        float3 g = hash33(i + c + 7.3f) * 2.0f - 1.0f;
        n += k.x * k.y * k.z * dot(g, f - c);
    }
    return n * 1.25f;
}
static float fbm(float3 p, int octaves) {
    float sum = 0.0f, amplitude = 0.5f;
    for (int i = 0; i < octaves; ++i) {
        sum += valueNoise(p) * amplitude;
        p = p * 2.03f + float3(3.1f, 1.7f, 5.3f);
        amplitude *= 0.52f;
    }
    return sum;
}
static float ridged(float3 p, int octaves) {
    float sum = 0.0f, amplitude = 0.5f, carry = 1.0f;
    for (int i = 0; i < octaves; ++i) {
        float n = 1.0f - abs(valueNoise(p)) * 1.9f;
        n = saturate(n);
        n *= n;
        sum += n * amplitude * carry;
        carry = saturate(n * 1.6f);
        p = p * 2.07f + float3(1.9f, 4.1f, 2.3f);
        amplitude *= 0.55f;
    }
    return sum;
}
static float3 equatorial(float ra, float dec) {
    float a = ra * pi / 180.0f, d = dec * pi / 180.0f;
    return float3(cos(d) * cos(a), cos(d) * sin(a), sin(d));
}
static float blob(float3 e, float ra, float dec, float degrees) {
    float c = dot(e, equatorial(ra, dec));
    float r = acos(clamp(c, -1.0f, 1.0f)) * 180.0f / pi / degrees;
    return exp(-r * r);
}

/// The whole sky in equatorial coordinates, stored as square roots.
kernel void solarGalaxy(texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    float2 uv = (float2(gid) + 0.5f) / float2(out.get_width(), out.get_height());
    float ra = (uv.x > 0.5f ? uv.x - 1.0f : uv.x) * 2.0f * pi, dec = (0.5f - uv.y) * pi;
    float3 e = float3(cos(dec) * cos(ra), cos(dec) * sin(ra), sin(dec));
    float3 pole = equatorial(192.859f, 27.128f), centre = equatorial(266.405f, -28.936f);
    float3 side = cross(pole, centre);
    float3 g = float3(dot(e, centre), dot(e, side), dot(e, pole));
    float b = asin(clamp(g.z, -1.0f, 1.0f)) * 180.0f / pi;
    float l = atan2(g.y, g.x) * 180.0f / pi;

    float toCore = exp(-l * l / 2600.0f);
    float wobble = fbm(g * 2.3f, 3) * 7.0f;
    float bb = b + wobble * (0.35f + 0.65f * (1.0f - toCore));
    float width = mix(5.4f, 9.5f, toCore);
    float disc = exp(-pow(abs(bb) / width, 1.35f)) * mix(0.34f, 1.0f, toCore);
    float halo = exp(-abs(bb) / 21.0f) * mix(0.10f, 0.26f, toCore);
    float bulge = exp(-(l * l / 240.0f + bb * bb / 95.0f)) * 0.95f;

    // Star clouds, broken up at every scale down to unresolved grain.
    float cloud = saturate(0.55f + fbm(g * 7.0f, 6) * 1.7f);
    float grain = pow(saturate(0.5f + fbm(g * 90.0f, 3) * 1.5f), 2.0f);
    float stars = (disc * (0.35f + 1.25f * cloud * cloud) + bulge * (0.7f + 0.5f * cloud)) * (0.62f + 0.75f * grain) + halo * 0.55f;

    // Dust: the Great Rift and its branches, lying just off the plane.
    float3 warp = g + float3(fbm(g * 4.0f, 4), fbm(g * 4.0f + 9.0f, 4), 0.0f) * 0.16f;
    float lanes = ridged(warp * float3(5.5f, 5.5f, 11.0f), 6);
    float fine = ridged(warp * float3(17.0f, 17.0f, 24.0f) + 3.0f, 4);
    float centreline = bb - 1.6f * smoothstep(-20.0f, 40.0f, l) - fbm(g * 3.1f + 5.0f, 3) * 9.0f;
    float rift = exp(-centreline * centreline / 24.0f) * smoothstep(100.0f, 30.0f, abs(l - 12.0f));
    float edge = exp(-bb * bb / 170.0f);
    float dust = saturate(rift * (0.55f + 1.5f * lanes) + edge * smoothstep(0.25f, 0.75f, lanes) * 0.85f + edge * fine * 0.45f);
    // The Coalsack beside the Southern Cross, and the pipe off the bulge.
    dust = saturate(dust + blob(e, 193.0f, -63.0f, 3.2f) * 0.8f + blob(e, 262.0f, -26.0f, 4.5f) * 0.45f);

    float3 warm = float3(1.0f, 0.90f, 0.77f), cool = float3(0.72f, 0.84f, 1.0f);
    float3 tint = mix(cool, warm, saturate(toCore * 0.85f + bulge * 0.5f));
    float3 color = tint * stars * exp(-dust * float3(2.5f, 2.75f, 3.0f));
    color += float3(0.20f, 0.17f, 0.15f) * dust * edge * 0.02f;

    // Emission and reflection nebulae where they really are.
    struct Nebula { float ra, dec, size, strength; float3 color; };
    const float3 hydrogen = float3(1.0f, 0.24f, 0.34f), dusty = float3(0.36f, 0.55f, 1.0f);
    const Nebula nebulae[] = {
        { 83.8f, -5.4f, 1.3f, 1.5f, float3(1.0f, 0.42f, 0.58f) },   // Orion
        { 85.2f, -2.2f, 1.6f, 0.5f, hydrogen },                     // Flame, Horsehead
        { 270.9f, -24.4f, 1.2f, 1.5f, float3(1.0f, 0.36f, 0.48f) }, // Lagoon
        { 270.6f, -22.9f, 0.8f, 0.8f, float3(0.8f, 0.42f, 0.75f) }, // Trifid
        { 274.7f, -13.8f, 1.1f, 0.9f, hydrogen },                   // Eagle
        { 275.2f, -16.2f, 1.0f, 1.0f, hydrogen },                   // Omega
        { 161.3f, -59.7f, 2.2f, 1.8f, float3(1.0f, 0.38f, 0.44f) }, // Carina
        { 314.7f, 44.3f, 2.6f, 0.9f, hydrogen },                    // North America
        { 305.6f, 40.3f, 4.2f, 0.5f, hydrogen },                    // Gamma Cygni
        { 98.0f, 5.0f, 1.5f, 0.6f, hydrogen },                      // Rosette
        { 60.3f, 36.4f, 2.0f, 0.4f, hydrogen },                     // California
        { 38.2f, 61.4f, 2.1f, 0.5f, hydrogen },                     // Heart and Soul
        { 246.8f, -24.0f, 2.8f, 0.45f, float3(0.62f, 0.60f, 0.85f) }, // Rho Ophiuchi
        { 56.75f, 24.1f, 1.1f, 0.55f, dusty },                      // Pleiades
    };
    float wisps = saturate(0.5f + fbm(e * 46.0f, 5) * 2.2f);
    for (const Nebula n : nebulae) {
        float glow = blob(e, n.ra, n.dec, n.size);
        if (glow > 0.001f) color += n.color * n.strength * 0.17f * glow * (0.35f + 1.1f * wisps);
    }
    // Barnard's Loop around Orion.
    float loop = acos(clamp(dot(e, equatorial(83.0f, -2.0f)), -1.0f, 1.0f)) * 180.0f / pi;
    color += hydrogen * exp(-pow((loop - 7.0f) / 1.0f, 2.0f)) * 0.055f * wisps * smoothstep(-0.02f, 0.06f, e.y * cos(1.45f) - e.x * sin(1.45f) * 0.2f);

    // Neighbours: Andromeda, Triangulum, and the Magellanic Clouds.
    float3 andromeda = equatorial(10.68f, 41.27f);
    float3 east = normalize(cross(float3(0, 0, 1), andromeda)), north = cross(andromeda, east);
    float2 a = float2(dot(e, east), dot(e, north)) * 180.0f / pi;
    float2 major = float2(sin(0.61f), cos(0.61f));
    float2 q = float2(dot(a, major), dot(a, float2(major.y, -major.x)));
    if (dot(e, andromeda) > 0.0f) {
        float r = length(q / float2(1.3f, 0.36f));
        color += float3(1.0f, 0.88f, 0.72f) * (exp(-r * 1.7f) * 0.42f + exp(-r * r * 26.0f) * 0.75f);
    }
    color += float3(0.75f, 0.85f, 1.0f) * blob(e, 23.5f, 30.7f, 0.5f) * 0.14f;
    color += float3(0.82f, 0.88f, 1.0f) * (blob(e, 80.9f, -69.8f, 3.6f) * 0.60f + blob(e, 13.2f, -72.8f, 1.7f) * 0.42f) * (0.5f + 0.9f * wisps);
    out.write(float4(sqrt(saturate(color * 0.72f)), 1.0f), gid);
}

// MARK: - Moon

struct Mare { float lat, lon, radius, depth; };
struct Crater { float lat, lon, radius, rays; };

static float3 lunar(float lat, float lon) {
    float a = lat * pi / 180.0f, o = lon * pi / 180.0f;
    return float3(cos(a) * sin(o), sin(a), cos(a) * cos(o));
}
static float degreesBetween(float3 a, float3 b) { return acos(clamp(dot(a, b), -1.0f, 1.0f)) * 180.0f / pi; }

/// Rim, wall, and floor of a crater at r radii from its centre.
static float craterProfile(float r) {
    float bowl = smoothstep(0.0f, 1.0f, r) * 1.05f - 0.95f;
    float rim = exp(-pow((r - 1.0f) * 3.6f, 2.0f)) * 0.42f;
    return (r < 1.0f ? min(bowl, 0.0f) : 0.0f) + rim;
}
static float craterField(float3 p, float cells, float seed) {
    float3 q = p * cells + seed, cell = floor(q);
    float h = 0.0f;
    for (int z = -1; z <= 1; ++z)
    for (int y = -1; y <= 1; ++y)
    for (int x = -1; x <= 1; ++x) {
        float3 c = cell + float3(x, y, z);
        float3 r = hash33(c + 1.7f);
        float size = mix(0.10f, 0.46f, pow(r.x, 3.0f));
        float d = length(q - (c + r.yzx)) / size;
        if (d < 2.0f) h += craterProfile(d) * size;
    }
    return h / cells;
}

static float2 moonSurface(float3 p) {
    const Mare maria[] = {
        { 33, -16, 19.0f, 1.0f }, { 28, 17, 11.5f, 1.0f }, { 8.5f, 31, 13.0f, 1.0f }, { 17, 59, 8.2f, 1.0f },
        { -8, 51, 11.0f, 0.82f }, { -15, 35, 6.0f, 0.9f }, { -21, -17, 11.5f, 0.85f }, { -24, -39, 7.2f, 1.0f },
        { 18, -57, 17.0f, 0.95f }, { 3, -47, 14.0f, 0.88f }, { 42, -52, 11.0f, 0.75f }, { -10, -23, 9.0f, 0.75f },
        { 13, 4, 5.4f, 0.9f }, { 57, -8, 6.5f, 0.62f }, { 56, 14, 6.5f, 0.58f }, { 55, -30, 7.0f, 0.62f }, { 57, 32, 5.0f, 0.5f },
        { 1, -4, 5.5f, 0.62f }, { 38, 30, 4.5f, 0.6f }, { 7, 68, 3.4f, 0.7f }, { 1, 68, 3.2f, 0.6f }, { -38, 90, 9.0f, 0.5f },
        { 22, 38, 4.0f, 0.6f }, { 45, -32, 6.0f, 0.9f }, { -12, -35, 5.0f, 0.6f },
    };
    const Crater craters[] = {
        { -43.3f, -11.4f, 1.6f, 1.0f }, { 9.6f, -20.1f, 1.7f, 0.70f }, { 8.1f, -38.0f, 0.9f, 0.55f }, { 23.7f, -47.4f, 0.9f, 0.60f },
        { -58.4f, -14.4f, 3.6f, 0.0f }, { 51.6f, -9.4f, 1.8f, -1.0f }, { -9.3f, -1.9f, 2.6f, 0.0f }, { -13.4f, -2.8f, 2.0f, 0.0f },
        { -18.2f, -1.9f, 1.7f, 0.0f }, { -5.5f, -68.3f, 3.0f, -1.0f }, { -8.9f, 61.1f, 2.3f, 0.25f }, { -25.1f, 60.4f, 2.9f, 0.0f },
        { -11.4f, 26.4f, 1.7f, 0.0f }, { 16.1f, 46.8f, 0.6f, 0.45f }, { -66.0f, -20.0f, 2.3f, 0.0f }, { -41.1f, 6.0f, 2.1f, 0.0f },
        { 46.7f, 44.4f, 1.5f, 0.0f }, { 50.0f, 17.0f, 1.5f, 0.0f }, { 29.7f, -4.0f, 1.4f, 0.0f }, { -17.6f, -40.1f, 1.8f, 0.0f },
        { 32.0f, 53.0f, 1.4f, 0.3f }, { -32.5f, 54.0f, 2.0f, 0.25f }, { -21.2f, 33.0f, 1.7f, 0.0f }, { -60.0f, 35.0f, 1.9f, 0.2f },
    };
    float3 w = p + float3(fbm(p * 5.0f, 5), fbm(p * 5.0f + 4.0f, 5), fbm(p * 5.0f + 8.0f, 5)) * 0.115f;
    w = normalize(w);
    float sea = 0.0f;
    for (const Mare m : maria) {
        float r = degreesBetween(w, lunar(m.lat, m.lon)) / m.radius;
        sea = max(sea, smoothstep(1.10f, 0.80f, r) * m.depth);
    }
    float rough = fbm(p * 14.0f, 6);
    float highland = 0.80f + rough * 0.42f + fbm(p * 4.0f + 2.0f, 4) * 0.22f;
    float basalt = 0.335f + fbm(p * 9.0f + 6.0f, 5) * 0.16f;
    float albedo = mix(highland, basalt, sea);

    float land = mix(1.0f, 0.22f, sea);
    float height = craterField(p, 7.0f, 0.0f) * land + craterField(p, 15.0f, 5.0f) * mix(1.0f, 0.35f, sea)
                 + craterField(p, 33.0f, 9.0f) * mix(1.0f, 0.5f, sea) + craterField(p, 70.0f, 3.0f) * 0.8f;
    height += rough * 0.010f * land - sea * 0.004f;
    for (const Crater c : craters) {
        float3 at = lunar(c.lat, c.lon);
        float r = degreesBetween(p, at) / c.radius;
        if (r < 2.5f) height += craterProfile(r) * c.radius * 0.0085f;
        if (c.rays < 0.0f) albedo = mix(albedo, 0.30f, smoothstep(1.0f, 0.82f, r));
        if (c.rays > 0.0f) {
            // Ejecta: a bright collar, then streaks thrown far across the disc.
            float3 east = normalize(cross(float3(0, 1, 0), at)), north = cross(at, east);
            float bearing = atan2(dot(p, north), dot(p, east));
            float streak = pow(saturate(0.5f + 1.35f * valueNoise(float3(cos(bearing), sin(bearing), c.lat) * 6.5f)), 3.0f)
                         + 0.5f * pow(saturate(0.5f + 1.35f * valueNoise(float3(cos(bearing), sin(bearing), c.lon) * 17.0f)), 4.0f);
            float reach = exp(-r / (c.rays * 22.0f + 2.0f)) * smoothstep(0.6f, 1.6f, r);
            albedo += c.rays * (streak * reach * 0.42f + exp(-pow(max(r - 1.0f, 0.0f) / 1.5f, 2.0f)) * 0.30f);
        }
    }
    return float2(saturate(albedo), height);
}

/// The near side, north up: rg surface tilt, b albedo.
kernel void solarMoonMap(texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    float size = float(out.get_width());
    float2 q = ((float2(gid) + 0.5f) / size * 2.0f - 1.0f) * float2(1.02f, -1.02f);
    float rr = dot(q, q);
    if (rr > 1.0f) q *= 0.999f / sqrt(rr);
    float3 p = float3(q, sqrt(max(0.0f, 1.0f - dot(q, q))));
    float2 here = moonSurface(p);
    const float e = 0.0045f;
    float dx = moonSurface(normalize(p + float3(e, 0, 0))).y - here.y;
    float dy = moonSurface(normalize(p + float3(0, e, 0))).y - here.y;
    out.write(float4(saturate(float2(dx, dy) / e * 0.42f + 0.5f), here.x, 1.0f), gid);
}

struct MoonVertex {
    float4 position [[position]];
    float2 local;      // disc radii, y up
    float2 scene;
};

vertex MoonVertex solarMoonVertex(uint vid [[vertex_id]], constant SolarUniforms &u [[buffer(0)]]) {
    float2 corner = float2((vid & 1u) ? 1.0f : -1.0f, (vid & 2u) ? 1.0f : -1.0f) * 7.0f;
    MoonVertex out;
    out.local = corner;
    out.scene = u.moonDisc.xy + corner * float2(1.0f, -1.0f) * u.moonDisc.z;
    out.position = clip(out.scene, 0.0f, u);
    return out;
}

/// Added over the sky, as moonlight is: by day the dark side is sky blue.
fragment half4 solarMoon(MoonVertex in [[stage_in]], constant SolarUniforms &u [[buffer(0)]],
                         texture2d<float> map [[texture(0)]], texture2d<float> cloudA [[texture(2)]], texture2d<float> cloudB [[texture(3)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    if (in.scene.y > u.stage.z) discard_fragment();
    float r = length(in.local);
    float2 limb = u.moonAxes.zw;
    float lit = 0.5f * (1.0f + u.moonPhase.x);
    // Glow leans to the lit side and swells with the phase.
    float g = length(in.local - limb * (1.0f - lit) * 0.55f);
    float halo = (0.26f / (1.0f + pow(g * 0.85f, 3.4f)) + 0.060f * exp(-g * 0.62f)) * lit * u.moonDisc.w * mix(0.35f, 1.0f, u.skyLight.w);
    halo *= smoothstep(7.0f, 4.0f, r);
    float3 color = float3(0.74f, 0.84f, 1.0f) * halo;
    float edge = 1.0f - smoothstep(1.0f - 1.1f / u.moonDisc.z, 1.0f + 1.1f / u.moonDisc.z, r);
    if (edge > 0.0f) {
        float2 q = in.local / max(r, 1.0f);
        // Turn the disc so lunar north points where it does tonight.
        float2 a = u.moonAxes.xy;
        float2 face = float2(q.x * a.x + q.y * a.y, -q.x * a.y + q.y * a.x);
        float3 m = map.sample(s, float2(face.x, -face.y) / 1.02f * 0.5f + 0.5f).rgb;
        float2 tilt = (m.xy - 0.5f) / 0.42f;
        tilt = float2(tilt.x * a.x - tilt.y * a.y, tilt.x * a.y + tilt.y * a.x);
        float3 sphere = float3(q, sqrt(saturate(1.0f - dot(q, q))));
        float3 light = float3(limb * u.moonPhase.y, u.moonPhase.x);
        float mu0 = dot(sphere, light);
        // Relief shows where the light rakes across it.
        float3 n = normalize(sphere - float3(tilt, 0.0f) * 1.15f);
        float bumped = dot(n, light);
        float sun = smoothstep(-0.015f, 0.05f, mu0) * saturate(bumped);
        float mu = max(sphere.z, 0.08f);
        // Lommel-Seeliger: the full moon is flat, not shaded like a ball.
        float reflectance = sun / (sun + mu) * 1.55f;
        float albedo = u.moonPhase.w > 0.5f ? m.b : 0.72f;
        float3 surface = mix(float3(0.93f, 0.95f, 1.0f), float3(1.0f, 0.965f, 0.90f), albedo);
        float3 earthshine = float3(0.55f, 0.72f, 1.0f) * albedo * 0.042f * u.moonPhase.z * saturate(1.0f - lit) * (0.5f + 0.5f * sphere.z);
        color += (surface * albedo * reflectance * 0.66f + earthshine) * edge * u.moonDisc.w;
    }
    // Low moons redden like the sun does.
    float level = max(max(u.moonLight.r, u.moonLight.g), max(u.moonLight.b, 1e-6f));
    if (u.moon.w > 0.0f) color *= mix(float3(1.0f), u.moonLight.rgb / level, 0.85f);
    float clear = u.cirrusLight.w > 0.0f ? 1.0f - clouds(ray(in.scene, u), u, cloudA, cloudB).a : 1.0f;
    // Its own exposure: the eye holds detail on the disc whatever the sky does.
    float3 display = filmic(color * clear);
    float alpha = coverage(in.scene.y, u);
    return half4(half3(settled(display * mix(alpha, highlight(alpha), edge), in.position.xy)), 0.0h);
}

// MARK: - Stars

struct SolarStarRecord { float4 equatorial; float4 color; };
struct StarVertex {
    float4 position [[position]];
    float2 local;
    float3 color;
    float spikes [[flat]];
    float sceneY;
};

vertex StarVertex solarStarVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  const device SolarStarRecord *stars [[buffer(1)]], constant SolarUniforms &u [[buffer(0)]],
                                  texture2d<float> cloudA [[texture(2)]], texture2d<float> cloudB [[texture(3)]]) {
    SolarStarRecord star = stars[iid];
    float3 e = star.equatorial.xyz;
    float3 d = float3(dot(u.equatorialX.xyz, e), dot(u.equatorialY.xyz, e), dot(u.equatorialZ.xyz, e));
    StarVertex out;
    out.position = float4(4.0f, 4.0f, 0.0f, 1.0f);
    out.local = 0.0f; out.color = 0.0f; out.spikes = 0.0f; out.sceneY = 0.0f;
    if (d.z < 0.05f || d.y < 0.004f) return out;
    float2 at = project(d, u);
    if (length(at - u.moonDisc.xy) < u.moonDisc.z * step(0.01f, u.moonDisc.w)) return out;
    float magnitude = star.equatorial.w, seed = star.color.w;
    float air = 1.0f / (d.y + 0.03f);
    float flux = pow(10.0f, -0.4f * (magnitude + 0.16f * air));
    // Faint stars wait for the dark; compression keeps them below the bright ones.
    float limit = mix(-1.0f, 7.8f - 1.6f * saturate(u.moon.w), u.moonLight.w);
    float level = pow(flux, 0.30f) * 1.5f * smoothstep(limit, limit - 1.6f, magnitude);
    if (u.cirrusLight.w > 0.0f) level *= pow(1.0f - clouds(d, u, cloudA, cloudB).a, 1.5f);
    if (level < 0.004f) return out;
    float3 color = star.color.rgb;
    if (u.air.w > 0.0f) {
        // Turbulence: brightness and colour both flicker, more toward the horizon.
        float t = u.clock.y, amount = u.air.w * (0.10f + 0.34f * saturate(air / 9.0f));
        float a = sin(t * (2.1f + seed * 3.0f) + seed * 91.0f), b = sin(t * (3.7f + seed * 2.0f) + seed * 47.0f), c = sin(t * 1.1f + seed * 23.0f);
        level *= 1.0f + amount * (a * 0.6f + b * 0.4f) * (0.65f + 0.35f * c);
        color *= 1.0f + amount * 0.7f * float3(b, 0.0f, -b);
    }
    float scale = u.view.w;
    float size = (0.66f + 0.42f * saturate(level) + 0.75f * max(level - 0.9f, 0.0f)) * scale;
    bool bright = magnitude < 1.1f;
    float reach = bright ? 13.0f : 4.0f;
    float2 corner = float2((vid & 1u) ? 1.0f : -1.0f, (vid & 2u) ? 1.0f : -1.0f) * reach;
    out.position = clip(at + corner * size, 0.0f, u);
    out.local = corner;
    out.color = color * level;
    out.spikes = bright ? saturate((1.1f - magnitude) * 0.55f) : 0.0f;
    out.sceneY = at.y;
    return out;
}

fragment half4 solarStar(StarVertex in [[stage_in]], constant SolarUniforms &u [[buffer(0)]]) {
    float r2 = dot(in.local, in.local);
    float light = exp(-r2 * 1.05f) + 0.045f / (1.0f + r2 * 0.9f) * saturate(1.0f - r2 / 169.0f) * step(1e-3f, in.spikes);
    if (in.spikes > 0.0f) {
        float2 a = abs(in.local);
        float cross_ = exp(-a.y * a.y * 5.5f) * exp(-a.x * 0.42f) + exp(-a.x * a.x * 5.5f) * exp(-a.y * 0.42f);
        light += cross_ * 0.20f * in.spikes * saturate(1.0f - r2 / 169.0f);
    }
    float alpha = pinpoint(coverage(in.sceneY, u));
    return half4(half3(settled(saturate(in.color * light) * alpha, in.position.xy)), 0.0h);
}

// MARK: - Meteor

struct MeteorVertex { float4 position [[position]]; float2 local; float sceneY; };

vertex MeteorVertex solarMeteorVertex(uint vid [[vertex_id]], constant SolarUniforms &u [[buffer(0)]]) {
    float2 dir = u.meteor.zw, side = float2(-dir.y, dir.x);
    float along = (vid & 1u) ? 1.0f : 0.0f, across = (vid & 2u) ? 1.0f : -1.0f;
    float width = 3.2f * u.view.w;
    float2 p = u.meteor.xy - dir * u.meteorTail.x * along + dir * width * (1.0f - along) + side * across * width;
    MeteorVertex out;
    out.position = clip(p, 0.0f, u);
    out.local = float2(along, across);
    out.sceneY = p.y;
    return out;
}
fragment half4 solarMeteor(MeteorVertex in [[stage_in]], constant SolarUniforms &u [[buffer(0)]]) {
    float taper = mix(9.0f, 60.0f, in.local.x);
    float light = exp(-in.local.y * in.local.y * taper) * pow(saturate(1.0f - in.local.x), 2.2f) * smoothstep(0.0f, 0.045f, in.local.x);
    float3 color = mix(float3(1.0f, 0.97f, 0.90f), float3(0.45f, 0.95f, 0.72f), smoothstep(0.02f, 0.30f, in.local.x));
    return half4(half3(settled(saturate(color * light * u.meteorTail.y) * pinpoint(coverage(in.sceneY, u)), in.position.xy)), 0.0h);
}

// MARK: - Arc

struct ArcVertex { float4 position [[position]]; float2 local; float sceneY; };

/// The day's path: brighter where the sun has been, with marks at the ends and noon.
vertex ArcVertex solarArcVertex(uint vid [[vertex_id]], constant SolarUniforms &u [[buffer(0)]]) {
    float t = float(vid >> 1u) / 160.0f, side = (vid & 1u) ? 1.0f : -1.0f;
    float angle = t * pi;
    float2 p = float2(-cos(angle) * u.arc.z, -sin(angle) * u.arc.w) + u.arc.xy;
    float2 normal = normalize(float2(-cos(angle) * u.arc.w, -sin(angle) * u.arc.z));
    ArcVertex out;
    p += normal * side * 5.0f * u.view.w;
    out.position = clip(p, 0.0f, u);
    out.local = float2(t, side * 5.0f);
    out.sceneY = p.y;
    return out;
}
fragment half4 solarArc(ArcVertex in [[stage_in]], constant SolarUniforms &u [[buffer(0)]]) {
    float t = in.local.x, y = abs(in.local.y), now = u.air.z - 1.0f;
    float line = smoothstep(1.1f, 0.25f, y) * 0.55f + exp(-y * y * 0.35f) * 0.12f;
    float passed = smoothstep(now + 0.004f, now - 0.004f, t);
    float3 color = mix(float3(0.80f, 0.88f, 1.0f) * 0.40f, float3(1.0f, 0.84f, 0.58f) * 0.85f, passed);
    // Hour ticks fade in away from the ends.
    float tick = abs(fract(t * 12.0f + 0.5f) - 0.5f) / 12.0f * pi * u.arc.z / u.view.w;
    line += smoothstep(1.0f, 0.3f, tick) * smoothstep(4.0f, 3.0f, y) * 0.35f;
    float3 display = themed(color * line, u);
    float alpha = highlight(coverage(in.sceneY, u)) * line;
    return u.composition.z > 0.5f ? half4(half3(float3(0.25f, 0.32f, 0.42f) * alpha), half(alpha)) : half4(half3(display * highlight(coverage(in.sceneY, u))), 0.0h);
}
