#import <Foundation/Foundation.h>
#include "cheat_inventory.hpp"
#include "cheat_preferences.hpp"
#include <atomic>
#include <cstring>
#include <dlfcn.h>

// These Northlight exports are shared by both Mac storefronts.
extern "C" {
extern void *globalIdMap asm("__ZN1r11GlobalIDMap12sm_pInstanceE");
extern void *gameObjectManagers[] asm("__ZN1r17GameObjectManager12sm_instancesE");
void *lookupEntity(void *, const uint64_t *) asm("__ZNK1r11GlobalIDMap10getPointerERKNS_8GlobalIDE");
void *component(void *, unsigned) asm("__ZNK1r15GameObjectState20getComponentByTypeIdEj");
void *spawnerForRole(int) asm("__ZN8coregame20DynamicEntitySpawner11getInstanceEN3net11NetworkRoleE");
}

namespace {
const uint8_t *game;
std::atomic<unsigned> requested, earned, applied;
std::atomic<bool> ready;
unsigned failed;
uint64_t playerId;
uint64_t &lastOwnedWeapon() { return *reinterpret_cast<uint64_t *>(const_cast<uint8_t *>(game)+0xeb0658); }
unsigned countdown;

template<class T> T field(const void *base,size_t offset) {
    T value;
    memcpy(&value,static_cast<const uint8_t *>(base)+offset,sizeof(value));
    return value;
}
template<class Fn> Fn function(size_t offset) { return reinterpret_cast<Fn>(reinterpret_cast<uintptr_t>(game)+offset); }
uint64_t *slots() { return reinterpret_cast<uint64_t *>(const_cast<uint8_t *>(game)+0xeb05d0); }

void *entity(uint64_t id) {
    void *map = globalIdMap;
    if (!map || !id) return nullptr;
    void *content = lookupEntity(map,&id);
    if (!content) return nullptr;
    uint32_t handle = field<uint32_t>(content,0x20);
    if (!handle) return nullptr;
    void *manager = gameObjectManagers[handle>>31];
    unsigned index = handle & 0x1ffff;
    if (!manager || field<uint32_t>(manager,0x100310+4*index) != ((handle>>17)&0x3fff)) return nullptr;
    return field<void *>(manager,0x310+8*index);
}

// Northlight returns its GlobalID wrapper indirectly in x8.
struct EngineItemId { uint64_t value; ~EngineItemId() {} };
struct ArchetypePointer { uint64_t id, cached; uint32_t generation, lock; };
using Spawn = void *(*)(void *,ArchetypePointer *,const uint64_t *,void *);
using Despawn = void (*)(void *,void *);
Spawn spawn;
Despawn despawn;

void tick(void *status) {
    unsigned wanted = requested.load(std::memory_order_acquire);
    if (countdown) { --countdown; return; }
    countdown=24;
    void *player = field<void *>(status,0x20);
    if (!player) return;
    const uint64_t id=field<uint64_t>(player,0x10);
    if (playerId!=id) {
        memset(slots(),0,16*sizeof(uint64_t)); lastOwnedWeapon()=0; playerId=id; failed=0;
        ready.store(false); applied.store(0); earned.store(0);
    }
    void *inventory=component(player,function<unsigned (*)()>(0x4e5094)());
    if (!inventory) return;
    unsigned natural=0, borrowed=0;
    uint64_t equipped=field<uint64_t>(inventory,0x290);
    for (bool weapons : {false,true}) {
        unsigned count=field<unsigned>(inventory,weapons ? 0x40 : 0x50);
        auto entries=field<const uint64_t *>(inventory,weapons ? 0x38 : 0x48);
        if (count>4096 || (count && !entries)) return;
        for (unsigned j=0;j<count;j++) {
            uint64_t instance=entries[2*j];
            void *object=entity(instance);
            if (!object) continue;
            uint64_t type=field<uint64_t>(object,0x78);
            for (size_t i=0;i<control::cheatItemCount();i++) {
                if (control::weaponForm(i)!=weapons || !control::matchesItemArchetype(i,type)) continue;
                if (slots()[i]==instance) borrowed |= 1u<<i;
                else {
                    natural |= 1u<<i;
                    if (weapons && instance==equipped) lastOwnedWeapon()=instance;
                }
            }
        }
    }
    earned.store(natural);
    if (!ready.exchange(true)) NSLog(@"[Control Cheats] live inventory %u items, earned mask %x",field<unsigned>(inventory,0x50),natural);
    auto role=(id>>62)==3 ? 2 : ((id>>62)==2 ? 1 : 0);
    void *spawner=spawnerForRole(role);
    if (!spawner) return;
    failed &= wanted;
    for (size_t i=0;i<control::cheatItemCount();i++) {
        unsigned bit=1u<<i;
        uint64_t &slot=slots()[i];
        if (slot && !(borrowed&bit)) slot=0;
        bool enable=(wanted&bit) && !(natural&bit);
        if (enable && !slot && !(failed&bit)) {
            ArchetypePointer archetype{control::cheatItemArchetype(i),0,0,0};
            uint64_t empty=0;
            alignas(16) uint8_t emptyCallback[32]={};
            void *object=spawn(spawner,&archetype,&empty,emptyCallback);
            if (!object) { failed|=bit; continue; }
            if (control::weaponForm(i)) {
                void *loot=component(object,function<unsigned (*)()>(0x69582c)());
                if (!loot) { despawn(spawner,object); failed|=bit; continue; }
                uint64_t lootType=control::weaponLootType(i);
                memcpy(static_cast<uint8_t *>(loot)+0x38,&lootType,sizeof(lootType));
            }
            slot=field<uint64_t>(object,0x10);
            auto grant=function<int (*)(void *,unsigned,const uint64_t *,const uint64_t *)>(0x4f7198);
            auto canStore=function<int (*)(void *,const uint64_t *,unsigned)>(0x4f7e44);
            auto storeItem=function<EngineItemId (*)(void *,const uint64_t *)>(0x4f82e8);
            auto drop=function<int (*)(void *,const uint64_t *,unsigned)>(0x4f8768);
            uint64_t stored=canStore(inventory,&slot,1) ? storeItem(inventory,&slot).value : 0;
            if (stored==slot && stored && (control::weaponForm(i) || grant(inventory,1,&slot,&id))) borrowed|=bit;
            else {
                if (stored==slot && stored) drop(inventory,&slot,1);
                if (void *remaining=entity(slot)) despawn(spawner,remaining);
                slot=0; failed|=bit;
            }
            NSLog(@"[Control Cheats] grant %s accepted %d",control::cheatItemKey(i),!!(borrowed&bit));
        } else if (!enable && slot) {
            auto remove=function<void (*)(void *,const uint64_t *)>(0x4f8c34);
            uint64_t instance=slot;
            if (control::weaponForm(i) && equipped==instance && lastOwnedWeapon() && entity(lastOwnedWeapon()))
                function<int (*)(void *,const uint64_t *)>(0x4f55d0)(inventory,&lastOwnedWeapon());
            remove(inventory,&instance);
            function<int (*)(void *,const uint64_t *,unsigned)>(0x4f8768)(inventory,&instance,1);
            if (void *object=entity(instance)) despawn(spawner,object);
            slot=0; borrowed &= ~bit;
            NSLog(@"[Control Cheats] removed temporary %s",control::cheatItemKey(i));
        }
    }
    applied.store(borrowed);
}
}

bool controlSteamLoansAvailable() { return game != nullptr; }

extern "C" void controlInstallAbilities(const uint8_t *base) {
    if (memcmp(base+0xdbf080,"\x88\x02\x40\xf9",4) ||
        memcmp(base+0xdbf0d0,"\xe0\x03\x13\xaa",4)) return;
    void *core=dlopen("@rpath/coregame.dylib",RTLD_LAZY|RTLD_FIRST);
    if (!core) return;
    spawn=reinterpret_cast<Spawn>(dlsym(core,"_ZN8coregame20DynamicEntitySpawner13spawnInternalEN1r15GlobalIDPointerIN7content15EntityArchetypeEEERKNS1_8GlobalIDENSt3__18functionIFvS5_PNS_11EntityStateEEEE"));
    despawn=reinterpret_cast<Despawn>(dlsym(core,"_ZN8coregame20DynamicEntitySpawner7despawnEPNS_11EntityStateE"));
    if (!spawn || !despawn) return;
    game=base;
    auto callback=reinterpret_cast<void (**)(void *)>(const_cast<uint8_t *>(base)+0xeb0650);
    *callback=tick;
}

void controlLoadAbilityPreferences(NSString *owner) {
    NSSet *items=controlRequestedCheats(owner);
    unsigned mask=0;
    for (size_t i=0;i<control::cheatItemCount();++i)
        if ([items containsObject:@(control::cheatItemKey(i))]) mask|=1u<<i;
    requested.store(mask);
}

NSDictionary *controlLiveAbilities() {
    if (!game) return @{};
    bool known = ready.load();
    NSMutableDictionary *items=[NSMutableDictionary dictionary];
    for (size_t i=0;i<control::cheatItemCount();++i) {
        unsigned bit=1u<<i;
        items[@(control::cheatItemKey(i))]=@{@"earned":known ? (id)@((earned.load()&bit)!=0) : NSNull.null,
            @"override":@((requested.load()&bit)!=0),@"applied":@((applied.load()&bit)!=0)};
    }
    return items;
}

bool controlRequestAbility(NSString *owner,NSString *key,bool enabled) {
    for (size_t i=0;i<control::cheatItemCount();++i) {
        if (![key isEqual:@(control::cheatItemKey(i))]) continue;
        unsigned bit=1u<<i;
        if (!game || (ready.load() && (earned.load()&bit)) || !controlSetRequestedCheat(owner,key,enabled)) return false;
        if (enabled) requested.fetch_or(bit); else requested.fetch_and(~bit);
        return true;
    }
    return false;
}

void controlSuspendAbilities(){ requested.store(0); }
