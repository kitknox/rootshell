#include "TabCloseShaderCommon.h"

namespace tab_close {
struct Particle {
    float4 originAndKind;
    float4 velocityAndBirth;
    float4 optics;
    float4 orbit;
};

struct ParticleVertex {
    float4 position [[position]];
    float2 local;
    float2 sourceUV;
    float3 color;
    float opacity;
    float phase;
    float age;
    float kind [[flat]];
    float floorClearance [[clip_distance]];
};

enum ParticleKind { splinter, powder, caustic, chip, stream, ember, glyph };

static float2 quadCorner(uint i) {
    constexpr float2 corners[] = {
        float2(-1,-1),float2(1,-1),float2(1,1),
        float2(-1,-1),float2(1,1),float2(-1,1)
    };
    return corners[i];
}

static float2 projectPoint(float3 p, float2 aspect) {
    return p.xy/(aspect*max(.62,1.0-.45*p.z)) + .5;
}

static float3 glassFlight(Particle p, float age, float2 aspect) {
    float3 origin = p.originAndKind.xyz, velocity = p.velocityAndBirth.xyz;
    if (p.originAndKind.w == caustic) return origin;
    if (p.originAndKind.w == powder) {
        float3 world = origin + velocity * (1-exp(-age*3.4))/3.4;
        world.y += .525*aspect.y*age*age;
        return world;
    }
    float hit = p.orbit.x, bounce = p.orbit.y, slide = p.orbit.z;
    float g = 5.1*aspect.y;
    float3 world = origin + velocity*min(hit,age);
    if (age < hit) {
        world.y = floorHeight(origin.z,aspect.y) - p.orbit.w + velocity.y*age + .5*g*age*age;
        return world;
    }
    float airborne = clamp(age-hit,0.0,bounce);
    float braking = saturate((age-hit-bounce)/slide);
    // Friction takes most lateral momentum on impact. The integral of the
    // remaining linear deceleration gives an exact, stationary endpoint.
    world.xz += velocity.xz*(.46*airborne + .23*slide*braking*(1-.5*braking));
    world.y = floorHeight(world.z,aspect.y) - .5*g*airborne*(bounce-airborne);
    return world;
}

static float3 orbitPosition(Particle p, float t, float age, float2 aspect) {
    float progress = saturate(age/p.optics.y);
    float growth = smoothstep(.01,.29,t)*(1-smoothstep(.64,.98,t));
    float radius = p.orbit.x*(1-.76*progress*progress)*growth;
    float angle = p.orbit.y - p.orbit.w*age*(2.1+4.8*progress)/sqrt(max(.14,p.orbit.x));
    float z = radius*sin(angle);
    float2 plane = float2(radius*cos(angle),z*p.orbit.z);
    plane = rotate(plane,-.18);
    if (p.originAndKind.w == glyph) {
        float2 original = (p.originAndKind.xy-holeCenter(t))*aspect;
        plane = mix(original,plane,smoothstep(0.0,.71,progress));
    }
    return float3(plane,z);
}

[[host_name("closeParticleVertex")]]
vertex ParticleVertex particleVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                     constant float4 &u [[buffer(0)]],
                                     device const Particle *particles [[buffer(1)]]) {
    Particle p = particles[instance];
    uint kind = uint(p.originAndKind.w);
    float t = u.z;
    float age = t-p.velocityAndBirth.w;
    float life = saturate(age/p.optics.y);
    float phase = p.optics.z;
    float2 aspect = metric(u);
    float2 local = quadCorner(id);
    float2 uv = 0, offset = 0;
    float alpha = p.optics.w;
    float3 rgb = 1;
    float depth = .18;
    float clearance = 1;
    float size = p.optics.x;
    float minimum = 1.05/min(u.x,u.y);
    if (kind >= stream) {
        float3 orbit = orbitPosition(p,t,age,aspect);
        float3 tail = orbitPosition(p,t-.007,max(0.0,age-.007),aspect);
        float2 motion = orbit.xy-tail.xy;
        float length = max(.0001,metal::length(motion));
        float2 axis = motion/length;
        uv = holeCenter(t) + orbit.xy/aspect;
        float r = metal::length(orbit.xy);
        // Behind the silhouette, only the stream's image in the illuminated
        // gas pass survives. Foreground debris crosses the near lip.
        alpha *= orbit.z < 0
            ? smoothstep(shadowRadius(t),shadowRadius(t)+.008,r)
            : smoothstep(shadowRadius(t)*.53,shadowRadius(t)*.79,r);
        alpha *= smoothstep(.03,.22,t)*(1-smoothstep(.70,.95,t));
        float breadth = max(minimum,size);
        float trail = max(breadth, min(.026,length+size));
        offset = (axis*local.x*trail + float2(-axis.y,axis.x)*local.y*breadth) / aspect;
        rgb = mix(float3(.70,.24,.085),float3(1,.82,.54),phase);
        alpha *= smoothstep(0.0,.08,life)*(1-smoothstep(.68,1.0,life));
        alpha *= kind == stream ? .57 : .86;
    } else {
        float3 world = glassFlight(p,max(age,0.0),aspect);
        float3 before = glassFlight(p,max(age-.008,0.0),aspect);
        uv = projectPoint(world,aspect);
        depth = clamp(.62-world.z*.48-.002,.01,.97);
        if (kind == caustic) {
            uv = projectPoint(p.originAndKind.xyz,aspect);
            float2 ellipse = local*float2(size*(.55+life),size*.16);
            offset = rotate(ellipse,(phase-.5)*.16)/aspect;
            depth = .976;
            alpha *= exp(-life*3.2)*smoothstep(0.0,.075,life);
            rgb = mix(float3(.45,.75,.84),float3(1,.89,.66),phase);
        } else if (kind == powder) {
            size *= .64+2.9*life;
            offset = rotate(local*size,phase*6+age*.7)/aspect;
            alpha *= .16*pow(1-life,1.7)*smoothstep(0.0,.08,life);
            rgb = float3(.67,.73,.76);
        } else {
            float2 direction = world.xy-before.xy;
            float spinTime = min(age,p.orbit.x)
                           + .35*clamp(age-p.orbit.x,0.0,p.orbit.y);
            float2 axis = rotate(float2(1,0),phase*12+spinTime*(8+13*phase));
            float halfWidth = max(minimum*.56,size*.35);
            offset = axis*(local.x*size*(1.4+phase))
                   + float2(-axis.y,axis.x)*halfWidth*local.y
                   + direction*local.x*.45;
            float onFloor = min(u.w,age-(p.orbit.x+p.orbit.y+p.orbit.z));
            float entry = smoothstep(.5*p.optics.y,p.optics.y,onFloor);
            // Start with the complete upright flake just touching the ground.
            // Drop its oriented quad through the plane, clipping the low edge first.
            float height = abs(axis.y)*size*(1.4+phase) + abs(axis.x)*halfWidth;
            float descent = 2.05*height*entry;
            clearance = entry > 0 ? height-offset.y-descent : 1.0;
            offset.y += descent;
            offset /= aspect;
            float glint = pow(saturate(.5+.5*sin(phase*93+spinTime*28)),9.0);
            rgb = mix(float3(.41,.61,.68),float3(1,.94,.82),glint);
            alpha *= .38+.62*glint;
        }
    }
    float2 ndc = (uv+offset)*float2(2,-2)+float2(-1,1);
    bool solidGlass = kind == chip || kind == splinter;
    if (age < 0 || (!solidGlass && life >= 1) || alpha < .001) ndc = -3;
    return {float4(ndc,depth,1),local,p.originAndKind.xy,rgb,alpha,phase,life,float(kind),clearance};
}

[[host_name("closeParticleFragment")]]
fragment float4 particleFragment(ParticleVertex in [[stage_in]], texture2d<float> source [[texture(0)]]) {
    float2 q = in.local;
    uint kind = uint(in.kind);
    float3 color = in.color;
    float a = in.opacity;
    if (kind == caustic) {
        // Two dispersive folds of light and their diffuse footprint.
        float w = sin(q.x*6 + in.phase*9 + in.age*2)*.17;
        float envelope = pow(saturate(1-q.x*q.x),1.7);
        float3 focus = exp(-abs(q.y-w-float3(-.095,0,.092))*11);
        color *= .4+focus;
        a *= envelope*(.18*exp(-q.y*q.y*4)+.50*max(focus.r,max(focus.g,focus.b)));
    } else if (kind == powder) {
        float radial = saturate(1-dot(q,q));
        float swirls = fbm(q*2.6+float2(in.phase*76,in.age*1.4));
        a *= radial*radial*(.2+swirls);
    } else if (kind == splinter || kind == chip) {
        float wedge = 1-abs(q.x)-abs(q.y+.27*q.x);
        a *= smoothstep(-fwidth(wedge),fwidth(wedge),wedge);
        color *= .65+.35*step(.17*q.x,q.y);
    } else {
        float streak = exp(-q.y*q.y*4.7) * (1-smoothstep(.16,1.0,abs(q.x)));
        a *= streak;
        if (kind == glyph) {
            float3 coating = source.sample(film,in.sourceUV,level(1)).rgb;
            color = mix(coating,float3(.94,.68,.32),in.age*in.age);
            a *= smoothstep(.06,.56,max(coating.r,max(coating.g,coating.b)));
        }
    }
    return float4(saturate(color)*a,a);
}
}
