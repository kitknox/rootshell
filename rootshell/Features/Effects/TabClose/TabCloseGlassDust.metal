#include "TabCloseShaderCommon.h"

namespace tab_close {
// TabCloseGlassDust.Particle
struct Particle {
    float4 originAndKind;
    float4 velocityAndBirth;
    float4 optics; // size, lifetime, phase, energy
    float4 motion; // gravity, drag
};

struct ParticleVertex {
    float4 position [[position]];
    float2 local;
    float3 color;
    float opacity;
    float phase;
    float age;
    float kind [[flat]];
};

enum ParticleKind { splinter, powder };

static float2 quadCorner(uint i) {
    constexpr float2 corners[] = {
        float2(-1,-1),float2(1,-1),float2(1,1),
        float2(-1,-1),float2(1,1),float2(-1,1)
    };
    return corners[i];
}

// Linear drag on the launch velocity, then free fall.
static float3 flight(Particle p, float age) {
    float drag = p.motion.y;
    float3 world = p.originAndKind.xyz + p.velocityAndBirth.xyz*(1.0 - exp(-drag*age))/drag;
    world.y += .5*p.motion.x*age*age;
    return world;
}

[[host_name("closeDustVertex")]]
vertex ParticleVertex dustVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                 constant float4 &u [[buffer(0)]],
                                 device const Particle *particles [[buffer(1)]],
                                 constant float4 &scene [[buffer(2)]]) {
    Particle p = particles[instance];
    uint kind = uint(p.originAndKind.w);
    float age = u.z - p.velocityAndBirth.w;
    float life = saturate(age/p.optics.y);
    float phase = p.optics.z, size = p.optics.x;
    float2 aspect = metric(u);
    float2 local = quadCorner(id);
    float3 world = flight(p, max(age, 0.0));
    float w = max(.3, 1.0 - .45*world.z);
    float alpha = p.optics.w * smoothstep(0.0, .04, life) * (1.0 - smoothstep(.62, 1.0, life));
    // scene.z is when the last shard leaves and the view is torn down.
    alpha *= 1.0 - smoothstep(scene.z - .25, scene.z - .03, u.z);
    float3 rgb;
    float2 offset;
    if (kind == powder) {
        size *= .6 + 3.2*life;
        offset = rotate(local*size, phase*6.0 + age*.7);
        alpha *= .13*(1.0 - life);
        rgb = float3(.70,.77,.80);
    } else {
        float2 smear = world.xy - flight(p, max(age - .012, 0.0)).xy;
        float2 axis = rotate(float2(1,0), phase*12.0 + age*(7.0 + 15.0*phase));
        float halfWidth = max(.6/min(u.x,u.y), .32*size);
        offset = axis*(local.x*size*(1.3 + phase)) + float2(-axis.y,axis.x)*(local.y*halfWidth)
               + smear*local.x*.5;
        // A sliver only shows when it turns a face to the key.
        float glint = pow(saturate(.5 + .5*sin(phase*93.0 + age*(19.0 + 22.0*phase))), 10.0);
        rgb = mix(float3(.30,.45,.50), float3(1.0,.97,.90), glint) * (1.0 + 5.0*glint);
        alpha *= .34 + .66*glint;
    }
    float2 ndc = (world.xy + offset)/(aspect*w)*float2(2,-2);
    if (age < 0 || life >= 1 || alpha < .001) ndc = float2(-4);
    float depth = clamp(.62 - .48*world.z - .002, .01, .97);
    return {float4(ndc, depth, 1), local, rgb, alpha, phase, life, float(kind)};
}

[[host_name("closeDustFragment")]]
fragment float4 dustFragment(ParticleVertex in [[stage_in]]) {
    float2 q = in.local;
    float a = in.opacity;
    float3 color = in.color;
    if (uint(in.kind) == powder) {
        float radial = saturate(1.0 - dot(q,q));
        a *= radial*radial*(.2 + fbm(q*2.6 + float2(in.phase*76.0, in.age*1.4)));
    } else {
        float wedge = 1.0 - abs(q.x) - abs(q.y + .27*q.x);
        a *= smoothstep(-fwidth(wedge), fwidth(wedge), wedge);
        color *= .65 + .35*step(.17*q.x, q.y);
    }
    return float4(color*a, a);
}
}
