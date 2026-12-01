#import <Foundation/Foundation.h>
#import <GameSave/GameSave.h>
#import <objc/runtime.h>
#include <mach-o/dyld.h>
#include <uuid/uuid.h>
#include <dlfcn.h>
#include <array>
#include <atomic>
#include <algorithm>
#include <cstring>
#include <mutex>
#include <vector>
#include "cheat_inventory.hpp"
#include "cheat_preferences.hpp"

void installStoreAreas(uintptr_t);
void storeSetAreaOverride(bool);
void storeSetLevitateLimits(int,int);
bool storePrepareLevitate(uintptr_t,void *);

namespace {
constexpr auto StoreOwner=@"app-store";
constexpr uint64_t inventoryKey=0xc9f86520c729daa7ULL;
constexpr size_t maxItems=16;
constexpr unsigned maxRows=4096;
constexpr uint32_t gameplayMode=0x0d408436;
constexpr uint32_t pauseMenuMode=0x5016016d;

struct Row { uint64_t item, parent; };
struct Rows { const Row *data; uint32_t count, capacity; };
struct WeaponSlot { Row row{}; unsigned index=0; };
struct ArchetypePointer { uint64_t id, cached; uint32_t generation, lock; };
struct EngineItemId { uint64_t value; ~EngineItemId() {} };

template<class T> T &field(void *base, size_t offset) {
    return *reinterpret_cast<T *>(static_cast<char *>(base)+offset);
}
template<class T> T symbol(const char *name) {
    return reinterpret_cast<T>(dlsym(RTLD_DEFAULT,name));
}
uintptr_t game;
template<class T> T method(size_t offset){return reinterpret_cast<T>(game+offset);}

using Update=void (*)(void *,float);
using Serialize=void (*)(void *,void *);
using Spawn=void *(*)(void *,ArchetypePointer *,const uint64_t *,void *);
Update stockUpdate;
Serialize stockSerialize;
std::array<void *,12> serverTable;
std::array<void *,91> inventoryTable;
std::recursive_mutex inventoryLock;
std::array<uint64_t,maxItems> loans{};
uint64_t avatarId;
WeaponSlot previousWeapon;
std::atomic<unsigned> wanted{0}, earned{0}, applied{0};
std::atomic<bool> ready{false}, installed{false};
unsigned rejected;
void *inventoryOwner;
void *readySession;
unsigned frame;

bool valid(Rows rows) {
    return rows.count<=maxRows && rows.count<=(rows.capacity & 0x3fffffff) &&
        (!rows.count || rows.data);
}
void *findEntity(uint64_t instance) {
    static auto map=symbol<void **>("_ZN1r11GlobalIDMap12sm_pInstanceE");
    static auto lookup=symbol<void *(*)(void *,const uint64_t *)>("_ZNK1r11GlobalIDMap10getPointerERKNS_8GlobalIDE");
    static auto managers=symbol<void **>("_ZN1r17GameObjectManager12sm_instancesE");
    if(!instance || !map || !*map || !lookup || !managers)return nullptr;
    auto content=lookup(*map,&instance);
    if(!content)return nullptr;
    auto handle=field<uint32_t>(content,0x20);
    if(!handle)return nullptr;
    auto manager=managers[handle>>31];
    unsigned index=handle&0x1ffff;
    if(!manager || field<uint32_t>(manager,0x100310+4*index)!=((handle>>17)&0x3fff))return nullptr;
    auto entity=field<void *>(manager,0x310+8*index);
    return entity && field<uint64_t>(entity,0x10)==instance ? entity : nullptr;
}
void *playerInventory() {
    struct Entry { uint64_t key; void *component; };
    static auto roots=symbol<void **>("_ZN8coregame22PersistentStateManager12sm_instancesE");
    if(!roots || !roots[1])return nullptr;
    auto entries=field<Entry *>(roots[1],0x38);
    auto count=field<uint32_t>(roots[1],0x40);
    if(!entries || count>maxRows)return nullptr;
    for(unsigned i=0;i<count;++i)
        if(entries[i].key==inventoryKey)return entries[i].component;
    return nullptr;
}
bool isLoan(uint64_t id) {
    return id && std::find(loans.begin(),loans.end(),id)!=loans.end();
}
struct SavedProjection {
    Rows &bag,&active;
    uint64_t &primary,&secondary;
    const Rows oldBag,oldActive;
    const uint64_t oldPrimary,oldSecondary;
    ~SavedProjection(){bag=oldBag;active=oldActive;primary=oldPrimary;secondary=oldSecondary;}
};
void serializeInventory(void *inventory,void *stream) {
    std::lock_guard<std::recursive_mutex> guard(inventoryLock);
    if(inventory!=inventoryOwner || std::none_of(loans.begin(),loans.end(),[](auto id){return id!=0;})){
        stockSerialize(inventory,stream);
        return;
    }
    auto &bag=field<Rows>(inventory,0x38);
    auto &active=field<Rows>(inventory,0x48);
    auto &primary=field<uint64_t>(inventory,0x290);
    auto &secondary=field<uint64_t>(inventory,0x298);
    if(!valid(bag) || !valid(active)){
        // A corrupted engine vector is unusable even by the stock writer.
        // Do not write a checkpoint containing an unfiltered loan.
        std::terminate();
    }

    uint64_t previous=previousWeapon.row.item;
    if(isLoan(previous) || !findEntity(previous))previous=0;
    std::vector<Row> ownedBag,ownedActive;
    ownedBag.reserve(bag.count);
    ownedActive.reserve(active.count);
    bool previousInBag=false, previousActive=false;
    for(unsigned i=0;i<bag.count;++i){
        auto row=bag.data[i];
        if(isLoan(row.item))continue;
        if(row.item==previous)previousInBag=true;
        ownedBag.push_back(row);
    }
    if(!previousInBag)previous=0;
    for(unsigned i=0;i<active.count;++i){
        auto row=active.data[i];
        if(row.item==previous)previousActive=true;
    }
    for(unsigned i=0;i<active.count;++i){
        auto row=active.data[i];
        if(isLoan(row.item) || isLoan(row.parent)){
            if(previous && !previousActive && row.item==primary){
                ownedActive.push_back(previousWeapon.row);
                previousActive=true;
            }
            continue;
        }
        ownedActive.push_back(row);
    }
    SavedProjection restore{bag,active,primary,secondary,bag,active,primary,secondary};
    bag={ownedBag.data(),uint32_t(ownedBag.size()),0x40000000u|uint32_t(ownedBag.size())};
    active={ownedActive.data(),uint32_t(ownedActive.size()),0x40000000u|uint32_t(ownedActive.size())};
    if(isLoan(primary))primary=previous;
    if(isLoan(secondary))secondary=0;
    stockSerialize(inventory,stream);
    if(getenv("CONTROL_DEVICE_QA"))
        fprintf(stderr,"[Control Cheats] native checkpoint projected owned inventory only\n");
}
bool protectInventory(void *inventory) {
    auto address=reinterpret_cast<void ***>(inventory);
    if(*address==inventoryTable.data()+2)return true;
    auto table=reinterpret_cast<void **>(game+0xde67c8);
    if(*address!=table+2 || reinterpret_cast<uintptr_t>(table[88])!=game+0x4f3a98)return false;
    if(!stockSerialize){
        std::copy_n(table,inventoryTable.size(),inventoryTable.begin());
        stockSerialize=reinterpret_cast<Serialize>(table[88]);
        inventoryTable[88]=reinterpret_cast<void *>(serializeInventory);
    }
    __atomic_store_n(address,inventoryTable.data()+2,__ATOMIC_RELEASE);
    return true;
}

bool loanPresent(Rows rows,uint64_t id) {
    if(id) for(unsigned i=0;i<rows.count;++i)
        if(rows.data[i].item==id)return true;
    return false;
}
void recordOwnedWeapon(Rows active,uint64_t equipped) {
    if(!equipped || isLoan(equipped))return;
    for(unsigned i=0;i<active.count;++i){
        if(active.data[i].item!=equipped)continue;
        previousWeapon={active.data[i],i};
        return;
    }
}
unsigned readOwnership(Rows bag,Rows active) {
    unsigned owned=0;
    for(bool weapons:{false,true}){
        auto rows=weapons?bag:active;
        for(unsigned j=0;j<rows.count;++j){
            auto instance=rows.data[j].item;
            if(isLoan(instance))continue;
            auto entity=findEntity(instance);
            if(!entity)continue;
            auto type=field<uint64_t>(entity,0x78);
            for(size_t i=0;i<control::cheatItemCount();++i)
                if(control::weaponForm(i)==weapons && control::matchesItemArchetype(i,type))
                    owned|=1u<<i;
        }
    }
    return owned;
}
bool applyLoan(void *inventory,void *spawner,size_t index,uint64_t player) {
    static auto spawn=symbol<Spawn>("_ZN8coregame20DynamicEntitySpawner13spawnInternalEN1r15GlobalIDPointerIN7content15EntityArchetypeEEERKNS1_8GlobalIDENSt3__18functionIFvS5_PNS_11EntityStateEEEE");
    static auto despawn=symbol<void (*)(void *,void *)>("_ZN8coregame20DynamicEntitySpawner7despawnEPNS_11EntityStateE");
    if(!spawn || !despawn)return false;
    ArchetypePointer archetype{control::cheatItemArchetype(index),0,0,0};
    uint64_t empty=0;
    alignas(16) uint8_t callback[32]{};
    auto object=spawn(spawner,&archetype,&empty,callback);
    if(!object)return false;
    if(control::weaponForm(index)){
        static auto typeID=symbol<unsigned (*)(const char *)>("_ZN1r12ClassFactory9getTypeIDEPKc");
        static auto component=symbol<void *(*)(void *,unsigned)>("_ZNK1r15GameObjectState20getComponentByTypeIdEj");
        auto type=typeID?typeID("LootDropItemComponentState"):0;
        auto loot=component && type?component(object,type):nullptr;
        if(!loot){despawn(spawner,object);return false;}
        field<uint64_t>(loot,0x38)=control::weaponLootType(index);
    }
    uint64_t id=field<uint64_t>(object,0x10);
    loans[index]=id;
    auto storeItem=method<EngineItemId (*)(void *,const uint64_t *)>(0x4f2614);
    auto grant=method<int (*)(void *,unsigned,const uint64_t *,const uint64_t *)>(0x4f1408);
    auto drop=method<int (*)(void *,const uint64_t *,unsigned)>(0x4f29bc);
    bool stored=id && storeItem(inventory,&id).value==id;
    bool ok=stored && (control::weaponForm(index) || grant(inventory,1,&id,&player));
    if(!ok){
        if(stored)drop(inventory,&id,1);
        if(auto entity=findEntity(id))despawn(spawner,entity);
        loans[index]=0;
    }
    return ok;
}
void removeLoan(void *inventory,void *spawner,size_t index) {
    static auto despawn=symbol<void (*)(void *,void *)>("_ZN8coregame20DynamicEntitySpawner7despawnEPNS_11EntityStateE");
    auto remove=method<void (*)(void *,const uint64_t *)>(0x4f2ea0);
    auto drop=method<int (*)(void *,const uint64_t *,unsigned)>(0x4f29bc);
    auto equip=method<int (*)(void *,const uint64_t *)>(0x4ef9f4);
    auto activate=method<int (*)(void *,const uint64_t *,const uint64_t *,int)>(0x4f30c4);
    uint64_t id=loans[index];
    bool wasSelected=control::weaponForm(index) && field<uint64_t>(inventory,0x290)==id;
    remove(inventory,&id);
    drop(inventory,&id,1);
    auto newBag=field<Rows>(inventory,0x38);
    auto newActive=field<Rows>(inventory,0x48);
    if(!valid(newBag) || !valid(newActive) || loanPresent(newBag,id) || loanPresent(newActive,id))
        return;
    if(auto object=findEntity(id);object && despawn)despawn(spawner,object);
    loans[index]=0;
    if(wasSelected && previousWeapon.row.item && findEntity(previousWeapon.row.item)){
        auto active=field<Rows>(inventory,0x48);
        bool present=valid(active) && loanPresent(active,previousWeapon.row.item);
        if(present || activate(inventory,&previousWeapon.row.item,&previousWeapon.row.parent,previousWeapon.index))
            equip(inventory,&previousWeapon.row.item);
    }
}

void update(void *server,float dt) {
    stockUpdate(server,dt);
    auto mode=field<uint32_t>(server,0xd8);
    auto session=field<void *>(server,0xe8);
    if(mode!=gameplayMode){
        // The pause menu can change preferences for the current checkpoint.
        // Apply those requests only when the simulation resumes.
        if(mode!=pauseMenuMode || !session || session!=readySession)
            ready.store(false);
        return;
    }
    if(++frame%12 && ready.load())return;
    std::lock_guard<std::recursive_mutex> guard(inventoryLock);
    static auto avatar=symbol<void *(*)(void *)>("_ZN8coregame17ServerGameSession27getSinglePlayerAvatarObjectEv");
    auto player=session && avatar?avatar(session):nullptr;
    auto inventory=playerInventory();
    if(!player || !inventory || !protectInventory(inventory)){ready.store(false);return;}
    uint64_t id=field<uint64_t>(player,0x10);
    if(inventoryOwner!=inventory){
        loans.fill(0);
        inventoryOwner=inventory;
        previousWeapon={};
        rejected=0;
        applied.store(0);
    }
    if(avatarId!=id){
        avatarId=id;
        previousWeapon={};
        rejected=0;
    }
    auto bag=field<Rows>(inventory,0x38);
    auto active=field<Rows>(inventory,0x48);
    if(!valid(bag) || !valid(active)){ready.store(false);return;}
    if(!storePrepareLevitate(game,player)){
        constexpr uint64_t levitateArchetype=0x36680abb6624c04dULL;
        for(unsigned i=0;i<active.count;++i){
            auto entity=findEntity(active.data[i].item);
            if(entity && field<uint64_t>(entity,0x78)==levitateArchetype){
                storePrepareLevitate(game,entity);
                break;
            }
        }
    }
    recordOwnedWeapon(active,field<uint64_t>(inventory,0x290));
    for(size_t i=0;i<control::cheatItemCount();++i)
        if(loans[i] && !loanPresent(bag,loans[i]) && !loanPresent(active,loans[i]))loans[i]=0;
    auto owned=readOwnership(bag,active);
    earned.store(owned);
    readySession=session;
    ready.store(true);
    unsigned requested=wanted.load();
    rejected&=requested;
    unsigned role=id>>62;
    static auto spawnerForRole=symbol<void *(*)(unsigned)>("_ZN8coregame20DynamicEntitySpawner11getInstanceEN3net11NetworkRoleE");
    auto spawner=spawnerForRole && role>=2?spawnerForRole(role-1):nullptr;
    if(!spawner)return;
    unsigned current=0;
    for(size_t i=0;i<control::cheatItemCount();++i){
        unsigned bit=1u<<i;
        bool borrow=(requested & bit) && !(owned & bit);
        if(!borrow && loans[i])removeLoan(inventory,spawner,i);
        if(borrow && !loans[i] && !(rejected & bit)){
            bool ok=applyLoan(inventory,spawner,i,id);
            if(!ok)rejected|=bit;
            if(getenv("CONTROL_DEVICE_QA"))fprintf(stderr,"[Control Cheats] App Store grant %s %d\n",control::cheatItemKey(i),ok);
        }
        if(loans[i])current|=bit;
    }
    applied.store(current);
}

uintptr_t findGame() {
    NSString *path=NSBundle.mainBundle.executablePath;
    const char *expected=path.fileSystemRepresentation;
    for(uint32_t i=0;expected && i<_dyld_image_count();++i){
        const char *name=_dyld_get_image_name(i);
        if(!name || strcmp(name,expected))continue;
        auto header=reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(i));
        if(header->magic!=MH_MAGIC_64)return 0;
        auto cmd=reinterpret_cast<const load_command *>(header+1);
        for(uint32_t j=0;j<header->ncmds;++j){
            if(cmd->cmd==LC_UUID){
                uuid_string_t id;
                uuid_unparse_upper(reinterpret_cast<const uuid_command *>(cmd)->uuid,id);
                return !strcmp(id,"DB36B7EC-1D93-3FF4-9737-46E9D6F7082F")?reinterpret_cast<uintptr_t>(header):0;
            }
            cmd=reinterpret_cast<const load_command *>(reinterpret_cast<const char *>(cmd)+cmd->cmdsize);
        }
    }
    return 0;
}
}

void storeReloadLoanPreferences(bool enabled) {
    unsigned mask=0;
    if(enabled){
        auto items=controlRequestedCheats(StoreOwner);
        for(size_t i=0;i<control::cheatItemCount();++i)
            if([items containsObject:@(control::cheatItemKey(i))])mask|=1u<<i;
    }
    wanted.store(mask);
}

extern "C" void controlPrepareStoreLoans() {
    static std::mutex initialization;
    std::lock_guard<std::mutex> guard(initialization);
    if(installed.load() || control::cheatItemCount()>maxItems)return;
    game=findGame();
    auto runner=symbol<void **>("_ZN8coregame21LocalGameServerRunner12sm_pInstanceE");
    if(!game || !runner || !*runner)return;
    auto server=field<void *>(*runner,0x10);
    auto table=reinterpret_cast<void **>(game+0xde9f58);
    if(!server || field<void **>(server,0)!=table+2 || field<uint8_t>(server,0xe2) ||
       reinterpret_cast<uintptr_t>(table[9])!=game+0x5703a8)return;
    std::copy_n(table,serverTable.size(),serverTable.begin());
    stockUpdate=reinterpret_cast<Update>(table[9]);
    serverTable[9]=reinterpret_cast<void *>(update);
    auto preferences=NSUserDefaults.standardUserDefaults;
    bool cheats=[preferences boolForKey:@"ControlCheatsEnabled.app-store"];
    storeReloadLoanPreferences(cheats);
    installStoreAreas(game);
    auto scalars=cheats?[preferences dictionaryForKey:@"ControlLevitateScales.app-store"]:nil;
    storeSetAreaOverride([scalars[@"restricted"] boolValue]);
    storeSetLevitateLimits([scalars[@"height"] intValue],[scalars[@"duration"] intValue]);
    __atomic_store_n(reinterpret_cast<void ***>(server),serverTable.data()+2,__ATOMIC_RELEASE);
    installed.store(true);
    if(getenv("CONTROL_DEVICE_QA"))fprintf(stderr,"[Control Cheats] App Store simulation callback installed\n");
}

void installStoreLoans() {
    Method getter=class_getInstanceMethod(GSSyncedDirectoryState.class,@selector(url));
    if(!getter)return;
    using Getter=NSURL *(*)(id,SEL);
    Getter original=reinterpret_cast<Getter>(method_getImplementation(getter));
    static Getter nativeGetter;
    nativeGetter=original;
    method_setImplementation(getter,reinterpret_cast<IMP>(+[](id state,SEL selector)->NSURL * {
        auto url=nativeGetter(state,selector);
        if(url && !installed.load())controlPrepareStoreLoans();
        return url;
    }));
}

bool storeLoansAvailable(){return installed.load();}
NSDictionary *storeLiveLoans() {
    if(!ready.load())return @{};
    NSMutableDictionary *result=[NSMutableDictionary dictionary];
    for(size_t i=0;i<control::cheatItemCount();++i){
        unsigned bit=1u<<i;
        result[@(control::cheatItemKey(i))]=@{@"earned":@((earned.load() & bit)!=0),
            @"override":@((wanted.load() & bit)!=0),@"applied":@((applied.load() & bit)!=0)};
    }
    return result;
}
bool storeRequestLoan(NSString *item,bool enabled) {
    if(!ready.load())return false;
    for(size_t i=0;i<control::cheatItemCount();++i){
        if(![item isEqualToString:@(control::cheatItemKey(i))])continue;
        if(earned.load() & (1u<<i))return false;
        if(!controlSetRequestedCheat(StoreOwner,item,enabled))return false;
        storeReloadLoanPreferences(true);
        return true;
    }
    return false;
}
