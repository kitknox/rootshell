// AquariumPlants.metal
// rootshell
// Kelp, seagrass, anemones and torch coral: everything rooted that moves with
// the current.

#include "AquariumLighting.h"

struct AQPlantSurface {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float3 local;     // along, across -1...1, distance from the root
    float3 style [[flat]];   // seed, tone, part (stipe, float, blade, tentacle, grass)
};

/// Where the current has pushed a point `y` above the seabed, and the slope there.
static float2x2 aqCurrent(float y, float phase, constant AQUniforms &u) {
    float t = u.camera.w, strength = u.composition.w;
    float bend = y * y * 0.020f;
    float a = t * 0.4375f + phase - y * 0.42f, b = t * 0.75f + phase * 1.3f - y * 0.9f, c = t * 0.3125f + phase * 0.7f - y * 0.5f;
    float2 offset = strength * float2(bend * (0.55f + sin(a)) + 0.030f * y * sin(b), bend * 0.6f * sin(c) + 0.016f * y * cos(b));
    float2 slope = strength * float2(0.040f * y * (0.55f + sin(a)) - 0.42f * bend * cos(a) + 0.030f * sin(b),
                                     0.024f * y * sin(c) - 0.30f * bend * cos(c));
    return float2x2(offset, slope);
}
struct AQPlantPoint { float3 position; float3 normal; float3 local; float part; };

/// Giant kelp: a thin stipe, a gas float at the foot of every blade, and long
/// ruffled blades that stream with the current.
static AQPlantPoint aqKelp(uint vid, AQFrond frond, AQInstance plant, constant AQUniforms &u) {
    AQPlantPoint out;
    float height = plant.parameters.w, phase = plant.parameters.z;
    // The current runs one way for every plant, however the plant is turned.
    float2x2 turn = float2x2(float2(plant.model[0].x, plant.model[2].x), float2(plant.model[0].z, plant.model[2].z));
    float seed = frond.style.x * 1.37f + frond.style.z;
    float2 uv = float2(vid % 7, vid / 7) / float2(6, 20);
    float t = u.camera.w, strength = u.composition.w;
    if (frond.style.w < 0) {
        // Stipe: the same lattice rolled into a tube.
        float y = mix(frond.root.y, frond.root.y + frond.root.w, uv.y) * height;
        float2x2 c = turn * aqCurrent(y, phase, u);
        float wander = 0.05f * sin(y * 1.9f + frond.style.z) * smoothstep(0.0f, 1.0f, y);
        float angle = uv.x * 2 * M_PI_F;
        float radius = 0.020f * mix(1.25f, 0.45f, y / height) + 0.075f * exp(-y * 9.0f);
        // The growing tip draws out to a point.
        radius *= smoothstep(1.0f, 0.90f, frond.root.y + frond.root.w * uv.y + (1.0f - frond.style.x));
        float3 radial = float3(cos(angle), 0, sin(angle));
        out.position = float3(c[0].x + wander + frond.root.x, y, c[0].y + frond.root.z) + radial * radius;
        out.normal = normalize(radial - float3(0, dot(radial.xz, c[1]), 0));
        out.local = float3(uv.y, 0, 0);
        out.part = 0;
        return out;
    }
    float y0 = frond.root.y * height;
    float2x2 c = turn * aqCurrent(y0, phase, u);
    float wander = 0.05f * sin(y0 * 1.9f + frond.style.z) * smoothstep(0.0f, 1.0f, y0);
    float3 root = float3(c[0].x + wander + frond.root.x, y0, c[0].y + frond.root.z);
    float s = uv.y, across = uv.x * 2 - 1;
    float len = frond.root.w, width = frond.direction.w;
    // The blade's spine leaves sideways, then droops and trails downstream.
    float3 heading = normalize(frond.direction.xyz + float3(c[1].x * 2.0f + strength * 0.35f, 0, c[1].y * 2.0f));
    float swing = sin(t * 0.8125f + seed * 3.0f - s * 2.4f) * strength;
    float flap = sin(t * 1.1875f + seed * 5.0f - s * 5.0f) * strength;
    float reach = s * len;
    float3 spine = root + heading * reach * (1.0f - 0.18f * s)
                 + float3(0, len * (0.30f * s - 0.62f * s * s) * frond.direction.y + 0.10f * len * swing * s * s, 0)
                 + float3(0.10f * swing, 0.045f * flap, 0.14f * flap) * len * s * s;
    float3 along = normalize(heading * (1.0f - 0.36f * s) + float3(0, 0.30f - 1.24f * s, 0) * frond.direction.y + float3(0, 0.2f * swing * s, 0.28f * flap * s));
    float3 side = normalize(cross(along, float3(0.12f, 1, 0.22f)));
    float3 face = cross(side, along);
    float roll = frond.style.y + s * frond.style.w + 0.35f * swing * s;
    float3 w = side * cos(roll) + face * sin(roll), n = face * cos(roll) - side * sin(roll);
    // A float the size of an olive, a short neck, then the blade.
    float outline = smoothstep(0.10f, 0.32f, s) * pow(max(1.0f - s, 0.0f), 0.55f) * 1.12f;
    float breadth = max(width * outline, 0.010f);
    float ruffle = sin(s * len * 21.0f + seed * 7.0f + across * 0.9f) * 0.24f * width * outline * abs(across) * across * across;
    float cup = (across * across - 0.4f) * width * 0.16f * outline;
    float3 flat = spine + w * across * breadth + n * (ruffle * sign(across) + cup);
    float angle = uv.x * 2 * M_PI_F;
    float swell = 0.036f * sqrt(saturate(1.0f - pow((s - 0.07f) / 0.062f, 2.0f)));
    float3 round = spine + (w * cos(angle) + n * sin(angle)) * max(swell, 0.007f);
    bool isBulb = s < 0.135f;
    out.position = isBulb ? round : flat;
    float slope = cos(s * len * 21.0f + seed * 7.0f + across * 0.9f) * 21.0f * 0.24f * width * outline * abs(across) * across * across;
    out.normal = isBulb ? normalize(w * cos(angle) + n * sin(angle)) : normalize(n - along * slope * sign(across) * 0.8f - w * across * 0.45f);
    out.local = float3(s, across, reach);
    out.part = isBulb ? 1.0f : 2.0f;
    return out;
}

/// A tentacle: a soft tube that lags the swell, swollen just below its tip.
static AQPlantPoint aqTentacle(uint vid, AQFrond frond, float phase, constant AQUniforms &u) {
    AQPlantPoint out;
    // Rings crowd toward the tip, which has to look round.
    float s = 1.0f - pow(saturate(1.0f - float(vid / 9) / 12.0f), 1.7f), angle = float(vid % 9) / 8.0f * 2 * M_PI_F;
    float t = u.camera.w, strength = 0.35f + 0.65f * u.composition.w;
    float3 dir = frond.direction.xyz;
    float along = min(s / 0.92f, 1.0f);
    float len = frond.root.w * (0.94f + 0.06f * sin(t * 0.5f + frond.style.z));
    // Each tentacle follows the swell a beat after its neighbor upstream.
    float beat = phase + frond.root.x * 2.6f + frond.root.z * 1.4f;
    float2 push = float2(sin(t * 0.875f - beat - along * 1.5f) + 0.45f * sin(t * 1.4375f - beat * 1.7f - along * 2.6f + frond.style.z),
                         0.8f * sin(t * 0.6875f - beat * 0.8f - along * 1.8f + frond.style.z * 0.6f));
    float3 lean = float3(push.x + 0.35f, -0.10f * abs(push.x), push.y) * strength * 0.42f;
    float3 curl = normalize(float3(-dir.z, 0.2f, dir.x)) * sin(along * 3.0f + frond.style.y) * 0.13f;
    float3 at = frond.root.xyz + len * (dir * along + (lean + curl) * along * along + float3(0, 0.30f * along * (1.0f - along) - 0.26f * along * along * (1.0f - dir.y), 0));
    float3 tangent = normalize(dir + (lean + curl) * 2.0f * along + float3(0, 0.30f - 0.60f * along - 0.52f * along * (1.0f - dir.y), 0));
    float3 x = normalize(cross(tangent, abs(tangent.y) < 0.95f ? float3(0, 1, 0) : float3(1, 0, 0)));
    float3 z = cross(tangent, x);
    float cap = smoothstep(0.92f, 1.0f, s);
    // Fingers swell a little under the tip, bubble-tips a lot; torch tips are beads.
    int pattern = int(frond.style.w + 0.5f);
    float swell = pattern == 0 ? 0.62f * exp(-pow((along - 0.86f) / 0.10f, 2.0f))
                : pattern == 1 ? 1.05f * exp(-pow((along - 0.78f) / 0.17f, 2.0f))
                               : 1.10f * smoothstep(0.84f, 0.96f, along);
    float radius = frond.direction.w * (1.05f - 0.42f * along + swell);
    float3 radial = x * cos(angle) + z * sin(angle);
    float round = sqrt(saturate(1.0f - cap * cap));
    out.position = at + radial * radius * round + tangent * radius * cap;
    out.normal = normalize(radial * max(round, 0.02f) + tangent * cap);
    out.local = float3(along, cos(angle), s);
    out.part = 3;
    return out;
}

/// Seagrass: flat straps that arc over, with gusts crossing the whole meadow.
static AQPlantPoint aqGrass(uint vid, AQFrond frond, AQInstance plant, constant AQUniforms &u) {
    AQPlantPoint out;
    float s = float(vid / 3) / 7.0f, across = float(vid % 3) - 1.0f;
    float t = u.camera.w, strength = u.composition.w, height = plant.parameters.w;
    float2x2 turn = float2x2(float2(plant.model[0].x, plant.model[2].x), float2(plant.model[0].z, plant.model[2].z));
    float2 at = plant.model[3].xz;
    float gust = t * 0.6875f - at.x * 0.85f - at.y * 0.40f;
    float flutter = sin(t * 1.625f - at.x * 1.9f + frond.style.z);
    float2 push = turn * (strength * float2(0.42f + 0.40f * sin(gust) + 0.13f * flutter, 0.16f * sin(gust * 0.8f + 1.7f)));
    float len = frond.root.w * height;
    // A strap bends more the farther it is from its root, and keeps its length.
    float2 bend = frond.direction.xz * (0.55f + s) + push * s * 1.15f;
    float droop = min(dot(bend, bend), 1.6f);
    out.position = frond.root.xyz * height + float3(bend.x, 1.0f - 0.34f * droop, bend.y) * len * s;
    float3 along = normalize(float3(bend.x * 1.7f, 1.0f - 0.80f * droop, bend.y * 1.7f));
    float roll = frond.style.x + frond.style.w * s;
    float3 side = normalize(cross(along, float3(sin(roll), 0.15f, cos(roll))));
    float outline = sqrt(saturate(1.0f - pow(saturate((s - 0.80f) / 0.20f), 2.0f))) * (0.72f + 0.28f * smoothstep(0.0f, 0.3f, s));
    out.position += side * across * frond.direction.w * max(outline, 0.08f);
    out.normal = normalize(cross(side, along) + side * across * 0.35f);
    // Light fades down between the blades, most of all where the drift is thick.
    float open = mix(mix(0.85f, 0.38f, plant.detail.x), 1.0f, smoothstep(0.0f, 0.65f, s));
    out.local = float3(s, open, frond.style.y);
    out.part = 4;
    return out;
}

static float4 aqPlantWorld(AQPlantPoint p, AQInstance plant) { return plant.model * float4(p.position, 1); }

static AQPlantSurface aqPlantSurface(AQPlantPoint p, AQInstance plant, AQFrond frond, constant AQUniforms &u) {
    AQPlantSurface out;
    out.world = aqPlantWorld(p, plant).xyz;
    out.normal = normalize((plant.model * float4(p.normal, 0)).xyz);
    out.position = u.viewProjection * float4(out.world, 1);
    out.local = p.local;
    out.style = float3(frond.style.x + frond.style.z, plant.parameters.y, p.part);
    return out;
}

vertex AQPlantSurface aquariumKelpVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                         const device AQFrond *fronds [[buffer(0)]], const device AQInstance *plants [[buffer(1)]],
                                         constant AQUniforms &u [[buffer(2)]], constant uint &frondCount [[buffer(3)]]) {
    AQFrond frond = fronds[iid % frondCount];
    AQInstance plant = plants[iid / frondCount];
    return aqPlantSurface(aqKelp(vid, frond, plant, u), plant, frond, u);
}
vertex float4 aquariumKelpShadowVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                       const device AQFrond *fronds [[buffer(0)]], const device AQInstance *plants [[buffer(1)]],
                                       constant AQUniforms &u [[buffer(2)]], constant uint &frondCount [[buffer(3)]]) {
    AQInstance plant = plants[iid / frondCount];
    return u.keyProjection * aqPlantWorld(aqKelp(vid, fronds[iid % frondCount], plant, u), plant);
}
vertex AQPlantSurface aquariumTentacleVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                             const device AQFrond *fronds [[buffer(0)]], const device AQInstance *plants [[buffer(1)]],
                                             constant AQUniforms &u [[buffer(2)]], constant uint &frondCount [[buffer(3)]]) {
    AQFrond frond = fronds[iid % frondCount];
    AQInstance plant = plants[iid / frondCount];
    return aqPlantSurface(aqTentacle(vid, frond, plant.parameters.z, u), plant, frond, u);
}
vertex float4 aquariumTentacleShadowVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                           const device AQFrond *fronds [[buffer(0)]], const device AQInstance *plants [[buffer(1)]],
                                           constant AQUniforms &u [[buffer(2)]], constant uint &frondCount [[buffer(3)]]) {
    AQInstance plant = plants[iid / frondCount];
    return u.keyProjection * aqPlantWorld(aqTentacle(vid, fronds[iid % frondCount], plant.parameters.z, u), plant);
}
vertex AQPlantSurface aquariumGrassVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                          const device AQFrond *fronds [[buffer(0)]], const device AQInstance *plants [[buffer(1)]],
                                          constant AQUniforms &u [[buffer(2)]], constant uint &frondCount [[buffer(3)]]) {
    AQFrond frond = fronds[iid % frondCount];
    AQInstance plant = plants[iid / frondCount];
    return aqPlantSurface(aqGrass(vid, frond, plant, u), plant, frond, u);
}
vertex float4 aquariumGrassShadowVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                        const device AQFrond *fronds [[buffer(0)]], const device AQInstance *plants [[buffer(1)]],
                                        constant AQUniforms &u [[buffer(2)]], constant uint &frondCount [[buffer(3)]]) {
    AQInstance plant = plants[iid / frondCount];
    return u.keyProjection * aqPlantWorld(aqGrass(vid, fronds[iid % frondCount], plant, u), plant);
}

/// Living tissue: the shaded stem, its paler upper half, and the tips.
struct AQPolypTone { float3 low; float3 high; float3 tip; };
constant AQPolypTone aqPolypTones[5] = {
    { float3(0.230f, 0.165f, 0.070f), float3(0.330f, 0.300f, 0.130f), float3(0.620f, 0.250f, 0.560f) },
    { float3(0.075f, 0.165f, 0.060f), float3(0.170f, 0.340f, 0.120f), float3(0.360f, 0.240f, 0.640f) },
    { float3(0.290f, 0.240f, 0.150f), float3(0.520f, 0.470f, 0.320f), float3(0.560f, 0.680f, 0.220f) },
    { float3(0.300f, 0.070f, 0.065f), float3(0.520f, 0.160f, 0.120f), float3(0.660f, 0.330f, 0.280f) },
    { float3(0.150f, 0.115f, 0.070f), float3(0.240f, 0.250f, 0.170f), float3(0.160f, 0.590f, 0.520f) }
};

fragment half4 aquariumPlantFragment(AQPlantSurface in [[stage_in]], constant AQUniforms &u [[buffer(2)]],
                                     texture2d<float> caustics [[texture(6)]], depth2d<float> shadow [[texture(7)]],
                                     depth2d<float> reefShadow [[texture(8)]]) {
    float3 V = normalize(u.camera.xyz - in.world), L = u.light.xyz;
    float3 N = normalize(in.normal);
    if (dot(N, V) < 0) N = -N;
    float key = aqMovingShadow(in.world + N * 0.02f, shadow, u) * aqReefShadow(in.world + N * 0.03f, reefShadow, u);
    float3 light = u.lightColor.rgb * u.light.w * aqCausticLight(float3(aqCaustic(in.world, caustics, 1.0f, u)), u);
    float facing = dot(N, L), rim = pow(1.0f - saturate(dot(N, V)), 3.0f);
    float3 color;
    if (in.style.z > 2.5f && in.style.z < 3.5f) {
        // Anemone flesh: light soaks in and glows out through the thin edges.
        AQPolypTone tone = aqPolypTones[clamp(int(in.style.y + 0.5f), 0, 4)];
        float along = in.local.x;
        float tip = smoothstep(0.86f, 0.99f, along);
        float3 albedo = mix(mix(tone.low, tone.high, along), tone.tip, tip * 0.85f);
        float bead = 0.92f + 0.08f * sin(along * 60.0f);
        float depth = mix(0.22f, 1.0f, smoothstep(0.0f, 0.55f, along));
        float wrap = saturate((facing + 0.55f) / 1.55f);
        color = albedo * bead * (light * key * (wrap * 1.05f + 0.30f * rim) + aqEnvironment(N, u) * 1.15f) * depth;
        color += tone.high * float3(0.34f, 0.46f, 0.42f) * rim * depth * (u.fill.rgb * 2.0f + light * 0.22f * key);
        color += tip * tone.tip * 0.09f * (u.fill.rgb * 3.0f + 0.15f);
    } else {
        float tone = fract(in.style.x * 7.13f + in.style.y);
        float3 olive = mix(float3(0.125f, 0.105f, 0.018f), float3(0.215f, 0.165f, 0.026f), tone);
        float3 gold = float3(0.62f, 0.46f, 0.055f) * (0.75f + 0.5f * tone);
        float thin = 1.0f, sheltered = 1.0f;
        float3 albedo = olive;
        if (in.style.z > 3.5f) {
            // A pale sheath at the foot; old tips brown and furred with tiny life.
            float s = in.local.x, age = in.local.z;
            float worn = smoothstep(0.40f + 0.50f * age, 1.10f, s);
            albedo = mix(float3(0.105f, 0.155f, 0.048f), float3(0.205f, 0.235f, 0.080f), 0.5f * tone + 0.5f * age);
            albedo = mix(albedo, float3(0.270f, 0.230f, 0.135f), worn * 0.80f);
            albedo = mix(float3(0.300f, 0.270f, 0.170f), albedo, smoothstep(0.02f, 0.20f, s));
            gold = mix(float3(0.260f, 0.360f, 0.070f), float3(0.400f, 0.340f, 0.120f), worn) * (0.7f + 0.5f * tone);
            thin = 0.85f;
            sheltered = in.local.y;
        } else if (in.style.z > 1.5f) {
            // Corrugations run along the blade; old blades spot and fray.
            float ribs = sin(in.local.y * 17.0f + 2.5f * sin(in.local.z * 6.0f + in.style.x)) * 0.5f + 0.5f;
            albedo *= 0.80f + 0.34f * ribs;
            thin = 0.62f + 0.38f * ribs;
            albedo = mix(albedo, float3(0.30f, 0.215f, 0.040f), smoothstep(0.55f, 1.0f, abs(in.local.y)) * 0.55f);
            N = normalize(N + 0.16f * (ribs - 0.5f) * cross(N, L));
        } else if (in.style.z > 0.5f) {
            albedo = float3(0.30f, 0.235f, 0.045f);
        } else {
            thin = 0;
            albedo *= 1.5f;
        }
        float lit = saturate(facing) * 0.80f;
        // Backlit blades light up gold, the color left after the pigment.
        float through = saturate(-facing) * thin;
        light = min(light, u.lightColor.rgb * u.light.w * 1.9f);
        color = albedo * (light * key * lit * 0.85f + aqEnvironment(N, u) * 0.80f)
              + gold * light * key * (through * 0.62f + 0.05f * thin)
              + gold * aqEnvironment(-N, u) * thin * 0.34f;
        color *= sheltered;
        float3 H = normalize(L + V);
        color += (light * key * pow(saturate(dot(N, H)), 46.0f) * 0.10f + aqEnvironment(reflect(-V, N), u) * rim * 0.10f) * sheltered;
    }
    return half4(half3(aqSubmerge(color, in.world, u)), aqShaftsBefore(in.world, u));
}
