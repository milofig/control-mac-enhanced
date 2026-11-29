#import <Metal/Metal.h>

// Remove covered pixels from the interpolation input, then restore the current HUD.
NSArray<id<MTLComputePipelineState>> *makeHudPipelines(id<MTLDevice> device) {
    NSString *source = @R"metal(
#include <metal_stdlib>
using namespace metal;
float coverageAt(texture2d<float, access::read> hud, uint2 p) {
    float4 v=hud.read(p);
    return max(max(v.r,v.g),max(v.b,v.a));
}
// Only the interpolation input needs an estimate of the obscured scene. The
// original rendered image provides the exact text when resolving the output.
kernel void excludeHUD(texture2d<float, access::read> hud [[texture(0)]],
                       texture2d<float, access::read> real [[texture(1)]],
                       texture2d<float, access::write> scene [[texture(2)]],
                       uint2 p [[thread_position_in_grid]]) {
    if(p.x>=real.get_width() || p.y>=real.get_height())return;
    float4 color=real.read(p);
    if(coverageAt(hud,p)>0){
        const int2 directions[8]={int2(-1,0),int2(1,0),int2(0,-1),int2(0,1),
                                  int2(-1,-1),int2(1,1),int2(-1,1),int2(1,-1)};
        int2 limit=int2(real.get_width()-1,real.get_height()-1);
        for(int r=1;r<=64;r*=2){
            float4 sum=0;int count=0;
            for(int i=0;i<8;i++){
                uint2 q=uint2(clamp(int2(p)+directions[i]*r,int2(0),limit));
                if(coverageAt(hud,q)==0){sum+=real.read(q);count++;}
            }
            if(count){color=sum/float(count);break;}
        }
    }
    scene.write(color,p);
}
kernel void resolveHUD(texture2d<float, access::read> hud [[texture(0)]],
                       texture2d<float, access::read> real [[texture(1)]],
                       texture2d<float, access::read_write> generated [[texture(2)]],
                       texture2d<float, access::read_write> coverage [[texture(3)]],
                       constant bool &reset [[buffer(0)]],
                       uint2 p [[thread_position_in_grid]]) {
    if (p.x >= real.get_width() || p.y >= real.get_height()) return;
    float4 glyph = hud.read(p);
    float alpha = max(max(glyph.r,glyph.g),max(glyph.b,glyph.a));
    float previous = reset ? 0.0f : coverage.read(p).r;
    if (max(alpha, previous) > 0.003f)
        generated.write(real.read(p), p);
    coverage.write(float4(alpha), p);
}
)metal";
    NSError *error = nil;
    id<MTLLibrary> lib = [device newLibraryWithSource:source options:nil error:&error];
    id<MTLComputePipelineState> exclude = lib ? [device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"excludeHUD"] error:&error] : nil;
    id<MTLComputePipelineState> pipeline = lib ? [device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"resolveHUD"] error:&error] : nil;
    if (!pipeline) NSLog(@"[ControlMetalFX] HUD resolve unavailable: %@", error);
    return exclude && pipeline ? @[exclude,pipeline] : nil;
}
