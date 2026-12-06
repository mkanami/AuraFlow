import Foundation

enum WallpaperWaterShader {
    static let source = """
    fragment float4 surfaceWater(PaneVertex in [[stage_in]], texture2d<float> scene [[texture(0)]],
        constant float4 *data [[buffer(0)]]) {
        constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
        float level=data[0].x, strength=data[0].y, time=data[0].z, aspect=data[0].w;
        if(level<=0) return float4(0);
        float2 p=float2(in.uv.x,1-in.uv.y);
        float surface=level;
        if(level<1) surface+=(sin(p.x*15+time*1.6)+sin(p.x*31-time*1.2)*0.35)*0.008*strength;
        float depth=surface-p.y, pixel=1.0f/data[1].y;
        if(depth<0) return float4(0);
        float2 q=float2(p.x*aspect,p.y);
        float2 normal=float2(cos(q.x*24+q.y*13+time*1.7),sin(q.x*17-q.y*29-time*1.2))*0.0018;
        float disturbance=0;
        for(uint i=0;i<uint(data[1].z);i++) {
            float4 ring=data[i+2]; float age=max(0.0f,time-ring.z);
            float2 d=q-float2(ring.x*aspect,ring.y);
            float r=max(0.001f,length(d)), front=r-age*0.28;
            float envelope=exp(-front*front*160)*exp(-age*1.1)*ring.w;
            float phase=front*76;
            float wave=sin(phase)*envelope;
            normal+=d/r*(cos(phase)*76-sin(phase)*front*320)*envelope*0.00028;
            disturbance+=wave;
        }
        float2 offset=clamp(normal*strength,float2(-0.025),float2(0.025));
        offset.x/=max(0.2f,aspect); offset.y=-offset.y;
        float3 color=scene.sample(s,in.uv+offset).rgb;
        float immersion=smoothstep(0.0f,0.12f,depth);
        color*=mix(float3(0.92,0.98,1.0),float3(0.68,0.84,0.91),immersion*0.55);
        color+=float3(0.015,0.065,0.085)*(0.4+immersion*0.6);
        // A narrow reflected strip and a soft meniscus define the actual waterline.
        float edge=exp(-depth/max(pixel,0.001f)*0.65);
        float2 mirror=float2(in.uv.x,clamp(1-surface-depth*0.7,0.0f,1.0f));
        float reflection=exp(-depth*55)*0.32;
        color=mix(color,scene.sample(s,mirror+offset*0.5).rgb,reflection);
        color+=float3(0.67,0.88,0.95)*edge*0.30;
        float caustic=pow(max(0.0f,sin(q.x*42+q.y*25+time)+sin(q.x*31-q.y*37-time*1.3)-1.4),2.0f);
        color+=float3(0.17,0.25,0.25)*caustic*strength*immersion;
        color+=float3(0.15,0.22,0.25)*disturbance*0.12*strength;
        return float4(clamp(color,0.0f,1.0f),1);
    }
    """
}
