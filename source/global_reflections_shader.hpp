@R"MSL(
#include <metal_stdlib>
using namespace metal;

struct Camera {
    float4x4 clipToView;
    float4x4 viewToWorld;
    float4 lighting; // Environment intensity, opaque probe threshold, material count, frame phase
};
struct History {
    half4 ssr;
    half4 sdf;
    half4 surface;
    half4 tracedHit;
};
struct ResolveParameters { uint reuseHistory, mode; };

constant float3 luminance = float3(.2126f, .7152f, .0722f);
constant float pi = 3.14159265358979323846f;
constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

inline void shBasis(float3 d, thread float (&v)[9]) {
    v[0]=.282095f;
    v[1]=.488603f*d.y; v[2]=.488603f*d.z; v[3]=.488603f*d.x;
    v[4]=1.092548f*d.x*d.y; v[5]=1.092548f*d.y*d.z;
    v[6]=.315392f*(3.f*d.z*d.z-1.f);
    v[7]=1.092548f*d.x*d.z; v[8]=.546274f*(d.x*d.x-d.y*d.y);
}

kernel void projectProbe(texturecube_array<float> sky [[texture(0)]],
                         device float4 *coeff [[buffer(0)]],
                         uint i [[thread_position_in_grid]]) {
    if(i>=9)return;
    float3 sum=0.f;
    constexpr uint count=160;
    for(uint j=0;j<count;++j){
        float z=1.f-2.f*(float(j)+.5f)/float(count);
        float radius=sqrt(max(0.f,1.f-z*z));
        float a=float(j)*2.39996323f;
        float3 d=float3(radius*cos(a), radius*sin(a), z);
        float basis[9];
        shBasis(d,basis);
        sum+=max(0.f,sky.sample(linearClamp,d,0,level(1)).rgb)*basis[i];
    }
    // Cosine convolution followed by the Lambert 1/pi normalization.
    float band=i==0?1.f:(i<=3?2.f/3.f:.25f);
    coeff[i]=float4(sum*(4.f*pi*band/float(count)),1.f);
}

inline float3 evaluateProbe(float3 d, device const float4 *coeff) {
    float basis[9]; shBasis(d,basis);
    float3 rgb=0.f;
    for(uint i=0;i<9;++i)rgb+=basis[i]*coeff[i].rgb;
    return max(0.f,rgb);
}

inline float3 readNormal(float4 v) {
    uint2 high=uint2(floor(v.xy*255.f+.5f));
    uint low=uint(floor(v.w*255.f+.5f))&254u;
    uint2 packed=(high<<uint2(3,4)) | uint2((low>>1u)&7u,low>>4u);
    float2 p=float2(packed)*float2(2.6f/2047.f,2.6f/4095.f)-1.3f;
    float magnitude=dot(p,p);
    return float3(2.f*p,magnitude-1.f)/(1.f+magnitude);
}

inline float3 safeNormalize(float3 v) { return v*rsqrt(max(.00000001f,dot(v,v))); }

inline float3 specularColor(uint material,float dielectric) {
    float3 tint=float3(material>>24u,(material>>16u)&255u,(material>>8u)&255u)/255.f;
    if((material&255u)!=0u)return tint;
    float y=dot(tint,luminance);
    return mix(float3(1.f),tint/(y+.000001f),saturate(y*10000.f))*dielectric;
}

inline float receiverDepth(uint word) {return abs(float(as_type<half>(ushort(word>>16u))));}
inline float fallbackWeight(uint word) { return rint(float(word&255u)*(63.f/255.f))/63.f; }

inline float3 blendProbe(float3 hitLight,float3 skyLight,float3 ambient,float threshold,bool hit) {
    if(!hit)return skyLight;
    float reference=dot(ambient,ambient);
    float signal=dot(hitLight,hitLight);
    if(reference <= signal || reference<=1.e-8f)return hitLight;
    float agreement=sqrt(saturate(dot(ambient,hitLight)/reference)+.0001f);
    float t=saturate((agreement-threshold)*10.f);
    return mix(hitLight,skyLight,t);
}

kernel void prepareRadiance(
  texture2d<float,access::read> sourceSSR [[texture(0)]],
  texture2d<float,access::read> combined [[texture(1)]],
  texture2d<uint,access::read> packed [[texture(2)]],
  texture2d<float,access::read> hits [[texture(3)]],
  texture2d<float,access::read> g1 [[texture(4)]],
  texture2d<float,access::read> g2 [[texture(5)]],
  depth2d<float,access::read> clipDepth [[texture(6)]],
  texturecube_array<float> sky [[texture(7)]],
  texture2d<float> brdf [[texture(8)]],
  texture2d<half,access::write> rawSSR [[texture(9)]],
  texture2d<half,access::write> rawSDF [[texture(10)]],
  texture2d<half,access::write> material [[texture(11)]],
  texture2d<half,access::write> traced [[texture(12)]],
  device const uint2 *materials [[buffer(0)]],
  device const float4 *coefficients [[buffer(1)]],
  constant Camera &camera [[buffer(2)]],
  constant ResolveParameters &options [[buffer(4)]],
  uint2 p [[thread_position_in_grid]]) {
    uint2 size=uint2(combined.get_width(),combined.get_height());
    if(any(p>=size))return;
    float4 normalGloss=g1.read(p), properties=g2.read(p);
    float3 n=readNormal(normalGloss);
    float gloss=saturate(normalGloss.z);
    float roughness=1.f-gloss;
    float2 clip=(float2(p)+.5f)/float2(size)*float2(2.f,-2.f)+float2(-1.f,1.f);
    float4 view=camera.clipToView*float4(clip,clipDepth.read(p),1.f);
    float3 eye=-safeNormalize(view.xyz*sign(view.w));
    float nv=saturate(dot(n,eye));
    uint id=(uint(properties.z*255.f)<<8u)|uint(properties.w*255.f);
    uint kind=id<uint(camera.lighting.z)?materials[id].x:3u;
    float2 lookup=brdf.sample(linearClamp,float2(nv,gloss),level(0)).rg;
    float3 factor=lookup.x*specularColor(kind,properties.y)+lookup.y;
    if((kind&255u)==3u)factor=0.f;
    factor=max(0.f,factor);
    float3 undo=max(factor,float3(.001f));
    uint word=packed.read(p).x;
    float missing=float(word&255u)/255.f;
    float w=fallbackWeight(word);
    float3 ssrColor=max(0.f,sourceSSR.read(p).rgb);
    float3 allColor=max(0.f,combined.read(p).rgb);
    float3 sdfColor=w>.015f?max(0.f,allColor-ssrColor)/(undo*w):float3(0.f);
    float3 ssr=ssrColor/undo;
    float h=hits.read(p).w;
    bool hit=isfinite(h) && h>=0.f && h<60000.f;
    float3 reflected=safeNormalize((camera.viewToWorld*float4(reflect(-eye,n),0.f)).xyz);
    float mipCount=float(sky.get_num_mip_levels());
    float3 skyLight=max(0.f,sky.sample(linearClamp,reflected,0,level(clamp(roughness*(mipCount-1.f),0.f,mipCount-1.f))).rgb)*camera.lighting.x;
    float3 ambient=evaluateProbe(reflected,coefficients)*camera.lighting.x;
    bool useful=hit && dot(sdfColor,luminance)>.00004f;
    bool hasProbe=dot(max(skyLight,ambient),luminance)>.0001f;
    bool useProbe=12u>=2u;
    float3 fallback=useProbe && hasProbe?
        blendProbe(sdfColor,skyLight,ambient,camera.lighting.y,useful):sdfColor;
    // Control's sparse hit buffer can contain positive hits with isolated high
    // energy. Use the probe for that sample when the receiving surface supplies
    // no supporting ray. Apply the test to SDF radiance alone.
    if(useProbe && hasProbe && useful && w>.08f){
        float rayY=dot(fallback,luminance);
        float probeY=dot(max(skyLight,ambient),luminance);
        if(rayY>probeY*1.35f+.012f){
            constexpr int2 offsets[8]={{-1,0},{1,0},{0,-1},{0,1},{-2,-2},{2,2},{2,-2},{-2,2}};
            float strongest=0.f, second=0.f, across=0.f, earlier=0.f;
            uint samples=0;
            float z=receiverDepth(word);
            for(uint k=0;k<8;++k){
                int2 iq=int2(p)+offsets[k];
                if(any(iq<0) || any(iq>=int2(size))) { earlier=0.f;continue; }
                uint2 q=uint2(iq);
                uint qw=packed.read(q).x;
                float qWeight=fallbackWeight(qw);
                float4 qNormal=g1.read(q);
                if(qWeight<.08f || abs(receiverDepth(qw)-z)>max(.012f,.018f*z) ||
                   abs(qNormal.z-gloss)>.065f || dot(n,readNormal(qNormal))<.985f){
                    earlier=0.f;continue;
                }
                float3 qRadiance=max(0.f,combined.read(q).rgb-sourceSSR.read(q).rgb)/(undo*qWeight);
                float qY=dot(qRadiance,luminance);
                if(!isfinite(qY)) { earlier=0.f;continue; }
                ++samples;
                second=max(second,min(strongest,qY));strongest=max(strongest,qY);
                if(k&1u)across=max(across,min(earlier,qY));
                earlier=qY;
            }
            float supported=max(across*1.45f,second*1.12f);
            if(samples>=4 && rayY>max(supported,probeY*1.45f)+.018f)fallback=skyLight;
        }
    }
    if(12u>=7u && hasProbe && w>.015f){
        const float skyMip=clamp(roughness*(mipCount-1.f)+.9f,0.f,mipCount-1.f);
        const float3 stableProbe=max(0.f,sky.sample(linearClamp,reflected,0,level(skyMip)).rgb)*camera.lighting.x;
        // The crossover is where the screen ray and distance-field ray each
        // supply a material portion of the result. Prefer the probe in that
        // region while retaining full SDF where there is little SSR coverage.
        const float crossover=smoothstep(.03f,.18f,w)*smoothstep(.07f,.28f,1.f-w);
        const float amount=12u>=8u ? 1.f : .90f*crossover;
        fallback=mix(fallback,stableProbe,amount);
    }
    if(!all(isfinite(fallback)) || any(fallback>65500.f))fallback=0.f;
    if(!all(isfinite(ssr)) || any(ssr>65500.f))ssr=0.f;
    rawSSR.write(half4(half3(ssr),half(1.f-missing)),p);
    rawSDF.write(half4(half3(fallback),half(w)),p);
    material.write(half4(half3(factor),half(gloss)),p);
    bool validRadiance=useful && all(isfinite(sdfColor)) && all(sdfColor<65500.f);
    traced.write(validRadiance?half4(half3(sdfColor),half(1.f)):half4(0.f),p);

}

struct HitEstimate { float3 color; float trust; };
inline HitEstimate supportedHit(
    texture2d<half,access::read> traced,
    texture2d<float,access::read> hit,
    texture2d<uint,access::read> packed,
    texture2d<float,access::read> normals,
    uint2 p, uint2 size, float z, float gloss, float3 normal, float distance,
    History previous, bool reuse, bool relaxed) {
    float4 sample=float4(traced.read(p));
    if(sample.a<.5f || distance<0.f || z<=0.f)return {};
    constexpr int2 offsets[]={{-1,0},{1,0},{0,-1},{0,1},{-2,-2},{2,2},{2,-2},{-2,2}};
    float3 sum=0.f;
    float evidence=0.f;
    float agreement[8]={};
    float peak=0.f;
    float targetY=dot(sample.rgb,luminance);
    for(uint i=0;i<8;i++){
        int2 iq=int2(p)+offsets[i];
        if(any(iq<0) || any(iq>=int2(size)))continue;
        uint2 q=uint2(iq);
        float4 neighbor=float4(traced.read(q));
        if(neighbor.a<.5f)continue;
        float qz=receiverDepth(packed.read(q).x);
        if(qz<=0.f || abs(z-qz)>max(.008f,.022f*z))continue;
        float4 g=normals.read(q);
        if(abs(g.z-gloss)>.065f || dot(normal,readNormal(g))<.98f)continue;
        float d=hit.read(q).w;
        if(!isfinite(d) || d<0.f || abs(distance-d)>max(.35f,(relaxed?.24f:.15f)*distance))continue;
        float y=dot(neighbor.rgb,luminance);
        float radianceAgreement=min(y,targetY)/max(.003f,max(y,targetY));
        if(radianceAgreement<(relaxed?.30f:.48f))continue;
        agreement[i]=radianceAgreement*(i<4u?1.f:.85f);
        sum+=neighbor.rgb*agreement[i];
        evidence+=agreement[i];
        peak=max(peak,y);
    }
    float opposite=0.f;
    for(uint k=0;k<8;k+=2)opposite=max(opposite,min(agreement[k],agreement[k+1]));
    float oldest=float(previous.tracedHit.w);
    float3 temporal=float3(previous.tracedHit.rgb);
    float temporalY=dot(temporal,luminance);
    if(reuse && oldest>0.f && previous.surface.y>=0.h &&
       abs(distance-float(previous.surface.y))<max(.25f,.11f*distance) &&
       abs(temporalY-targetY)<max(.013f,.45f*max(temporalY,targetY)) && evidence>.38f){
        float historyWeight=min(.84f,oldest);
        sum+=temporal*historyWeight;
        evidence+=historyWeight;
    }
    if(evidence<(relaxed?.44f:.82f))return {};
    float3 mean=sum/evidence;
    float stableY=dot(mean,luminance);
    float clip=max(stableY*1.36f+.008f,.82f*peak);
    float3 center=sample.rgb*min(1.f,clip/max(targetY,1.e-6f));
    float support=max(smoothstep(.65f,relaxed?1.65f:2.5f,evidence),.75f*opposite);
    return {mix(mean,center,.52f*support),support};
}

struct NearbyRay { float3 color; float distance; float luma; float weight; };
inline HitEstimate fillHitGap(
    texture2d<half,access::read> traced,
    texture2d<float,access::read> hit,
    texture2d<uint,access::read> packed,
    texture2d<float,access::read> normals,
    uint2 p, uint2 size, float z, float gloss, float3 normal) {
    constexpr int2 offsets[]={{-2,0},{2,0},{0,-2},{0,2},
        {-2,-2},{2,2},{2,-2},{-2,2},{-4,1},{4,-1},{1,4},{-1,-4},
        {-4,-4},{4,4},{4,-4},{-4,4}};
    NearbyRay rays[16];
    uint count=0;
    for(uint i=0;i<16;++i){
        int2 iq=int2(p)+offsets[i];
        if(any(iq<0) || any(iq>=int2(size)))continue;
        uint2 q=uint2(iq);
        float4 candidate=float4(traced.read(q));
        if(candidate.a<.5f)continue;
        float qz=receiverDepth(packed.read(q).x);
        if(qz<=0.f || abs(z-qz)>max(.015f,.028f*z))continue;
        float4 g=normals.read(q);
        if(abs(g.z-gloss)>.062f || dot(normal,readNormal(g))<.977f)continue;
        float distance=hit.read(q).w;
        if(!isfinite(distance) || distance<0.f)continue;
        rays[count++]={candidate.rgb,distance,dot(candidate.rgb,luminance),i<8u?1.f:.58f};
    }
    if(count<2u)return {};
    HitEstimate best={};
    for(uint i=0;i<count;++i){
        NearbyRay h=rays[i];
        float3 sum=h.color*h.weight;
        float weight=h.weight;
        uint neighbors=0u;
        for(uint j=0;j<count;++j){
            if(j==i)continue;
            NearbyRay q=rays[j];
            float range=max(.45f,.18f*min(h.distance,q.distance));
            if(abs(h.distance-q.distance)>range)continue;
            float similarity=min(h.luma,q.luma)/max(.002f,max(h.luma,q.luma));
            if(similarity<.58f)continue;
            float w=q.weight*similarity;
            sum+=q.color*w;
            weight+=w;
            ++neighbors;
        }
        if(!neighbors)continue;
        float trust=min(.80f,.20f*weight);
        if(trust>best.trust)best={sum/weight,trust};
    }
    return best;
}

kernel void resolveRadiance(
  texture2d<half,access::read> ssr [[texture(0)]],
  texture2d<half,access::read> sdf [[texture(1)]],
  texture2d<half,access::read> material [[texture(2)]],
  texture2d<uint,access::read> packed [[texture(3)]],
  texture2d<float,access::read> hit [[texture(4)]],
  texture2d<float,access::read> velocity [[texture(5)]],
  texture2d<float,access::read> g1 [[texture(6)]],
  texture2d<float,access::write> result [[texture(7)]],
  texture2d<half,access::read> traced [[texture(8)]],
  device const History *old [[buffer(0)]],
  device History *next [[buffer(1)]],
  constant ResolveParameters &options [[buffer(2)]],
  uint2 p [[thread_position_in_grid]]) {
    uint2 size=uint2(result.get_width(),result.get_height());
    if(any(p>=size))return;
    uint index=p.y*size.x+p.x;
    uint word=packed.read(p).x;
    float z=receiverDepth(word);
    float4 presentSSR=float4(ssr.read(p)), presentSDF=float4(sdf.read(p));
    float4 surface=float4(material.read(p));
    float h=hit.read(p).w;
    h=isfinite(h) && h>=0.f && h<60000.f?h:-1.f;
    float2 motion=velocity.read(p).xy;
    float2 oldPixel=float2(p)+motion*float2(size);
    bool resolveWeightedFallback=12u>=6u;
    float3 currentSSR=presentSSR.rgb;
    // The renderer supplies a per-ray complement of the screen-space weight.
    // Resolve the weighted contribution, so the final composite cannot
    // reintroduce full-resolution changes in coverage into clean radiance.
    float3 currentSDF=presentSDF.rgb*(resolveWeightedFallback?presentSDF.w:1.f);
    float gloss=surface.w;
    float3 n=readNormal(g1.read(p));
    float weight=2.f, fallbackWeights=2.f;
    currentSSR*=weight;currentSDF*=fallbackWeights;
    constexpr int2 offsets[]={{-1,0},{1,0},{0,-1},{0,1}};
    for(uint k=0;k<4;++k){
        uint2 q=uint2(clamp(int2(p)+offsets[k],int2(0),int2(size)-1));
        float qz=receiverDepth(packed.read(q).x);
        if(z<=0.f || abs(z-qz)>max(.008f,.018f*z))continue;
        float4 qNormal=g1.read(q);
        float normalAgreement=smoothstep(.95f,.999f,dot(n,readNormal(qNormal)));
        float agreement=normalAgreement*saturate(1.f-abs(gloss-qNormal.z)*10.f);
        float4 a=float4(ssr.read(q)),b=float4(sdf.read(q));
        float wa=agreement*(1.f-abs(presentSSR.w-a.w));
        float wb=agreement*(1.f-abs(presentSDF.w-b.w));
        currentSSR+=a.rgb*wa;weight+=wa;
        float3 fallbackSample=b.rgb*(resolveWeightedFallback?b.w:1.f);
        currentSDF+=fallbackSample*wb;fallbackWeights+=wb;
    }
    currentSSR/=weight;currentSDF/=fallbackWeights;
    float best=.05f;History history={};
    if(options.reuseHistory && all(isfinite(motion)) && all(oldPixel>=0.f) && all(oldPixel<float2(size)-1.f)){
        uint2 base=uint2(floor(oldPixel));
        for(uint y=0;y<2;++y)for(uint x=0;x<2;++x){
            uint2 q=base+uint2(x,y);History cell=old[q.y*size.x+q.x];
            float pz=float(cell.surface.x);
            if(pz<=0.f || z<=0.f)continue;
            float d=abs(pz-z)/max(pz,z);
            float score=saturate(1.f-d/.02f)*saturate(1.f-length(float2(q)-oldPixel)*.65f);
            score*=saturate(1.f-abs(float(cell.surface.z)-gloss)*8.f);
            if(score>best){history=cell;best=score;}
        }
    }
    bool reuse=best>.05f;
    bool sameHit=h<0.f ? history.surface.y<0.h : history.surface.y>=0.h &&
        abs(h-float(history.surface.y))<max(.4f,h*.25f);
    float sConfidence=1.f-abs(float(history.ssr.w)-presentSSR.w);
    if(reuse){
        currentSSR=mix(currentSSR,float3(history.ssr.rgb),.2f*sConfidence);
        if(sameHit && 12u<9u)currentSDF=mix(currentSDF,float3(history.sdf.rgb),.2f);
    }
    HitEstimate geometry={};
    if(12u>=9u){
        bool relaxed=12u>=10u;
        geometry=supportedHit(traced,hit,packed,g1,p,size,z,gloss,n,h,history,reuse,relaxed);
        if(12u>=11u && geometry.trust<.36f && z>0.f && presentSDF.w>.08f){
            HitEstimate filled=fillHitGap(traced,hit,packed,g1,p,size,z,gloss,n);
            if(filled.trust>geometry.trust)geometry=filled;
        }
        if(12u==12u){
            float prior=saturate(float(history.tracedHit.w));
            float shift=length(motion*float2(size));
            float validHistory=reuse?best*saturate(1.f-shift/16.f):0.f;
            float memoryWeight=.88f*validHistory;
            float3 probeColor=currentSDF/max(.015f,presentSDF.w);
            float3 measured=geometry.trust>.07f?geometry.color:probeColor;
            geometry.color=mix(measured,float3(history.tracedHit.rgb),memoryWeight);
            geometry.trust=mix(geometry.trust,prior,memoryWeight);
            const float limit=max(.012f,1.25f*dot(probeColor,luminance));
            float3 correction=(geometry.color-probeColor)*presentSDF.w;
            float magnitude=abs(dot(correction,luminance));
            correction*=min(1.f,limit*presentSDF.w/max(.00001f,magnitude));
            currentSDF+=correction*.62f*smoothstep(.15f,.6f,geometry.trust);
        }else{
            float3 tracedContribution=geometry.color*presentSDF.w;
            currentSDF=mix(currentSDF,tracedContribution,(relaxed?.90f:.73f)*geometry.trust);
        }

    }
    next[index]={half4(half3(currentSSR),half(presentSSR.w)),half4(half3(currentSDF),half(presentSDF.w)),
        half4(half(z),half(h),half(gloss),half(1.f)),
        half4(half3(geometry.color),half(geometry.trust))};
    float3 weightedFallback=resolveWeightedFallback?currentSDF:currentSDF*presentSDF.w;
    float3 radiance=currentSSR+weightedFallback;
    // This is the only material weighting in the resolve.
    float3 color=min(60000.f,max(0.f,radiance*surface.xyz));
    result.write(float4(color,1.f),p);
}

)MSL"
