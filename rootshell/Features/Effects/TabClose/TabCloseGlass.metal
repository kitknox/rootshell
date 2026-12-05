#include "TabCloseShaderCommon.h"

namespace tab_close {
struct GlassPoint { float4 position, facet, body; };
// TabCloseGlassFlight.Shard
struct Shard { float4 centerAndRelease, velocityAndArrival, axisAndSpin, motion; };

struct GlassVertex {
    float4 position [[position]];
    float2 uv;
    float3 world;
    float3 normal;
    float edge;
    float cut;
    float release;
    float face [[flat]];
    float phase [[flat]];
    float layer [[flat]];
};

// Seconds for the fracture to start, and to cross one short edge.
constant float crackDelay = .012;
constant float crackPace = .11;

static float3 orient(float3 p, float4 q) {
    return p + 2*cross(q.xyz, cross(q.xyz, p) + q.w*p);
}

// Instance 0 is the unbroken pane behind plates that still hold, 1 is each
// flying shard's shadow on the wall, 2 is the glass itself.
[[host_name("closeGlassVertex")]]
vertex GlassVertex glassVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                               constant float4 &u [[buffer(0)]], device const GlassPoint *mesh [[buffer(1)]],
                               device const Shard *shards [[buffer(2)]]) {
    GlassPoint v = mesh[id];
    Shard shard = shards[uint(v.body.w)];
    float2 aspect = metric(u);
    float age = max(0.0, u.z - shard.centerAndRelease.w);
    float3 local = float3((v.position.xy - v.body.xy)*aspect, v.position.z);
    GlassVertex out;
    out.uv = v.position.xy;
    out.edge = v.position.w;
    out.cut = v.facet.w;
    out.face = v.facet.z;
    out.phase = v.body.z;
    out.layer = float(instance);
    out.release = smoothstep(0.0, .12, age);
    if (instance == 0) {
        // Flat and unshaded, so neighbors meet without a seam.
        float2 ndc = age > 0 ? float2(-4) : (v.position.xy - .5)*float2(2,-2);
        out.position = float4(ndc, .999, 1);
        out.world = float3((v.position.xy - .5)*aspect, 0);
        out.normal = float3(0,0,1);
        return out;
    }
    float stress = smoothstep(0.0, .05, u.z - shard.velocityAndArrival.w);
    float angle = shard.motion.y*stress + shard.axisAndSpin.w*age;
    float4 q = float4(shard.axisAndSpin.xyz*sin(.5*angle), cos(.5*angle));
    float3 world = shard.centerAndRelease.xyz + shard.velocityAndArrival.xyz*age + orient(local, q);
    world.y += .5*shard.motion.x*age*age;
    float3 projected = world;
    float depth = clamp(.62 - .48*world.z, .012, .96);
    if (instance == 1) {
        projected = float3(world.xy + float2(.05,.095)*max(0.0, world.z), 0);
        depth = .612;
        if (age <= 0) projected.xy = 9*aspect;
    }
    float w = max(.3, 1.0 - .45*projected.z);
    out.position = float4(projected.xy/aspect*float2(2,-2), depth*w, w);
    out.world = world;
    // Sheet glass is never flat: a slight bow lets a highlight cross a face
    // as a band while it turns. Fracture surfaces keep their own facets.
    float3 bowed = v.facet.xyz + float3(clamp(1.6*local.xy, -.22, .22)*(1.0 - v.facet.w)*v.facet.z, 0);
    out.normal = orient(bowed, q);
    return out;
}

// What the glass reflects: a cool overcast ceiling, a key softbox up and to
// the left, and a warm practical low on the right.
static float3 studio(float3 r) {
    float up = -r.y;
    float3 light = mix(float3(.012,.018,.030), float3(.26,.36,.50), smoothstep(-.35,.85,up));
    light += float3(.42,.50,.60)*exp(-abs(up - .06)*7.0);
    float key = dot(r, normalize(float3(-.52,-.60,.61)));
    light += float3(3.4,3.3,3.1)*smoothstep(.84,.95,key);
    float2 bars = r.xy/(.35 + abs(r.z));
    light *= 1.0 - .55*smoothstep(.84,.90,key)*smoothstep(.42,.5,abs(fract(bars.x*3.1 + bars.y*1.3) - .5));
    light += float3(1.5,.74,.30)*smoothstep(.90,.985,dot(r, normalize(float3(.72,.30,.62))));
    return light;
}

[[host_name("closeGlassFragment")]]
fragment float4 glassFragment(GlassVertex in [[stage_in]], constant float4 &u [[buffer(0)]],
                              constant float4 &scene [[buffer(1)]], texture2d<float> source [[texture(0)]]) {
    float t = u.z;
    float2 aspect = metric(u);
    if (in.layer > .5 && in.layer < 1.5) {
        // One layer of the solid, or a turning shard would cast two shadows.
        if (in.cut > .9 || in.face < 0) discard_fragment();
        // No shadow until the shard has cleared the shadow layer, or it
        // would darken itself.
        float height = max(in.world.z, 0.0);
        float opacity = .62/(1.0 + 2.0*height) * smoothstep(0.0, .003 + .10*height, in.edge);
        return float4(0, 0, 0, opacity*smoothstep(.018, .07, height));
    }
    float3 printed = source.sample(film, in.uv).rgb;
    // The blow lands at scene.xy and the fracture runs outward from it.
    float reach = length((in.uv - scene.xy)*aspect);
    float since = t - (crackDelay + crackPace*reach);
    float strike = exp(-reach*reach/(.0012 + .07*t)) * exp(-t/.075);
    float front = exp(-abs(reach - (t - crackDelay)/crackPace)*26.0) * exp(-t/.10);
    float3 flash = float3(.92,.97,1.0)*(1.15*strike + .16*front);
    if (in.layer < .5) return float4(printed + flash, 1);

    float3 view = normalize(float3(-.45*in.world.xy, 1.0 - .45*in.world.z));
    float3 n = normalize(in.normal);
    float ndv = dot(n, view);
    if (ndv <= 0) discard_fragment();

    float open = smoothstep(0.0, .02, since);
    float pixel = max(fwidth(in.edge), 1.0/min(u.x,u.y));
    float fracture = 1.0 - smoothstep(0.0, 1.3*pixel + .0005, in.edge);
    float halo = exp(-in.edge/.0045);
    // Each plate settles at its own angle and catches a different sky.
    float facet = (hash(float2(in.phase*91.7, 3.1)) - .36)*.085;
    float3 held = printed + open*facet*float3(.80,.90,1.0);
    // A dark flank keeps the fracture legible on a light theme.
    held *= 1.0 - .42*open*(1.0 - smoothstep(1.3*pixel, 3.6*pixel + .0012, in.edge));
    held = mix(held, float3(.80,.90,.94), .85*open*fracture);
    held += open*halo*(.05 + .55*exp(-max(0.0, since)/.05))*float3(.66,.84,.92);

    bool back = in.face < -.5;
    float fresnel = .05 + .95*pow(1.0 - ndv, 5.0);
    float3 env = studio(reflect(-view, n));
    float glint = pow(saturate(dot(n, normalize(normalize(float3(-.52,-.60,.61)) + view))), 420.0);
    // The picture is a display behind the glass: it dims off axis, and
    // shows through the back of the panel darker and reversed.
    float3 base = printed * mix(.64, 1.0, smoothstep(.04,.80,ndv));
    if (back) base = .66*base*float3(.84,.94,.96) + float3(.014,.022,.027);
    float3 face = base*(1.0 - .65*fresnel) + env*(.55*fresnel + (back ? .17 : .085)) + glint*float3(7,6.7,6.3);
    // Fresh fracture surfaces are bright, faintly green at depth.
    float3 rim = float3(.46,.66,.64)*(.26 + 1.1*env) + .45*env*fresnel + glint*float3(12,13,12.5);
    float3 flying = mix(face, rim, saturate(1.25*in.cut));
    flying = mix(flying, float3(.86,.95,.97)*(.6 + env), .55*fracture*(1.0 - in.cut));

    return float4(max(0.0, mix(held, flying, in.release)) + flash*(1.0 - in.release), 1);
}
} // namespace tab_close
