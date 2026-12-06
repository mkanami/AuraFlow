import Foundation

enum WallpaperWaterShader {
    static let source = """
    float waterSample(constant float4 *data,int index) {
        index=clamp(index,0,int(data[1].w)-1);
        return data[3+index/4][index%4];
    }
    float waterHeight(constant float4 *data,float x) {
        float level=data[0].x;
        if(level<=0 || level>=1) return level;
        float at=clamp(x,0.0f,1.0f)*(data[1].w-1),t=fract(at);
        int i=min(int(data[1].w)-2,int(at));
        if(at>=data[1].w-1) t=1;
        float a=waterSample(data,i-1),b=waterSample(data,i),c=waterSample(data,i+1),d=waterSample(data,i+2);
        float h=b+0.5f*t*(c-a+t*(2*a-5*b+4*c-d+t*(3*(b-c)+d-a)));
        float time=data[0].z;
        float ambient=(sin(x*15+time*1.6f)+sin(x*31-time*1.2f)*0.35f)*0.004f*data[0].y;
        return clamp(level+ambient+h,0.0f,1.0f);
    }
    fragment float4 surfaceWater(PaneVertex in [[stage_in]], texture2d<float> scene [[texture(0)]],
        constant float4 *data [[buffer(0)]]) {
        constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
        float level=data[0].x,strength=data[0].y,time=data[0].z,aspect=data[0].w;
        if(level<=0) return float4(0);
        float2 p=float2(in.uv.x,1-in.uv.y);
        float surface=waterHeight(data,p.x),depth=surface-p.y,pixel=1.0f/data[1].y;
        if(depth < -pixel) return float4(0);
        float epsilon=1.0f/data[1].x;
        float slope=(waterHeight(data,p.x+epsilon)-waterHeight(data,p.x-epsilon))/(2*epsilon*aspect);
        float2 q=float2(p.x*aspect,p.y);
        float2 normal=float2(cos(q.x*24+q.y*13+time*1.7),sin(q.x*17-q.y*29-time*1.2))*0.0018;
        normal.x-=clamp(slope,-3.0f,3.0f)*exp(-max(0.0f,depth)*10)*0.013;
        float2 pocketDelta=float2((p.x-data[2].x)*aspect,p.y-data[2].y);
        float pocketDistance=length(pocketDelta),pocketRadius=data[2].z;
        float pocketRim=0,pocketCoverage=1;
        if(pocketRadius>0.00001f) {
            float2 direction=pocketDelta/max(pocketDistance,0.00001f);
            pocketCoverage=smoothstep(pocketRadius*0.78f,pocketRadius+pixel*0.8f,pocketDistance);
            pocketRim=exp(-pow((pocketDistance-pocketRadius)/(pocketRadius*0.18f+pixel),2.0f));
            // Water piles up around the small air pocket and curls in its wake.
            float shoulder=exp(-pow((pocketDistance-pocketRadius*1.6f)/max(0.001f,pocketRadius*1.1f),2.0f));
            normal+=direction*shoulder*(0.003f+data[2].w*0.008f);
            normal+=float2(-direction.y,direction.x)*shoulder*data[2].w*0.003f;
        }
        float disturbance=0;
        uint rippleStart=3+(uint(data[1].w)+3)/4;
        for(uint i=0;i<uint(data[1].z);i++) {
            float4 ring=data[rippleStart+i]; float age=max(0.0f,time-ring.z);
            float2 d=q-float2(ring.x*aspect,ring.y);
            float r=max(0.001f,length(d)),front=r-age*0.28;
            float envelope=exp(-front*front*160)*exp(-age*1.1)*ring.w;
            float phase=front*76,wave=sin(phase)*envelope;
            normal+=d/r*(cos(phase)*76-sin(phase)*front*320)*envelope*0.00028;
            disturbance+=wave;
        }
        float2 offset=clamp(normal*strength,float2(-0.035),float2(0.035));
        offset.x/=max(0.2f,aspect); offset.y=-offset.y;
        float3 color=scene.sample(s,in.uv+offset).rgb;
        float immersion=smoothstep(0.0f,0.12f,depth);
        color*=mix(float3(0.92,0.98,1.0),float3(0.68,0.84,0.91),immersion*0.55);
        color+=float3(0.015,0.065,0.085)*(0.4+immersion*0.6);
        float normalDepth=max(0.0f,depth)/sqrt(1+slope*slope);
        float edge=exp(-normalDepth/max(pixel,0.001f)*0.65);
        float2 mirror=float2(in.uv.x,clamp(1-surface-depth*0.7,0.0f,1.0f));
        float roll=exp(-normalDepth*40);
        float3 reflected=scene.sample(s,mirror+offset*0.5).rgb;
        color=mix(color,reflected,roll*0.46);
        // A shaded fold below a moving highlight gives the wave a liquid lip.
        float fold=exp(-pow((normalDepth-0.012f)/0.010f,2.0f));
        color*=1-fold*(0.08f+clamp(abs(slope)*0.12f,0.0f,0.14f));
        float3 surfaceNormal=normalize(float3(-slope,0.18f*sin(q.x*19-time),1));
        float reflectionLight=pow(max(0.0f,dot(surfaceNormal,normalize(float3(-0.45f,0.55f,1)))),28.0f);
        color+=float3(0.68f,0.84f,0.94f)*reflectionLight*roll*0.18f;
        float crest=clamp(abs(slope)*0.65,0.0f,1.0f);
        float foam=(0.5f+0.5f*sin(p.x*1700+time*13))*crest*crest;
        color+=float3(0.67,0.88,0.95)*edge*(0.17+foam*0.55);
        float caustic=pow(max(0.0f,sin(q.x*42+q.y*25+time)+sin(q.x*31-q.y*37-time*1.3)-1.4),2.0f);
        color+=float3(0.17,0.25,0.25)*caustic*strength*immersion;
        color+=float3(0.15,0.22,0.25)*disturbance*0.12*strength;
        float pocketGlint=pow(max(0.0f,dot(pocketDelta/max(pocketDistance,0.00001f),normalize(float2(-0.45f,0.8f)))),8.0f);
        color=color*(1-pocketRim*0.08f)+float3(0.75f,0.9f,1.0f)*pocketRim*(0.025f+pocketGlint*0.18f);
        float alpha=clamp(depth/pixel+0.5f,0.0f,1.0f)*pocketCoverage;
        return float4(clamp(color,0.0f,1.0f)*alpha,alpha);
    }
    struct Splash { float4 geometry; float4 motion; };
    struct SplashVertex { float4 position [[position]]; float2 uv; float2 local; float radius; float opacity; };
    vertex SplashVertex splashVertex(uint vid [[vertex_id]],uint index [[instance_id]],
        constant Splash *drops [[buffer(0)]],constant float4 &pane [[buffer(1)]]) {
        const float2 corners[6]={float2(-1,-1),float2(1,-1),float2(-1,1),float2(-1,1),float2(1,-1),float2(1,1)};
        Splash drop=drops[index]; float2 local=corners[vid];
        float2 p=local*drop.geometry.z*float2(1,drop.geometry.w);
        float angle=atan2(drop.motion.y,drop.motion.x*pane.w)-M_PI_F*0.5f;
        float c=cos(angle),s=sin(angle);
        p=float2(c*p.x-s*p.y,s*p.x+c*p.y); p.x/=pane.w;
        p+=drop.geometry.xy;
        SplashVertex out; out.position=float4(p*2-1,0,1);out.uv=float2(p.x,1-p.y);
        out.local=local;out.radius=drop.geometry.z;out.opacity=drop.motion.z;return out;
    }
    fragment float4 splashFragment(SplashVertex in [[stage_in]],texture2d<float> scene [[texture(0)]],constant float4 *data [[buffer(0)]]) {
        float r2=dot(in.local,in.local);if(r2>=1) discard_fragment();
        constexpr sampler s(coord::normalized,address::clamp_to_edge,filter::linear);
        float z=sqrt(max(0.0f,1-r2));
        float3 normal=normalize(float3(in.local,z));
        float3 color=scene.sample(s,in.uv+in.local*in.radius*0.65).rgb*float3(0.82,0.95,1);
        float spec=pow(max(0.0f,dot(normal,normalize(float3(-0.5,0.7,0.7)))),24.0f);
        float rim=pow(1-z,3.0f);
        color+=float3(0.65,0.87,1)*(spec*0.8+rim*0.25);
        float alpha=(1-smoothstep(0.75f,1.0f,r2))*0.90*in.opacity;
        if(data[2].z>0.00001f) {
            float2 delta=float2((in.uv.x-data[2].x)*data[0].w,1-in.uv.y-data[2].y);
            alpha*=smoothstep(data[2].z*0.78f,data[2].z+0.8f/data[1].y,length(delta));
        }
        return float4(clamp(color,0.0f,1.0f)*alpha,alpha);
    }
    """
}
