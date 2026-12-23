// AquariumReef.metal
// rootshell
// The still part of the aquarium: sand, live rock, corals and sponges. Each pass
// renders one lens, light and sky sample; AquariumPlate averages them into
// textures the live frame relights with moving caustics and shadows.

#include "AquariumShaderCommon.h"

enum AQReefKind { AQSand = 0, AQRock = 1, AQBrain = 2, AQShelf = 3, AQSponge = 4, AQBranching = 5, AQFan = 6,
                  AQLeather = 7, AQClam = 8, AQStar = 9, AQUrchin = 10, AQWhip = 11 };

struct AQReefSurface {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float3 local;
    float3 detail;   // surface coordinate; z growing tip
    float cavity;
    uint item [[flat]];
};

// MARK: Shapes

/// Octahedral sphere: the middle of the square is up, its corners are down.
static float3 aqOcta(float2 uv) {
    float2 p = uv * 2.0f - 1.0f;
    float3 n = float3(p.x, 1.0f - abs(p.x) - abs(p.y), p.y);
    if (n.y < 0) n.xz = (1.0f - abs(n.zx)) * select(float2(-1), float2(1), n.xz >= 0);
    return normalize(n);
}

/// Random stripes of constant width, like the valleys of a brain coral.
static float aqMaze(float3 p, float frequency) {
    float3 fl = floor(p), f = p - fl;
    int3 i = int3(fl);
    float2 sum = 0;
    for (int z = -1; z <= 1; ++z) for (int y = -1; y <= 1; ++y) for (int x = -1; x <= 1; ++x) {
        int3 o = int3(x, y, z);
        float3 h = aqHash3(i + o), k = aqHash3((i + o) * 3 + 91);
        float3 d = f - float3(o) - h;
        float weight = exp(-2.6f * dot(d, d));
        float phase = 2 * M_PI_F * frequency * dot(normalize(k * 2 - 1 + 1e-3f), d) + h.x * 6.0f;
        sum += weight * float2(cos(phase), sin(phase));
    }
    return sum.x / max(length(sum), 1e-4f);
}

static float3 aqRockPoint(float3 n, float seed, thread float &cavity) {
    float3 q = n * 1.15f + float3(seed * 7.13f, seed * 3.71f, seed * 5.29f);
    float3 warp = float3(aqNoise(q * 1.25f), aqNoise(q * 1.25f + 31.7f), aqNoise(q * 1.25f + 67.1f));
    float3 w = q + warp * 0.35f;
    float crevice = pow(saturate(1.0f - abs(aqNoise(w * 1.7f)) * 1.9f), 3.0f);
    float3 cell = aqCells(w * 3.1f);
    float pit = 1.0f - smoothstep(0.10f, 0.46f, cell.x);
    pit *= step(0.42f, cell.z);
    float3 small = aqCells(w * 7.7f + 13.0f);
    float knob = 1.0f - smoothstep(0.0f, 0.62f, small.x);
    float radius = 0.92f + 0.20f * aqNoise(q * 0.9f + 5.0f) + 0.11f * aqNoise(w * 2.2f)
                 - 0.17f * crevice - 0.15f * pit + 0.045f * knob + 0.030f * aqNoise(w * 8.0f);
    cavity = saturate(1.0f - 0.75f * crevice - 0.85f * pit) * (0.72f + 0.28f * knob);
    return n * radius + warp * 0.15f;
}

static float3 aqBrainPoint(float3 n, float seed, thread float &cavity) {
    float3 q = n + seed * 3.17f;
    float ridge = aqMaze(q * 3.4f, 1.95f);
    float lump = aqNoise(q * 1.6f);
    cavity = 0.30f + 0.70f * smoothstep(-0.9f, 0.55f, ridge);
    return n * (0.94f + 0.07f * lump + 0.022f * smoothstep(-0.8f, 0.8f, ridge));
}

/// A whorled plate: out along the top, over a rounded lip, and back beneath.
static float3 aqShelfPoint(float2 uv, float seed, float sweep, thread float &cavity) {
    float a = (uv.x - 0.5f) * sweep + seed;
    float side = uv.y < 0.5f ? 1.0f : -1.0f;
    float r = 1.0f - abs(uv.y * 2.0f - 1.0f);
    float edge = 0.80f + 0.13f * sin(a * 2.0f + seed * 5.0f) + 0.07f * sin(a * 5.0f + seed) + 0.035f * sin(a * 11.0f + seed * 3.0f);
    // The sweep's ends curl shut instead of showing a cut.
    float ends = smoothstep(0.0f, 0.16f, uv.x) * smoothstep(0.0f, 0.16f, 1.0f - uv.x);
    float radius = r * edge * mix(0.45f, 1.0f, ends);
    float ruffle = r * r * (0.10f * sin(a * 4.0f + seed * 2.0f) + 0.045f * sin(a * 9.0f + seed * 4.0f));
    float y = 0.34f * r * r - 0.06f * r + ruffle;
    float thick = 0.022f * sqrt(saturate(1.0f - r * r)) + 0.012f * (1.0f - r);
    cavity = side > 0 ? mix(0.55f, 1.0f, smoothstep(0.0f, 0.55f, r)) : 0.55f;
    return float3(cos(a) * radius, y + side * thick, sin(a) * radius);
}

/// A hollow tube, slightly bent and lumpy, open at the top.
static float3 aqSpongePoint(float2 uv, float seed, float bore, float fluted, thread float &cavity) {
    float a = uv.x * 2 * M_PI_F;
    float outside = saturate(uv.y / 0.62f), inside = saturate((uv.y - 0.70f) / 0.30f);
    float lip = saturate((uv.y - 0.62f) / 0.08f);
    float y = outside - inside * 0.55f + 0.030f * sin(lip * M_PI_F);
    float body = 0.115f + 0.055f * smoothstep(0.0f, 0.85f, y) - 0.020f * smoothstep(0.86f, 1.0f, y);
    float radius = mix(body, body * bore, lip) * (1.0f - 0.25f * inside);
    float3 q = float3(cos(a), y * 4.0f, sin(a)) * 1.5f + seed * 9.1f;
    if (lip < 1) radius += 0.026f * aqNoise(q) + 0.014f * aqNoise(q * 3.0f);
    // Barrel sponges grow in deep vertical flutes.
    radius += fluted * 0.030f * (0.5f + 0.5f * cos(a * 17.0f + 0.4f * aqNoise(q * 0.7f))) * (1.0f - 0.5f * lip);
    float2 bend = float2(sin(seed * 12.0f), cos(seed * 17.0f)) * 0.16f * y * y;
    cavity = mix(1.0f, 0.10f, smoothstep(0.0f, 0.55f, inside)) * mix(0.55f, 1.0f, smoothstep(0.0f, 0.25f, y));
    return float3(cos(a) * radius + bend.x, y, sin(a) * radius + bend.y);
}

/// Rounded finger strokes, with a gentle bow and a little pressure variation.
/// Distance is normalized by the finger width.
static float aqSandStroke(float2 p, float2 start, float2 end, float bow, float radius) {
    float2 axis = end - start;
    float t = saturate(dot(p - start, axis) / dot(axis, axis));
    float2 side = normalize(float2(-axis.y, axis.x));
    float2 center = mix(start, end, t) + side * (bow * 4.0f * t * (1.0f - t));
    float pressure = 0.86f + 0.14f * sin(t * M_PI_F);
    return length(p - center) / (radius * pressure);
}
constant float2 aqSignatureCenter = float2(0, 0.55f);
constant float2 aqSignatureExtent = float2(1.60f, 3.10f);

/// The rootshell hash, drawn by a finger in the open sand. x is how far into a
/// groove a point is, y the bank of sand pushed up beside it. The long depth
/// axis keeps the mark legible at the camera's shallow angle.
static float2 aqSandSignature(float2 world) {
    float2 p = float2(world.x / 0.74f, -(world.y - aqSignatureCenter.y) / 1.95f);
    if (any(abs(p) > float2(1.6f, 1.4f))) return 0;
    float3 q = float3(world.x, 0, world.y);
    p += 0.030f * float2(aqNoise(q * 2.4f + 3.0f), aqNoise(q * 2.4f + 8.0f));
    float4 d = float4(aqSandStroke(p, float2(-0.62f, -1.02f), float2(-0.28f, 1.04f), 0.025f, 0.135f),
                      aqSandStroke(p, float2(0.24f, -1.00f), float2(0.57f, 0.98f), -0.018f, 0.130f),
                      aqSandStroke(p, float2(-1.02f, -0.38f), float2(0.94f, -0.28f), 0.022f, 0.165f),
                      aqSandStroke(p, float2(-0.91f, 0.34f), float2(1.04f, 0.43f), -0.025f, 0.165f));
    // Loose sand slumps, so the edge of each groove wanders.
    d *= 1.0f + 0.16f * aqNoise(q * 9.0f) + 0.07f * aqNoise(q * 23.0f);
    float4 cut = 1.0f - smoothstep(0.12f, 1.12f, d);
    float4 pile = smoothstep(0.75f, 1.30f, d) * (1.0f - smoothstep(1.30f, 2.25f, d));
    float groove = 1.0f - (1.0f - cut.x) * (1.0f - cut.y) * (1.0f - cut.z) * (1.0f - cut.w);
    float bank = max(max(pile.x, pile.y), max(pile.z, pile.w)) * (1.0f - groove) * (0.75f + 0.45f * aqNoise(q * 6.0f + 20.0f));
    return float2(groove, bank);
}

/// A toadstool leather coral: a smooth stalk under a domed cap whose rim hangs in folds.
static float3 aqLeatherPoint(float2 uv, float seed, thread float &cavity) {
    float a = uv.x * 2 * M_PI_F, v = uv.y;
    float wave = 0.55f * sin(a * 5.0f + seed) + 0.32f * sin(a * 8.0f + seed * 2.3f) + 0.18f * sin(a * 13.0f + seed * 3.1f);
    float rim = 1.0f + 0.10f * wave, lip = 0.74f + 0.17f * wave;
    float stalk = 0.40f + 0.035f * sin(a * 3.0f + seed);
    float r, y;
    if (v < 0.24f) {
        float t = v / 0.24f;
        r = stalk * (1.25f - 0.25f * t); y = t * 0.55f; cavity = mix(0.55f, 0.85f, t);
    } else if (v < 0.44f) {
        float t = (v - 0.24f) / 0.20f;
        r = mix(stalk, rim, t); y = mix(0.55f, lip - 0.05f, t * t); cavity = mix(0.42f, 0.85f, t);
    } else if (v < 0.50f) {
        float t = (v - 0.44f) / 0.06f;
        r = rim + 0.045f * sin(t * M_PI_F); y = mix(lip - 0.05f, lip + 0.05f, t); cavity = 1;
    } else {
        // The folds run in from the rim and smooth out over the dome.
        float t = (v - 0.50f) / 0.50f, fold = pow(1.0f - t, 1.6f);
        float dome = 0.98f - 0.05f * cos(a * 2.0f + seed) * t * (1.0f - t);
        r = rim * (1.0f - 0.99f * t);
        y = mix(dome, lip + 0.05f, fold);
        cavity = mix(1.0f, 0.62f + 0.38f * smoothstep(-0.7f, 0.5f, wave), fold);
    }
    return float3(cos(a) * r, y, sin(a) * r);
}

/// A giant clam: a deep shell of broad folds that lock together along a zigzag
/// lip, and a two-lobed mantle spilling over it on either side of the seam.
static float3 aqClamPoint(float2 uv, float seed, thread float &cavity) {
    float a = uv.x * 2 * M_PI_F, v = uv.y;
    float2 oval = float2(cos(a), sin(a) * 0.56f);
    float broad = smoothstep(0.10f, 0.45f, abs(sin(a)));
    float fold = cos(cos(a) * 9.5f + (sin(a) > 0 ? 0.0f : M_PI_F) + seed * 0.1f) * broad;
    float gape = 0.60f + 0.10f * fold - 0.05f * oval.x * oval.x;
    float r, y;
    if (v < 0.42f) {
        float t = v / 0.42f, th = t * M_PI_F * 0.5f;
        r = sin(th) * (0.98f + 0.075f * fold * t); y = gape * (1.0f - cos(th)); cavity = mix(0.50f, 1.0f, t) * (0.82f + 0.18f * fold);
    } else if (v < 0.48f) {
        float t = (v - 0.42f) / 0.06f;
        r = mix(0.98f + 0.075f * fold, 0.94f, t); y = gape + 0.03f * sin(t * M_PI_F); cavity = 1;
    } else {
        float t = (v - 0.48f) / 0.52f;
        r = 0.94f * (1.0f - 0.99f * t);
        float across = abs(oval.y * r), along = abs(oval.x * r);
        // Lobes swell beside the seam, which closes toward both ends.
        float seam = exp(-pow(across / 0.055f, 2.0f)) * (1.0f - smoothstep(0.62f, 0.84f, along));
        float swell = 0.13f * sin(min(across / 0.42f, 1.0f) * M_PI_F * 0.8f + 0.25f) * (1.0f - 0.6f * along * along);
        y = mix(gape, 0.60f, smoothstep(0.0f, 0.55f, t)) + 0.01f + swell * smoothstep(0.0f, 0.25f, t) - 0.13f * seam;
        cavity = mix(1.0f, 0.16f, seam);
    }
    return float3(oval.x * r, y, oval.y * r);
}

/// A sea star: five plump arms, slightly curled, flat beneath.
static float3 aqStarPoint(float2 uv, float seed, thread float &cavity) {
    float a = uv.x * 2 * M_PI_F, v = uv.y;
    float arm = pow(0.5f + 0.5f * cos(5.0f * a + 0.25f * sin(a * 3.0f + seed)), 1.9f);
    float reach = (0.22f + 0.78f * arm) * (1.0f + 0.08f * sin(a * 2.0f + seed * 4.0f));
    bool top = v > 0.5f;
    float t = top ? (1.0f - v) / 0.5f : v / 0.5f;
    float r = reach * max(t, 0.012f);
    float round = sqrt(saturate(1.0f - t * t));
    float y = top ? (0.10f + 0.07f * arm) * round + 0.12f * arm * pow(t, 3.0f) * (0.5f + 0.5f * sin(a * 2.0f + seed))
                  : -0.012f * round;
    cavity = top ? 1.0f : 0.45f;
    return float3(cos(a) * r, y, sin(a) * r);
}

/// Long swells under the ripples.
static float aqDune(float2 p) {
    float dune = 0.17f * aqNoise(float3(p.x * 0.23f, p.y * 0.30f, 3.1f)) + 0.07f * aqNoise(float3(p.x * 0.55f, p.y * 0.7f, 9.4f));
    return aqFloorHeight + dune;
}
/// The dense patch of floor that carries the mark; it meets the rest flush.
static float aqSignedDune(float2 p) {
    float2 mark = aqSandSignature(p);
    return aqDune(p) - 0.115f * mark.x + 0.056f * mark.y;
}

static float3 aqReefPoint(AQReefItem item, float2 uv, thread float3 &normal, thread float &cavity) {
    int kind = int(item.shape.x + 0.5f);
    float seed = item.shape.y;
    float scratch;
    const float e = 0.004f;
    float3 p, a, b;
    if (kind == AQRock || kind == AQBrain) {
        float3 n = aqOcta(uv);
        float3 t = normalize(cross(n, abs(n.y) < 0.9f ? float3(0,1,0) : float3(1,0,0)));
        float3 s = cross(n, t);
        float3 na = normalize(n + t * e * 2), nb = normalize(n + s * e * 2);
        if (kind == AQRock) {
            p = aqRockPoint(n, seed, cavity);
            a = aqRockPoint(na, seed, scratch); b = aqRockPoint(nb, seed, scratch);
        } else {
            p = aqBrainPoint(n, seed, cavity);
            a = aqBrainPoint(na, seed, scratch); b = aqBrainPoint(nb, seed, scratch);
        }
        normal = cross(b - p, a - p);
        if (dot(normal, n) < 0) normal = -normal;
    } else if (kind == AQShelf) {
        float du = uv.x > 0.5f ? -e : e, dv = uv.y > 0.5f ? -e : e;
        float2 at = float2(uv.x, clamp(uv.y, 0.002f, 0.998f));
        p = aqShelfPoint(at, seed, item.shape.z, cavity);
        a = aqShelfPoint(at + float2(du, 0), seed, item.shape.z, scratch);
        b = aqShelfPoint(at + float2(0, dv), seed, item.shape.z, scratch);
        normal = cross(b - p, a - p) * du * dv;
        if ((uv.y < 0.5f) != (normal.y > 0) && abs(uv.y - 0.5f) > 0.06f) normal = -normal;
    } else {
        // Surfaces of revolution, all traversed so that cross(dv, du) points out.
        float dv = uv.y > 0.5f ? -e : e;
        float fluted = item.shape.w;
        if (kind == AQLeather) {
            p = aqLeatherPoint(uv, seed, cavity); a = aqLeatherPoint(uv + float2(e, 0), seed, scratch); b = aqLeatherPoint(uv + float2(0, dv), seed, scratch);
        } else if (kind == AQClam) {
            p = aqClamPoint(uv, seed, cavity); a = aqClamPoint(uv + float2(e, 0), seed, scratch); b = aqClamPoint(uv + float2(0, dv), seed, scratch);
        } else if (kind == AQStar) {
            p = aqStarPoint(uv, seed, cavity); a = aqStarPoint(uv + float2(e, 0), seed, scratch); b = aqStarPoint(uv + float2(0, dv), seed, scratch);
        } else {
            p = aqSpongePoint(uv, seed, item.shape.z, fluted, cavity);
            a = aqSpongePoint(uv + float2(e, 0), seed, item.shape.z, fluted, scratch);
            b = aqSpongePoint(uv + float2(0, dv), seed, item.shape.z, fluted, scratch);
        }
        normal = cross(b - p, a - p) * dv;
    }
    normal = normalize(normal + 1e-9f);
    return p;
}

struct AQShaped { packed_float3 position; float cavity; packed_float3 normal; float unused; };

/// Shapes every lattice once per reef. All the sample passes then only read it.
kernel void aquariumReefShape(uint2 id [[thread_position_in_grid]], const device AQReefItem *items [[buffer(0)]],
                              constant uint &columns [[buffer(1)]], constant AQUniforms &u [[buffer(2)]],
                              constant uint &first [[buffer(3)]], device AQShaped *shaped [[buffer(4)]]) {
    uint count = columns * columns;
    if (id.x >= count) return;
    AQReefItem item = items[first + id.y];
    float2 uv = float2(id.x % columns, id.x / columns) / float(columns - 1);
    float3 p, n;
    float cavity = 1;
    if (int(item.shape.x + 0.5f) != AQSand) {
        p = aqReefPoint(item, uv, n, cavity);
    } else {
        float x = uv.x * 2 - 1;
        if (item.shape.y > 0.5f) {
            float2 at = aqSignatureCenter + float2(x, uv.y * 2 - 1) * aqSignatureExtent;
            float y = aqSignedDune(at);
            const float e = 0.012f;
            // Proud of the floor by a hair, with its very edge tucked under.
            float rim = max(abs(x), abs(uv.y * 2 - 1));
            p = float3(at.x, y + (rim > 0.995f ? -0.04f : 0.005f), at.y);
            n = normalize(float3(y - aqSignedDune(at + float2(e, 0)), e, y - aqSignedDune(at + float2(0, e))));
        } else {
            float2 at = float2((0.35f * x + 0.65f * x * x * x) * (u.frame.x + 17.0f), 9.5f - 50.0f * pow(uv.y, 1.8f));
            float y = aqDune(at);
            const float e = 0.05f;
            n = normalize(float3(y - aqDune(at + float2(e, 0)), e, y - aqDune(at + float2(0, e))));
            // Make room for the patch laid over this part of the floor.
            float2 inside = aqSignatureExtent - abs(at - aqSignatureCenter);
            p = float3(at.x, y - clamp(min(inside.x, inside.y) - 0.38f, 0.0f, 0.30f) * 1.4f, at.y);
        }
    }
    shaped[id.y * count + id.x] = { packed_float3(p), cavity, packed_float3(n), 0 };
}

vertex AQReefSurface aquariumReefVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                        const device AQReefItem *items [[buffer(0)]],
                                        constant uint &columns [[buffer(1)]],
                                        constant uint &first [[buffer(3)]],
                                        constant float4x4 &projection [[buffer(4)]],
                                        const device AQShaped *shaped [[buffer(5)]]) {
    AQReefItem item = items[first + iid];
    AQShaped point = shaped[iid * columns * columns + vid];
    float3x3 m = float3x3(item.model[0].xyz, item.model[1].xyz, item.model[2].xyz);
    float3 inverseScale = 1.0f / max(float3(dot(m[0], m[0]), dot(m[1], m[1]), dot(m[2], m[2])), 1e-6f);
    AQReefSurface out;
    out.local = float3(point.position);
    out.world = (item.model * float4(out.local, 1)).xyz;
    out.normal = normalize(m * (float3(point.normal) * inverseScale));
    out.cavity = point.cavity;
    out.detail = float3(float2(vid % columns, vid / columns) / float(columns - 1), 0);
    out.item = first + iid;
    out.position = projection * float4(out.world, 1);
    return out;
}

/// Branching corals: every piece is a tapered tube with a rounded end.
vertex AQReefSurface aquariumBranchVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                          const device AQReefItem *items [[buffer(0)]],
                                          const device AQBranch *branches [[buffer(1)]],
                                          constant uint &first [[buffer(3)]],
                                          constant float4x4 &projection [[buffer(4)]]) {
    AQReefItem item = items[first];
    AQBranch b = branches[iid];
    uint ring = vid / 11, side = vid % 11;
    float3 axis = b.end.xyz - b.start.xyz;
    float len = max(length(axis), 1e-5f);
    axis /= len;
    float3 x = normalize(cross(axis, abs(axis.y) < 0.9f ? float3(0,1,0) : float3(1,0,0)));
    float3 z = cross(axis, x);
    float angle = float(side) / 10.0f * 2 * M_PI_F;
    float3 radial = x * cos(angle) + z * sin(angle);
    float t = min(float(ring) / 3.0f, 1.0f);
    float cap = ring > 3 ? float(ring - 3) / 3.0f * M_PI_F * 0.5f : 0.0f;
    float radius = mix(b.start.w, b.end.w, t);
    // Knobby growth, so no branch is a clean cone.
    float3 at = mix(b.start.xyz, b.end.xyz, t);
    radius *= 1.0f + 0.16f * aqNoise(at * 9.0f + b.growth.z);
    AQReefSurface out;
    out.local = at + radial * radius * cos(cap) + axis * radius * sin(cap) * 0.9f;
    float3 n = normalize(radial * cos(cap) + axis * (sin(cap) + (b.start.w - b.end.w) / len * cos(cap)));
    out.world = (item.model * float4(out.local, 1)).xyz;
    out.normal = normalize((item.model * float4(n, 0)).xyz);
    out.detail = float3(float(side) / 10.0f, dot(at, float3(0, 1, 0)) + length(at.xz), mix(b.growth.x, b.growth.y, t));
    out.cavity = mix(0.45f, 1.0f, smoothstep(0.0f, 0.5f, out.detail.z + 0.12f));
    out.item = first;
    out.position = projection * float4(out.world, 1);
    return out;
}

// MARK: Materials

struct AQReefMaterial { float3 albedo; float height; float occlusion; float translucency; float3 glow; };

static AQReefMaterial aqSandMaterial(float3 world) {
    float2 p = world.xz;
    float3 q = float3(p.x, 0, p.y);
    float2 mark = aqSandSignature(p);
    float2 off = abs(p - aqSignatureCenter) / aqSignatureExtent;
    float smooth = smoothstep(0.55f, 1.15f, max(off.x, off.y));
    // Wind-row ripples: long crests with a steep lee side, broken into patches.
    float warp = aqFbm(q * 0.55f + 4.0f, 3);
    float phase = p.y * 5.4f + p.x * 0.9f + warp * 5.5f;
    float wave = 0.5f + 0.5f * sin(phase + 0.45f * sin(phase));
    float patches = smoothstep(-0.34f, 0.24f, aqNoise(q * 0.42f + 11.0f)) * smooth;
    float ripple = wave * wave * patches;
    float lumps = aqFbm(q * 3.0f, 3);
    float grain = aqNoise(q * 46.0f);
    float coarse = aqNoise(q * 21.0f + 5.0f);
    // Scattered coral rubble and broken shell.
    float3 cell = aqCells(q * 6.4f + float3(0, 0.5f, 0));
    float bit = step(0.86f, cell.z) * (1.0f - smoothstep(0.05f, 0.12f + 0.10f * fract(cell.z * 37.0f), cell.x)) * smooth;
    float3 dust = aqCells(q * 17.0f + float3(3, 0.5f, 7));
    float speck = step(0.74f, dust.z) * (1.0f - smoothstep(0.08f, 0.24f, dust.x)) * (1.0f - 0.85f * mark.x);
    AQReefMaterial m;
    float3 pale = float3(0.47f, 0.385f, 0.270f), damp = float3(0.185f, 0.138f, 0.088f);
    m.albedo = mix(damp, pale, saturate(0.55f + 0.30f * ripple + 0.35f * lumps + 0.18f * grain + 0.16f * coarse - 0.62f * mark.x + 0.22f * mark.y));
    float3 rubble = mix(float3(0.58f, 0.51f, 0.43f), float3(0.34f, 0.24f, 0.20f), fract(cell.z * 91.0f));
    m.albedo = mix(m.albedo, rubble, bit * 0.8f);
    // Freshly turned sand in the finger marks is damp and darker.
    m.albedo *= 1.0f - 0.42f * mark.x;
    float shade = fract(dust.z * 53.0f);
    m.albedo = mix(m.albedo, shade > 0.62f ? float3(0.80f, 0.74f, 0.65f) : float3(0.17f, 0.125f, 0.09f), speck * 0.55f);
    m.height = 0.075f * ripple + 0.026f * lumps + 0.0045f * grain + 0.006f * coarse + bit * 0.022f + speck * 0.005f;
    m.occlusion = 0.80f + 0.20f * mix(1.0f, wave, patches);
    m.translucency = 0;
    m.glow = 0;
    return m;
}

static AQReefMaterial aqRockMaterial(AQReefSurface in, AQReefItem item) {
    float3 p = in.world * 1.6f + item.shape.y * 11.0f;
    float base = aqFbm(p * 1.3f, 4);
    float3 pores = aqCells(p * 7.0f);
    float3 fine = aqCells(p * 19.0f);
    float grit = aqNoise(p * 40.0f);
    float pore = 1.0f - smoothstep(0.10f, 0.42f, pores.x);
    AQReefMaterial m;
    m.albedo = mix(float3(0.19f, 0.15f, 0.115f), float3(0.46f, 0.40f, 0.32f), saturate(0.5f + base * 1.1f + grit * 0.18f));
    // Turf algae prefers the lit tops; coralline crusts take the sides and rims.
    float turf = smoothstep(0.15f, 0.85f, in.normal.y + base * 0.9f) * smoothstep(-0.35f, 0.25f, aqNoise(p * 2.1f + 40.0f));
    m.albedo = mix(m.albedo, mix(float3(0.115f, 0.13f, 0.040f), float3(0.27f, 0.25f, 0.085f), fine.z), turf * 0.72f);
    float crustField = aqFbm(p * 1.05f + 19.0f, 4);
    float crust = smoothstep(0.02f, 0.10f, crustField);
    float3 crustColor = mix(item.accent.rgb, item.accent.rgb * float3(1.35f, 1.05f, 1.2f) + 0.04f, saturate(0.5f + 0.9f * aqNoise(p * 5.0f)));
    // A pale growing margin runs along every crust.
    float margin = aqBand(crustField, 0.075f, 0.018f, 0.035f);
    m.albedo = mix(m.albedo, crustColor, crust * item.accent.w);
    m.albedo = mix(m.albedo, crustColor * 1.25f + 0.11f, margin * 0.55f * item.accent.w);
    // Small orange and yellow sponges in the shade.
    float sponge = smoothstep(0.26f, 0.33f, aqFbm(p * 1.8f + 71.0f, 3)) * (1.0f - turf);
    m.albedo = mix(m.albedo, mix(float3(0.62f, 0.21f, 0.035f), float3(0.68f, 0.47f, 0.07f), step(0.0f, aqNoise(p * 0.8f + 90.0f))), sponge * 0.75f);
    m.albedo *= item.base.rgb;
    m.albedo *= 1.0f - 0.55f * pore;
    m.height = 0.030f * base - 0.022f * pore + 0.010f * (1.0f - fine.x) + 0.004f * grit + crust * 0.008f + sponge * 0.016f + turf * 0.010f * fine.y;
    m.occlusion = 1.0f - 0.45f * pore;
    m.translucency = 0;
    m.glow = 0;
    return m;
}

static AQReefMaterial aqCoralMaterial(AQReefSurface in, AQReefItem item, int kind) {
    AQReefMaterial m;
    m.glow = 0; m.translucency = 0.10f; m.occlusion = 1;
    if (kind == AQBrain) {
        float3 q = normalize(in.local) + item.shape.y * 3.17f;
        float ridge = aqMaze(q * 3.4f, 1.95f);
        float top = smoothstep(-0.15f, 0.55f, ridge);
        float teeth = 0.5f + 0.5f * aqNoise(in.local * 60.0f);
        m.albedo = mix(item.accent.rgb, item.base.rgb, top) * (0.80f + 0.25f * teeth);
        m.height = 0.030f * smoothstep(-0.8f, 0.8f, ridge) * item.model[0].x + 0.004f * teeth;
        m.occlusion = mix(0.42f, 1.0f, smoothstep(-0.7f, 0.35f, ridge));
        m.glow = item.accent.rgb * (1.0f - top) * 0.055f;
    } else if (kind == AQShelf) {
        float r = 1.0f - abs(in.detail.y * 2.0f - 1.0f);
        float3 polyps = aqCells(in.local * float3(26, 14, 26));
        float dots = 1.0f - smoothstep(0.12f, 0.34f, polyps.x);
        float growth = 0.5f + 0.5f * sin(r * 46.0f + 2.0f * aqNoise(in.local * 5.0f));
        bool beneath = in.detail.y > 0.5f;
        m.albedo = item.base.rgb * (0.74f + 0.16f * growth + 0.22f * aqNoise(in.local * 6.0f));
        m.albedo = mix(m.albedo, item.accent.rgb, beneath ? 0.0f : dots * 0.60f);
        m.albedo = mix(m.albedo, item.accent.rgb * 1.25f + 0.10f, smoothstep(0.90f, 0.985f, r) * 0.80f);
        if (beneath) m.albedo *= 0.55f;
        m.height = 0.007f * growth + 0.012f * dots;
        m.translucency = 0.28f;
        m.glow = item.accent.rgb * smoothstep(0.92f, 1.0f, r) * 0.05f;
    } else if (kind == AQSponge) {
        // A barrel is far wider than its unit shape: keep its pores round and its hide rough.
        float barrel = item.shape.w;
        float3 q = in.local * mix(float3(34.0f), float3(50.0f, 22.0f, 50.0f), barrel);
        float3 pores = aqCells(q);
        float pore = (1.0f - smoothstep(0.12f, 0.40f, pores.x)) * mix(1.0f, 0.55f, barrel);
        float ribs = 0.5f + 0.5f * sin(in.detail.x * 2 * M_PI_F * 13.0f + 1.6f * aqNoise(in.local * 12.0f));
        ribs = mix(ribs, saturate(0.5f + 1.3f * aqFbm(q * 0.33f, 3)), barrel);
        m.albedo = mix(item.base.rgb, item.accent.rgb, smoothstep(0.45f, 0.68f, in.detail.y) * 0.75f);
        m.albedo *= (0.74f + 0.26f * ribs) * (1.0f - 0.50f * pore) * (0.88f + 0.3f * aqNoise(in.local * 9.0f));
        m.height = 0.018f * ribs - 0.013f * pore;
        m.occlusion = 1.0f - 0.35f * pore;
        m.translucency = 0.22f;
    } else if (kind == AQLeather) {
        float v = in.detail.y, top = smoothstep(0.43f, 0.50f, v);
        // Extended polyps make the cap look like velvet, paler at their tips.
        float3 polyps = aqCells(in.local * 23.0f), fuzz = aqCells(in.local * 51.0f + 7.0f);
        float polyp = 1.0f - smoothstep(0.05f, 0.40f, polyps.x), nap = 1.0f - smoothstep(0.05f, 0.45f, fuzz.x);
        float folds = aqNoise(in.local * 5.0f);
        m.albedo = mix(item.base.rgb * 1.25f + 0.05f, item.base.rgb * 1.05f, top) * (0.88f + 0.24f * aqNoise(in.local * 9.0f));
        m.albedo = mix(m.albedo, item.accent.rgb, (0.55f * polyp + 0.40f * nap) * top * 0.75f);
        m.albedo *= 1.0f + 0.16f * folds * top;
        m.height = (0.016f * polyp + 0.006f * nap) * top + 0.004f * aqNoise(in.local * 16.0f);
        m.occlusion = mix(0.85f, 1.0f, top) * (1.0f - 0.24f * (1.0f - polyp) * top);
        m.translucency = 0.24f;
        m.glow = item.accent.rgb * polyp * top * 0.030f;
    } else if (kind == AQClam) {
        float v = in.detail.y, mantle = smoothstep(0.455f, 0.485f, v);
        float growth = 0.5f + 0.5f * sin(v * 62.0f + aqNoise(in.local * 6.0f) * 2.2f);
        float3 shell = float3(0.50f, 0.46f, 0.38f) * (0.66f + 0.34f * growth) * (0.80f + 0.30f * aqNoise(in.local * 9.0f));
        // Crust and algae dull the old shell.
        shell = mix(shell, float3(0.20f, 0.20f, 0.10f), smoothstep(-0.05f, 0.40f, aqFbm(in.local * 4.0f, 3)) * 0.65f);
        // Color runs from the bright rim of the mantle down into the dark seam.
        float t = saturate((v - 0.48f) / 0.52f), across = abs(in.local.z);
        float3 cells = aqCells(in.local * float3(15.0f, 9.0f, 19.0f));
        float spot = 1.0f - smoothstep(0.16f, 0.34f, cells.x);
        float veins = 0.5f + 0.5f * sin(in.local.x * 26.0f + aqNoise(in.local * 5.0f) * 6.0f);
        float3 flesh = mix(item.base.rgb * 0.75f, item.accent.rgb, saturate(0.10f + 0.40f * veins * (1.0f - t) + spot * 0.62f));
        float edge = 1.0f - smoothstep(0.02f, 0.13f, t);
        flesh = mix(flesh, item.accent.rgb * 1.30f + 0.05f, edge * 0.70f);
        float seam = (1.0f - smoothstep(0.020f, 0.085f, across)) * (1.0f - smoothstep(0.62f, 0.84f, abs(in.local.x)));
        flesh *= 1.0f - 0.86f * seam;
        m.albedo = mix(shell, flesh, mantle);
        m.glow = item.accent.rgb * mantle * (1.0f - seam) * (0.02f + 0.05f * spot + 0.05f * edge);
        m.height = mix(0.012f * growth, 0.005f * spot + 0.004f * veins, mantle);
        m.translucency = mantle * 0.30f;
    } else if (kind == AQStar) {
        float3 cells = aqCells(in.local * 38.0f);
        float bump = 1.0f - smoothstep(0.0f, 0.42f, cells.x);
        float r = length(in.local.xz), top = step(0.5f, in.detail.y);
        m.albedo = mix(item.base.rgb, item.accent.rgb, smoothstep(0.20f, 0.95f, r) * 0.65f);
        m.albedo = mix(m.albedo, item.accent.rgb * 1.15f + 0.03f, bump * 0.30f);
        m.albedo *= mix(0.50f, 1.0f, top) * (0.85f + 0.25f * aqNoise(in.local * 11.0f));
        m.height = 0.011f * bump;
        m.occlusion = 1.0f - 0.25f * (1.0f - bump);
        m.translucency = 0.04f;
    } else if (kind == AQUrchin) {
        float tip = in.detail.z;
        float band = 0.5f + 0.5f * sin(tip * 34.0f + in.local.x * 20.0f);
        m.albedo = mix(item.base.rgb, item.accent.rgb, band * 0.55f * smoothstep(0.1f, 0.35f, tip));
        m.height = 0;
        m.occlusion = mix(0.35f, 1.0f, smoothstep(0.0f, 0.5f, tip));
        m.translucency = 0.06f;
    } else {
        // Cups along the branches, pale and bright toward the growing tips.
        float3 cups = aqCells(in.local * (kind == AQFan ? 62.0f : (kind == AQWhip ? 70.0f : 44.0f)));
        float cup = 1.0f - smoothstep(0.08f, 0.36f, cups.x);
        float ring = aqBand(cups.x, 0.30f, 0.05f, 0.10f);
        float tip = smoothstep(0.55f, 1.0f, in.detail.z);
        m.albedo = mix(item.base.rgb, item.accent.rgb, tip * item.accent.w);
        m.albedo *= 0.82f + 0.34f * ring - 0.30f * cup + 0.16f * aqNoise(in.local * 14.0f);
        m.height = (0.007f * ring - 0.006f * cup) * (kind == AQFan ? 0.35f : 1.0f);
        m.occlusion = 1.0f - 0.25f * cup;
        m.translucency = kind == AQFan || kind == AQWhip ? 0.34f : 0.18f;
        m.glow = item.accent.rgb * tip * 0.060f;
    }
    return m;
}

// MARK: Lighting one sample

static float aqStaticShadow(float3 world, depth2d<float> map, constant float4x4 &projection, float bias) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::less_equal);
    float4 p = projection * float4(world, 1);
    float2 uv = p.xy * float2(0.5f, -0.5f) + 0.5f;
    if (any(uv < 0) || any(uv > 1) || p.z > 1) return 1;
    return map.sample_compare(s, uv, p.z - bias);
}

struct AQReefSample {
    float4 ambient [[color(0)]];
    float4 direct [[color(1)]];
    float depth [[color(2)]];
};

static AQReefSample aqShadeReef(AQReefSurface in, AQReefItem item, constant AQUniforms &u,
                                depth2d<float> keyShadow, depth2d<float> skyShadow) {
    int kind = int(item.shape.x + 0.5f);
    float3 N = normalize(in.normal);
    AQReefMaterial m = kind == AQSand ? aqSandMaterial(in.world)
                     : kind == AQRock ? aqRockMaterial(in, item) : aqCoralMaterial(in, item, kind);
    // Surface-gradient bumps; the averaged samples smooth the 2x2 derivative blocks.
    float3 dx = dfdx(in.world), dy = dfdy(in.world);
    float3 acrossX = cross(dy, N), acrossY = cross(N, dx);
    float determinant = dot(dx, acrossX);
    float3 slope = dfdx(m.height) * acrossX + dfdy(m.height) * acrossY;
    float3 bumped = N;
    if (abs(determinant) > 1e-9f) {
        float3 g = slope / determinant;
        g *= min(1.0f, 1.6f / max(length(g), 1e-4f));
        bumped = normalize(N - g);
    }
    float cavity = in.cavity * m.occlusion;
    float3 lifted = in.world + N * 0.022f;

    float3 L = u.light.xyz;
    float lambert = saturate(dot(bumped, L)) * saturate(dot(N, L) * 8.0f + 0.35f);
    float back = saturate(-dot(bumped, L)) * m.translucency;
    float key = aqStaticShadow(lifted, keyShadow, u.keyProjection, 0.0006f);
    float fall = exp(-max(aqSurfaceHeight - in.world.y, 0.0f) * 0.035f);
    float3 direct = m.albedo * u.lightColor.rgb * u.light.w * 1.45f * fall * key * (lambert + back) * mix(0.62f, 1.0f, cavity);

    float3 S = u.sky.xyz;
    float open = aqStaticShadow(lifted, skyShadow, u.skyProjection, 0.0006f);
    float3 dome = aqEnvironment(S, u) * saturate(dot(bumped, S)) * open * u.sky.w;
    float3 bounce = aqEnvironment(float3(0, -1, 0), u) * (0.5f - 0.5f * bumped.y) * 0.42f
                  + aqEnvironment(float3(0, 0, 1), u) * 0.10f;
    float3 ambient = m.albedo * (dome * 1.35f + bounce) * cavity + m.glow * (u.fill.rgb + u.lightColor.rgb * 0.25f);

    float3 ray = in.world - u.camera.xyz;
    float distance = length(ray);
    float3 left = aqTransmit(distance, u);
    float3 scatter = aqWater(ray / distance, u) * (1.0f - left);
    AQReefSample out;
    out.ambient = float4(ambient * left + scatter, 1);
    out.direct = float4(direct * left, 1);
    out.depth = in.position.z;
    return out;
}

fragment AQReefSample aquariumReefFragment(AQReefSurface in [[stage_in]],
                                           const device AQReefItem *items [[buffer(0)]],
                                           constant AQUniforms &u [[buffer(2)]],
                                           depth2d<float> keyShadow [[texture(0)]],
                                           depth2d<float> skyShadow [[texture(1)]]) {
    return aqShadeReef(in, items[in.item], u, keyShadow, skyShadow);
}

/// The blurred corals nearest the glass. They are drawn over the fish, so they
/// keep coverage instead of depth and take their light unmodulated.
fragment float4 aquariumForegroundFragment(AQReefSurface in [[stage_in]],
                                           const device AQReefItem *items [[buffer(0)]],
                                           constant AQUniforms &u [[buffer(2)]],
                                           depth2d<float> keyShadow [[texture(0)]],
                                           depth2d<float> skyShadow [[texture(1)]]) {
    AQReefSample s = aqShadeReef(in, items[in.item], u, keyShadow, skyShadow);
    return float4(s.ambient.rgb + s.direct.rgb, 1);
}

struct AQAverage { float4 ambient [[color(0)]]; float4 direct [[color(1)]]; };

/// Folds a sample into the running mean; the pass blends by 1/n.
fragment AQAverage aquariumAverageFragment(AQScreen in [[stage_in]], texture2d<float> ambient [[texture(0)]],
                                           texture2d<float> direct [[texture(1)]]) {
    uint2 at = uint2(in.position.xy);
    return { ambient.read(at), direct.read(at) };
}
fragment float4 aquariumAverageForeground(AQScreen in [[stage_in]], texture2d<float> source [[texture(0)]]) {
    return source.read(uint2(in.position.xy));
}
