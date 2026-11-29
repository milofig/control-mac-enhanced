#import <Foundation/Foundation.h>
#include <atomic>
#include <cstdint>
#include <dlfcn.h>

namespace {
using Callback=void (*)(void *);
struct StateAction {
    uint32_t action,state;
    void *receiver;
    Callback callback;
    ptrdiff_t adjustment;
};
static_assert(sizeof(StateAction)==32);

// The two comparisons in the pinned Game use the component's raise interval
// and the per-player multiplier for the stock hover interval.
Callback stockRaise,stockHover;
std::atomic<int> raisePercent{100},hoverPercent{100};
bool trace;
std::atomic<int> reportedRaise{0},reportedHover{0};

void withScaledLimit(void *ability,size_t offset,int percent,Callback stock) {
    if(percent==100){stock(ability);return;}
    auto &limit=*reinterpret_cast<float *>(static_cast<char *>(ability)+offset);
    const float previous=limit;
    const float scaled=previous*(percent/100.f);
    if(trace){
        auto &reported=offset==0x274?reportedRaise:reportedHover;
        if(reported.exchange(percent)!=percent)
            fprintf(stderr,"[Control Cheats] App Store Levitate %s %.3f -> %.3f\n",
                    offset==0x274?"raise":"hover",previous,scaled);
    }
    limit=scaled;
    stock(ability);
    if(limit==scaled)limit=previous;
}
void updateRaise(void *ability){withScaledLimit(ability,0x274,raisePercent.load(),stockRaise);}
void updateHover(void *ability){withScaledLimit(ability,0x278,hoverPercent.load(),stockHover);}
}

void storeSetLevitateLimits(int height,int duration) {
    raisePercent.store(height>=100 && height<=200 ? height : 100);
    hoverPercent.store(duration>=100 && duration<=200 ? duration : 100);
}

bool storePrepareLevitate(uintptr_t game,void *player) {
    static auto findType=reinterpret_cast<unsigned (*)(const char *)>(
        dlsym(RTLD_DEFAULT,"_ZN1r12ClassFactory9getTypeIDEPKc"));
    static auto component=reinterpret_cast<void *(*)(void *,unsigned)>(
        dlsym(RTLD_DEFAULT,"_ZNK1r15GameObjectState20getComponentByTypeIdEj"));
    static auto type=findType?findType("AbilityLevitateComponentState"):0;
    if(!component || !type)return false;
    auto ability=static_cast<char *>(component(player,type));
    if(!ability)return false;

    // Verify both delegates and their receiver before changing either entry.
    // The game creates a fresh array when it rebuilds this state machine.
    auto machine=ability+0x190;
    auto rows=*reinterpret_cast<StateAction **>(machine+0x60);
    auto count=*reinterpret_cast<unsigned *>(machine+0x68);
    if(!rows || count>256)return false;
    auto expectedRaise=reinterpret_cast<Callback>(game+0xbb1e4);
    auto expectedHover=reinterpret_cast<Callback>(game+0xbb3e8);
    StateAction *raising=nullptr,*hovering=nullptr;
    for(unsigned i=0;i<count;++i){
        auto &row=rows[i];
        if(row.receiver!=ability || row.adjustment)continue;
        if(row.callback==updateRaise || row.callback==updateHover)return true;
        if(row.callback==expectedRaise){
            if(raising)return false;
            raising=&row;
        }
        if(row.callback==expectedHover){
            if(hovering)return false;
            hovering=&row;
        }
    }
    if(!raising || !hovering)return false;
    if(!stockRaise){
        stockRaise=expectedRaise;
        stockHover=expectedHover;
        trace=getenv("CONTROL_DEVICE_QA")!=nullptr;
    }
    __atomic_store_n(&raising->callback,updateRaise,__ATOMIC_RELEASE);
    __atomic_store_n(&hovering->callback,updateHover,__ATOMIC_RELEASE);
    if(trace)fprintf(stderr,"[Control Cheats] App Store Levitate delegates installed\n");
    return true;
}
