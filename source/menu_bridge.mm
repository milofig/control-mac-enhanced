#import <Foundation/Foundation.h>
#ifdef CONTROL_STORE_BUILD
#import <AppKit/AppKit.h>
#endif
#import <MetalFX/MetalFX.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <unistd.h>
#include <poll.h>
#include <string>
#include <cstdlib>
bool showFPS();
void setShowFPS(bool);
bool frameGenerationEnabled();
NSString *generationStatus();
void configureGeneration(bool);
void setReflectionPasses(int);
void presetReflectionPasses(int);
bool matchesPresetReflectionPasses(int);
int reflectionPasses();
void reflectionUpscaling(bool);

int menuFrameRate();
NSString *panelInfo();
void chooseFullscreenOutput(NSString *);
bool requestFullHeight();
bool fullHeightPending();
void cancelFullHeight();
bool menuSetRate(int);
int displayMaximumRate();
bool rememberDisplayRate(bool);
bool remembersDisplayRate();
void menuSync(bool);
NSString *controlCheatStateJSON();
bool controlSetAbilityPreference(NSString *,bool);
bool controlSetRestrictedAreas(bool);
bool controlSetFlightScale(NSString *,int);
bool initializeMacCheats();
bool macCheatsEnabled();
bool setMacCheatsEnabled(bool);
struct GraphicsPreset {
    const char *name;
    bool enhancedReflections;
    bool depthOfField;
    int fineGrainStrength;
    int stockReflectionPasses;
};
static constexpr GraphicsPreset graphicsPresets[]={
    {"ultralow",false,false,0,0},
    {"low",false,false,0,0},
    {"medium",true,true,0,0},
    {"high",true,true,20,0},
    {"ultra",true,true,20,0},
    {"rt",false,true,20,0},
    {"rtultra",false,true,20,0},
};
static void serveMenu(int client,const std::string& capability){
    timeval timeout={1,0};setsockopt(client,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
    int ignorePipe=1;setsockopt(client,SOL_SOCKET,SO_NOSIGPIPE,&ignorePipe,sizeof(ignorePipe));
    std::string request;char bytes[1024];
    while(request.size()<8192 && request.find("\r\n\r\n")==std::string::npos){
        auto n=recv(client,bytes,sizeof(bytes),0);if(n<=0)return;request.append(bytes,n);
    }
    auto lineEnd=request.find("\r\n");if(lineEnd==std::string::npos)return;
    auto line=request.substr(0,lineEnd);auto space=line.rfind(" HTTP/");if(space==std::string::npos)return;
    auto route=line.substr(0,space);
#ifdef CONTROL_STORE_BUILD
    if(route=="POST /"+capability+"/startup/title"){
        __block bool accepted=false;
        dispatch_sync(dispatch_get_main_queue(),^{
            static bool advanced=false;
            if(advanced){accepted=true;return;}
            if(!NSApp.active || ![NSApp.keyWindow isKindOfClass:NSClassFromString(@"Window")] ||
               NSApp.modalWindow || NSApp.keyWindow.attachedSheet)return;
            // The stock splash consumes Return to open the main menu.
            auto sendKey=^(NSEventType type){
                NSEvent *event=[NSEvent keyEventWithType:type location:NSZeroPoint modifierFlags:0
                    timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:NSApp.keyWindow.windowNumber
                    context:nil characters:@"\r" charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36];
                [NSApp postEvent:event atStart:NO];
            };
            sendKey(NSEventTypeKeyDown);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,120*NSEC_PER_MSEC),dispatch_get_main_queue(),^{
                sendKey(NSEventTypeKeyUp);
            });
            NSLog(@"[ControlMetalFX] advanced startup title");
            accepted=advanced=true;
        });
        const char *response=accepted?"HTTP/1.1 200 OK\r\n":"HTTP/1.1 503 Busy\r\n";
        std::string message=std::string(response)+"Access-Control-Allow-Origin: *\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        send(client,message.data(),message.size(),0);
        return;
    }
#endif
    const bool hud=route=="POST /"+capability+"/gameplay/on" || route=="POST /"+capability+"/gameplay/off";
    const bool scene=route=="POST /"+capability+"/scene/on" || route=="POST /"+capability+"/scene/off";
    const bool title=route=="POST /"+capability+"/scene/menu";
    if(hud || scene || title){
        extern void reportStoreHud(bool);
        extern void reportStoreScene(bool);
        const bool on=route.back()=='n';
        extern void setGrainScene(bool);
        if(scene || title){setGrainScene(on && !title);reportStoreScene(on || title);}
#ifdef CONTROL_STORE_BUILD
        else reportStoreHud(on);
#endif
        static const char reply[]="HTTP/1.1 200 OK\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        send(client,reply,sizeof(reply)-1,0);
        return;
    }
#ifdef CONTROL_STORE_BUILD
    const std::string stockPrefix="POST /"+capability+"/stockRate/";
    if(route=="GET /"+capability+"/stockRate" || route.rfind(stockPrefix,0)==0){
        NSString *path=NSProcessInfo.processInfo.environment[@"CONTROL_STORE_RATE_RECORD"];
        bool ok=path!=nil;
        if(ok && route.rfind(stockPrefix,0)==0){
            auto digits=route.substr(stockPrefix.size());
            ok=!digits.empty() && digits.size()<=4 && digits.find_first_not_of("0123456789")==std::string::npos;
            if(ok)ok=[[NSString stringWithUTF8String:digits.c_str()] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        NSString *value=ok ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
        std::string body=value ? std::to_string(value.intValue) : "null";
        std::string reply=std::string(ok?"HTTP/1.1 200 OK":"HTTP/1.1 400 Bad Request")+
            "\r\nAccess-Control-Allow-Origin: *\r\nContent-Type: application/json\r\nContent-Length: "+
            std::to_string(body.size())+"\r\nConnection: close\r\n\r\n"+body;
        send(client,reply.data(),reply.size(),0);
        return;
    }
#endif
    initializeMacCheats();
    auto device=MTLCreateSystemDefaultDevice();
    bool fgSupported=[MTLFXFrameInterpolatorDescriptor supportsDevice:device];
    bool match=route=="GET /"+capability+"/state";

    const std::string outputPrefix="POST /"+capability+"/output/";
    if(route.rfind(outputPrefix,0)==0){
        auto choice=route.substr(outputPrefix.size());
        auto x=choice.find('x');
        bool valid=choice=="native";
        if(x!=std::string::npos && x>=1 && x<=5 && choice.size()>x+1 && choice.size()-x-1<=5){
            auto w=choice.substr(0,x), h=choice.substr(x+1);
            valid=w.find_first_not_of("0123456789")==std::string::npos &&
                h.find_first_not_of("0123456789")==std::string::npos && std::stoi(w)>0 && std::stoi(h)>0;
        }
        if(valid){chooseFullscreenOutput([NSString stringWithUTF8String:choice.c_str()]);match=true;}
    }
    const std::string prefix="POST /"+capability+"/rate/";
    if(route.rfind(prefix,0)==0){
        auto digits=route.substr(prefix.size());
        if(!digits.empty() && digits.size()<=6 && digits.find_first_not_of("0123456789")==std::string::npos){
            match=menuSetRate(std::stoi(digits));
        }
    }
    extern unsigned grainFrameCount();
    extern bool enhancedGlobalSupported(),enhancedGlobalEnabled();
    extern void setEnhancedGlobal(bool);
    extern int grainStrength(),grainSize();
    extern bool grainEnabled(),depthOfFieldEnabled(),depthOfFieldSupported();
    extern void setDepthOfField(bool);
    extern void setGrainStrength(int),setGrainSize(int),setGrainEnabled(bool);
    const auto presetPrefix="POST /"+capability+"/graphicsPreset/";
    NSUserDefaults *preferences=NSUserDefaults.standardUserDefaults;
    NSString *tierKey=@"ControlEnhancedPreset";
    if(route==presetPrefix+"custom"){[preferences removeObjectForKey:tierKey];match=true;}
    for(const auto& preset:graphicsPresets){
        if(route!=presetPrefix+preset.name)continue;
        if(enhancedGlobalSupported())setEnhancedGlobal(preset.enhancedReflections);
        if(depthOfFieldSupported())setDepthOfField(preset.depthOfField);
        setGrainStrength(20);
        if(preset.fineGrainStrength)setGrainSize(1);
        setGrainEnabled(preset.fineGrainStrength>0);
        presetReflectionPasses(preset.stockReflectionPasses);
        [preferences setInteger:1+(&preset-graphicsPresets) forKey:tierKey];
        match=true;
        break;
    }
    for (const std::string setting:{"grainStrength","grainSize"}){
        auto prefix="POST /"+capability+"/"+setting+"/";
        if(route.rfind(prefix,0)!=0)continue;
        auto digits=route.substr(prefix.size());
        if(digits.empty() || digits.size()>3 || digits.find_first_not_of("0123456789")!=std::string::npos)continue;
        int value=std::stoi(digits);
        if(value<1 || value>(setting=="grainSize"?3:100))continue;
        if(setting=="grainSize")setGrainSize(value);else setGrainStrength(value);
        match=true;
    }
    for(int count:{0,1,2,4}){
        if(route=="POST /"+capability+"/smoothing/"+std::to_string(count)){setReflectionPasses(count);match=true;}
    }
    for(bool on:{false,true}){
        std::string suffix=on?"/on":"/off";
        if(route=="POST /"+capability+"/upscaling"+suffix){reflectionUpscaling(on);match=true;}
        if(route=="POST /"+capability+"/depthOfField"+suffix && depthOfFieldSupported()){setDepthOfField(on);match=true;}
        if(route=="POST /"+capability+"/enhancedGlobal"+suffix){setEnhancedGlobal(on);match=true;}
        if(route=="POST /"+capability+"/grain"+suffix){setGrainEnabled(on);match=true;}
        if(route=="POST /"+capability+"/fps"+suffix){setShowFPS(on);match=true;}
        if(route=="POST /"+capability+"/rememberRate"+suffix)match=rememberDisplayRate(on);
        if(route=="POST /"+capability+"/sync"+suffix){menuSync(on);match=true;}

        if(fgSupported && route=="POST /"+capability+"/fg"+suffix){
            configureGeneration(on);[NSUserDefaults.standardUserDefaults setBool:on forKey:@"ControlMetalFXFrameGeneration"];match=true;
        }
    }
    if(route=="POST /"+capability+"/height/on")match=requestFullHeight();
    if(route=="POST /"+capability+"/height/off"){cancelFullHeight();match=true;}
    bool cheats = route == "GET /"+capability+"/cheats/state";
    if(route=="POST /"+capability+"/cheats/enabled/on")match=setMacCheatsEnabled(true);
    if(route=="POST /"+capability+"/cheats/enabled/off")match=setMacCheatsEnabled(false);
    if(macCheatsEnabled()){
    for (NSString *ability in @[@"melee",@"launch",@"evade",@"shield",@"seize",@"levitate",@"ground_slam",@"grip",@"shatter",@"spin",@"pierce",@"charge",@"surge"]) {
        std::string path = "POST /"+capability+"/cheats/"+ability.UTF8String;
        if (route == path+"/on" || route == path+"/off") {
            match = controlSetAbilityPreference(ability,route == path+"/on");
        }
    }
    if (route == "POST /"+capability+"/cheats/restricted_areas/on") match = controlSetRestrictedAreas(true);
    if (route == "POST /"+capability+"/cheats/restricted_areas/off") match = controlSetRestrictedAreas(false);
    for (NSString *axis in @[@"height", @"duration"]) {
        std::string prefix = "POST /"+capability+"/cheats/flight/"+axis.UTF8String+"/";
        if (route.rfind(prefix,0) != 0) continue;
        auto digits = route.substr(prefix.size());
        if (digits.size() == 3 && digits.find_first_not_of("0123456789") == std::string::npos)
            match = controlSetFlightScale(axis,std::stoi(digits));
    }
    }
    if(!match && !cheats)return;
    unsigned presetMask=0;
    for(unsigned index=0;index<sizeof(graphicsPresets)/sizeof(*graphicsPresets);++index){
        const auto& preset=graphicsPresets[index];
        if((!enhancedGlobalSupported() || enhancedGlobalEnabled()==preset.enhancedReflections) &&
           (!depthOfFieldSupported() || depthOfFieldEnabled()==preset.depthOfField) &&
           grainEnabled()==(preset.fineGrainStrength>0) &&
           (!grainEnabled() || (grainSize()==1 && grainStrength()==preset.fineGrainStrength)) &&
           matchesPresetReflectionPasses(preset.stockReflectionPasses))
            presetMask|=1u<<index;
    }
    NSString *json=[NSString stringWithFormat:@"{\"selectedTier\":%ld,\"graphicsPresetMask\":%u,\"enhancedGlobal\":%d,\"enhancedGlobalSupported\":%d,\"depthOfFieldSupported\":%d,\"depthOfField\":%d,\"grainFrames\":%u,\"grainSupported\":true,\"grain\":%d,\"grainStrength\":%d,\"grainSize\":%d,\"fpsSupported\":true,\"fps\":%d,\"heightPending\":%d,\"panel\":%@,\"rate\":%d,\"maxRate\":%d,\"rememberRate\":%d,\"smoothing\":%d,\"fg\":%d,\"fgSupported\":%d,\"fgStatus\":\"%@\"}",(long)[preferences integerForKey:tierKey],presetMask,enhancedGlobalEnabled(),enhancedGlobalSupported(),depthOfFieldSupported(),depthOfFieldEnabled(),grainFrameCount(),grainEnabled(),grainStrength(),grainSize(),showFPS(),fullHeightPending(),panelInfo(),menuFrameRate(),displayMaximumRate(),remembersDisplayRate(),reflectionPasses(),frameGenerationEnabled(),fgSupported,generationStatus()];
    if(cheats || route.rfind("POST /"+capability+"/cheats/",0)==0) json=controlCheatStateJSON();
    if(route.rfind("POST",0)==0)NSLog(@"[ControlMetalFX] in-game menu %@",json);
    std::string body=json.UTF8String;
    std::string response="HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\nContent-Length: "+std::to_string(body.size())+"\r\n\r\n"+body;
    size_t written=0;while(written<response.size()){auto n=send(client,response.data()+written,response.size()-written,0);if(n<=0)break;written+=n;}
}
void startMenuBridge(){
    const char *fd=getenv("CONTROL_METALFX_MENU_FD"), *token=getenv("CONTROL_METALFX_MENU_TOKEN");
    int server=-1;
    std::string capability;
    if(fd && token && strlen(token)==48){
        server=atoi(fd);
        capability=token;
    }else{
        NSURL *settings=[NSBundle.mainBundle URLForResource:@"ControlMetalFXMenu" withExtension:@"plist"];
        if(!settings)return;
        NSDictionary *config=[NSDictionary dictionaryWithContentsOfURL:settings];
        NSString *key=config[@"token"];
        NSInteger port=[config[@"port"] integerValue];
        if(![key isKindOfClass:NSString.class] || key.length!=48 || port<1024 || port>65535)return;
        sockaddr_in local{};
        local.sin_len=sizeof(local);local.sin_family=AF_INET;
        local.sin_addr.s_addr=htonl(INADDR_LOOPBACK);local.sin_port=htons(port);
        server=socket(AF_INET,SOCK_STREAM,0);
        if(server<0)return;
        int reuseAddress=1;
        setsockopt(server,SOL_SOCKET,SO_REUSEADDR,&reuseAddress,sizeof(reuseAddress));
        if(bind(server,(sockaddr*)&local,sizeof(local)) || listen(server,8)){
            NSLog(@"[ControlMetalFX] Settings channel unavailable on port %ld",(long)port);
            close(server);return;
        }
        capability=key.UTF8String;
    }
    sockaddr_in addr{};socklen_t size=sizeof(addr);
    if(server<3 || getsockname(server,(sockaddr*)&addr,&size) || addr.sin_family!=AF_INET || addr.sin_addr.s_addr!=htonl(INADDR_LOOPBACK))return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        bool initialized=false;
        for(;;){
            if(!initialized){
                @autoreleasepool { initialized=initializeMacCheats(); }
                if(!initialized){pollfd socketReady{server,POLLIN,0};if(poll(&socketReady,1,1000)<=0)continue;}
            }
            int client=accept(server,nullptr,nullptr);if(client<0){if(errno==EINTR)continue;break;}
            @autoreleasepool{serveMenu(client,capability);}close(client);}
    });
}
