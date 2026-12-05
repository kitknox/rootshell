#include "TabCloseShaderCommon.h"

namespace tab_close {
struct GlassPoint { float4 position, facet, body; };
struct GlassVertex {
    float4 position [[position]];
    float2 uv;
    float3 world;
    float3 normal;
    float edge;
    float cut;
    float release;
    float strike;
    float phase;
    float layer [[flat]];
    float2 velocity;
    float floorClearance [[clip_distance]];
};

struct ShardPose {
    float4 rotation;
    float4 centerAndRelease;
    float4 velocityAndImpact;
    float4 spinAndFloorTravel;
};

float3 orient(float3 p, float4 q) {
    return p + 2*cross(q.xyz,cross(q.xyz,p) + q.w*p);
}

[[host_name("closeGlassVertex")]]
vertex GlassVertex glassVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                               constant float4 &u [[buffer(0)]], device const GlassPoint *mesh [[buffer(1)]],
                               device const ShardPose *poses [[buffer(2)]]) {
    GlassPoint v = mesh[id];
    ShardPose pose = poses[uint(v.body.w)];
    float2 aspect = metric(u);
    float3 local = float3((v.position.xy-v.body.xy)*aspect,v.position.z);
    float3 turned = orient(local,pose.rotation);
    float3 world = pose.centerAndRelease.xyz + turned;
    float release = pose.centerAndRelease.w;
    float floorY = floorHeight(world.z,aspect.y);
    float travel = pose.spinAndFloorTravel.w;
    world.y += travel;
    // Clip the actual solid against the receiving plane. Use that same
    // intersection for its reflected image and its projected contact shadow.
    float clearance = travel > 0 ? floorY-world.y : 1.0;
    float3 projected = world;
    float depth = clamp(.62-world.z*.48,.015,.96);
    if (instance == 0) {
        projected.xy += float2(.055,.105)*(world.z+.16*release);
        projected.z = 0;
        depth = .998;
    } else if (instance == 1) {
        projected.y = floorY + (floorY-world.y)*.48;
        depth = .985;
    }
    float w = max(.62,1.0-projected.z*.45);
    float2 ndc = projected.xy/aspect * float2(2,-2);
    float3 velocity = pose.velocityAndImpact.xyz + cross(pose.spinAndFloorTravel.xyz,turned);
    return {float4(ndc,depth*w,w),v.position.xy,world,orient(v.facet.xyz,pose.rotation),
            v.position.w,v.facet.w,release,pose.velocityAndImpact.w,v.body.z,float(instance),
            velocity.xy / aspect * release,clearance};
}

// A photographic lighting rig seen in reflection: a broad window with mullions,
// warm ceiling bounce and a narrow grazing strip across the split edges.
float3 environmentLight(float3 ray, float3 origin) {
    float sky = smoothstep(-.05,.85,-ray.y);
    float3 light = mix(float3(.012,.020,.025),float3(.64,.77,.87),sky);
    float2 q = ray.xy/(.30+abs(ray.z)) + origin.xy*.26;
    float2 pane = rotate(q-float2(-.45,-.38),-.32);
    float window = (1-smoothstep(.48,.62,abs(pane.x))) * (1-smoothstep(.17,.26,abs(pane.y)));
    float mullions = smoothstep(.006,.030,abs(fract((pane.x+.6)*3.0)-.5));
    light += float3(1.68,1.77,1.88)*window*(.36+.64*mullions);
    float strip = exp(-abs(q.y+.46*q.x-.24)*19.0);
    light += float3(1.18,.82,.51)*strip;
    float sweep = exp(-abs(q.x-.24*q.y-.80)*13.0);
    return light + float3(.47,.76,.83)*sweep;
}

[[host_name("closeGlassFragment")]]
fragment float4 glassFragment(GlassVertex in [[stage_in]], constant float4 &u [[buffer(0)]],
                              texture2d<float> source [[texture(0)]],
                              texture2d<float> behind [[texture(1)]],
                              constant float &hasBackdrop [[buffer(1)]]) {
    float t = u.z, release = in.release;
    if (in.layer < .5) {
        float opacity = .12*release * smoothstep(.0003,.006 + .06*abs(in.world.z),in.edge);
        return float4(0,0,0,opacity);
    }
    float3 view = normalize(float3(-in.world.xy*.45,1));
    float3 n = normalize(in.normal);
    if (dot(n,view) <= 0) discard_fragment();
    float ndv = saturate(dot(n,view));
    float edgePx = max(fwidth(in.edge), 1.0/min(u.x,u.y));
    float seam = 1-smoothstep(.00018,.00055+.65*edgePx,in.edge);
    float2 aspect = metric(u);
    float dist = length((in.uv-float2(.41,.38))*aspect);
    float arrival = .018+.13*dist;
    float crack = smoothstep(arrival,arrival+.013,t);
    float propagation = exp(-abs(t-arrival)*54.0);
    // Short shutter exposure on the rapidly spinning coating. The small
    // symmetric taps retain sharp type on suspended and settled pieces.
    float2 shutter = clamp(in.velocity*.0014,float2(-.014),float2(.014));
    float3 printed = .50*source.sample(film,in.uv).rgb
                   + .25*source.sample(film,in.uv+shutter).rgb
                   + .25*source.sample(film,in.uv-shutter).rgb;
    float2 screenUV = in.position.xy/u.xy;
    float3 ray = refract(-view,n,1.0/1.51);
    float2 offset = (ray.xy/max(.22,abs(ray.z)) + view.xy) * (.025+.042*in.cut) / aspect;
    float2 through = screenUV + offset;
    float3 refracted = float3(behind.sample(film,through+.036*offset).r,
                              behind.sample(film,through).g,
                              behind.sample(film,through-.047*offset).b);
    // Slight curvature gives broad faces a moving gradient as the light crosses
    // a rotating shard. Keep the bevel normal discontinuous at the cut.
    float2 flex = float2(.10*in.world.x + .075*sin(in.world.y*3.8+in.phase*6),
                         -.13*in.world.y + .055*cos(in.world.x*5.0+in.phase*8));
    n = normalize(n + float3(flex*release*(1-in.cut),0));
    float3 reflected = reflect(-view,n);
    float3 env = environmentLight(reflected,in.world);
    // Two interfaces within a wedged shard produce separated reflections.
    // Dispersion is most visible on a freshly exposed fracture at grazing
    // incidence. Offset each reflected wavelength around the cut normal.
    float wedge = (.008+.032*in.cut)*(1-ndv);
    float3 secondRay = normalize(reflected+float3(wedge,-wedge*.7,0));
    float3 innerReflection = float3(environmentLight(normalize(secondRay+float3(wedge,0,0)),in.world).r,
                                    environmentLight(secondRay,in.world).g,
                                    environmentLight(normalize(secondRay-float3(wedge,0,0)),in.world).b);
    float critical = smoothstep(.62,.88,sqrt(1-ndv*ndv));
    env += innerReflection*(.13+.52*critical*in.cut);
    float fresnel = .044 + .956*pow(1-ndv,5.0);
    float path = 1/max(.15,ndv) + in.cut*2.7;
    float3 transmission = exp(-float3(.32,.075,.11)*path);
    // Preserve the outgoing glyphs as an emissive coating on each plate. The
    // ground and the successor remain visible through the exposed substrate.
    float3 coarse = source.sample(film,in.uv,level(4.5)).rgb;
    float3 ink = max(float3(0),printed-.65*coarse);
    float3 transmitted = refracted * transmission * (.79-.28*in.cut);
    float reflectance = saturate(.24 + fresnel*.72 + in.cut*.48);
    float3 material = transmitted*(1-reflectance)*hasBackdrop
                    + (1-transmission)*float3(.16,.36,.39)
                    + env*reflectance + ink*(1-reflectance)*.88;
    // The short, white reflection from the impact skims across the face of
    // the sheet before it breaks. Its fringes split at high-stress edges.
    float front = dist - (t-.023)*4.1;
    float3 stressLight = exp(-abs(front-float3(.003,0,-.003))*46.0);
    float3 intact = printed*(1-.68*crack*seam);
    float faceGlint = crack * exp(-in.edge/(.0013+edgePx)) * (.20+.78*propagation);
    intact += faceGlint*float3(.54,.63,.65);
    intact += stressLight*float3(.22,.27,.29)*exp(-t*7.0)*(.22+.78*crack);
    float3 color = mix(intact,material,release);
    color += sqrt(env)*in.cut*in.strike*.23;
    float alpha = mix(1.0, mix(.60+.39*reflectance,.97,hasBackdrop),release);
    if (in.layer < 1.5) {
        float gap = max(0.0,(floorHeight(in.world.z,aspect.y)-in.world.y)/aspect.y);
        alpha *= release*.28*exp(-16*gap);
        color *= float3(.65,.75,.78);
    }
    return float4(max(0.0,color)*alpha,alpha);
}
} // namespace tab_close
