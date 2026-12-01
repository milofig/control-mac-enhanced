#import <Foundation/Foundation.h>
#include <atomic>
#include <cstdint>
#include <dlfcn.h>

namespace {
using FlowUpdate=void (*)(void *);
FlowUpdate stockUpdate;
std::atomic<bool> available{false}, enabled{false};
std::atomic<uint64_t> observed{0};
bool trace;

// The stock update publishes the effective mode and applies the separate
// forced-holster flag. Preserve the underlying movement and script requests.
void updatePlayerStatus(void *pin) {
    auto status=*reinterpret_cast<char **>(static_cast<char *>(pin)+8);
    // Match the native update's early exit for the replicated client state.
    constexpr int64_t firstLocalId=-(int64_t(1)<<62);
    if(!status || *reinterpret_cast<int64_t *>(status+0x10)<firstLocalId){
        stockUpdate(pin);
        return;
    }
    auto base=*reinterpret_cast<const int *>(status+0x2c4);
    auto &scripted=*reinterpret_cast<int *>(status+0x2c8);
    auto forced=static_cast<unsigned char>(status[0x2f3]);
    const int script=scripted;
    const bool active=enabled.load(std::memory_order_relaxed) && !forced;
    const bool lift=active && (script==2 || (script==-1 && base==2));
    // The base mode drives native locomotion transitions. Use the separate
    // scripted-mode input to publish combat availability while preserving it.
    if(lift)scripted=1;
    stockUpdate(pin);
    if(lift && scripted==1)scripted=script;
    if(trace){
        auto effective=*reinterpret_cast<int *>(status+0x29c);
        uint64_t sample=(uint64_t(uint8_t(base))<<24) | (uint64_t(uint8_t(script))<<16) |
            (uint64_t(uint8_t(effective))<<8) | (uint64_t(forced)<<1) | active;
        if(observed.exchange(sample)!=sample)
            fprintf(stderr,"[Control Cheats] App Store area base=%d scripted=%d effective=%d forced=%u override=%d\n",
                    base,script,effective,forced,active);
    }
}
}

void installStoreAreas(uintptr_t game) {
    if(available.load())return;
    // Game UUID is checked by the App Store simulation bootstrap. Only replace
    // the unique m_update registration with the expected stock callback.
    auto getPins=reinterpret_cast<char *(*)()>(dlsym(RTLD_DEFAULT,"_ZN1r16FlowNodeTypeInfo7getPinsEv"));
    auto registry=getPins?getPins():nullptr;
    if(!registry)return;
    auto rows=*reinterpret_cast<char **>(registry);
    auto count=*reinterpret_cast<unsigned *>(registry+8);
    if(!rows || count>65536)return;
    void **match=nullptr;
    for(unsigned i=0;i<count;++i){
        auto entry=rows+i*0x120;
        auto callback=reinterpret_cast<void **>(entry+0x68);
        if(reinterpret_cast<uintptr_t>(*callback)!=game+0x883458 || *reinterpret_cast<uintptr_t *>(entry+0x70))continue;
        if(match)return;
        match=callback;
    }
    if(!match)return;
    trace=getenv("CONTROL_DEVICE_QA")!=nullptr;
    stockUpdate=reinterpret_cast<FlowUpdate>(*match);
    __atomic_store_n(match,reinterpret_cast<void *>(updatePlayerStatus),__ATOMIC_RELEASE);
    available.store(true);
    if(trace)fprintf(stderr,"[Control Cheats] App Store area callback installed\n");
}

void storeSetAreaOverride(bool on){enabled.store(on);}
bool storeAreasAvailable(){return available.load();}
