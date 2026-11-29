#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#include <cstring>
#include <vector>
#include <array>
#include "cheat_inventory.hpp"
extern "C" {
extern void *globalIdMap asm("__ZN1r11GlobalIDMap12sm_pInstanceE");
extern void *gameObjectManagers[] asm("__ZN1r17GameObjectManager12sm_instancesE");
void *lookupEntity(void *, const uint64_t *) asm("__ZNK1r11GlobalIDMap10getPointerERKNS_8GlobalIDE");
}
#include <dlfcn.h>

// Called by the menu service, which can overlap a level unload. Read a copy
// of each registration and verify its identity again before publishing counts.
namespace {
bool snapshot(uintptr_t source,void *to,size_t bytes) {
    vm_size_t copied=0;
    return source && bytes && vm_read_overwrite(mach_task_self(),source,bytes,
        reinterpret_cast<vm_address_t>(to),&copied)==KERN_SUCCESS && copied==bytes;
}

struct Registry { uint64_t flags; uintptr_t rows; uint32_t count,capacity; };
struct Entry { uint64_t key; uintptr_t component; };
constexpr uint64_t playerInventory=0xc9f86520c729daa7ULL;

bool matchesCore(const void *symbol) {
    Dl_info info{};
    if(!symbol || !dladdr(symbol,&info)) return false;
    auto header=static_cast<const mach_header_64 *>(info.dli_fbase);
    if(!header || header->magic!=MH_MAGIC_64) return false;
    const uint8_t expected[]={0x4a,0x3d,0xf4,0xe6,0x26,0x9e,0x36,0x03,
                             0xbf,0xe3,0x62,0x01,0x7f,0xe3,0x3b,0x4b};
    auto command=reinterpret_cast<const load_command *>(header+1);
    for(unsigned i=0;i<header->ncmds;i++){
        if(command->cmd==LC_UUID)
            return !memcmp(reinterpret_cast<const uuid_command *>(command)->uuid,expected,16);
        command=reinterpret_cast<const load_command *>(reinterpret_cast<const char *>(command)+command->cmdsize);
    }
    return false;
}

struct ItemList {
    uintptr_t entries;
    uint32_t count, capacity;
};
struct ItemRow { uint64_t instance, secondary; };

bool readArchetype(uint64_t instance, uint64_t &archetype) {
    if (!instance || !globalIdMap) return false;
    // The engine locks the ID map while resolving the content pointer. Copy
    // each subsequent field since an area transition may destroy the entity.
    auto content=reinterpret_cast<uintptr_t>(lookupEntity(globalIdMap,&instance));
    uint32_t handle=0;
    if (!content || !snapshot(content+0x20,&handle,sizeof(handle)) || !handle) return false;
    uintptr_t manager=reinterpret_cast<uintptr_t>(gameObjectManagers[handle>>31]);
    uint32_t generation=0;
    uint32_t index=handle&0x1ffff;
    if (!manager || !snapshot(manager+0x100310+4*index,&generation,sizeof(generation))
        || generation!=((handle>>17)&0x3fff)) return false;
    uintptr_t entity=0;
    uint64_t identity=0;
    return snapshot(manager+0x310+8*index,&entity,sizeof(entity)) && entity
        && snapshot(entity+0x78,&archetype,sizeof(archetype))
        && snapshot(entity+0x10,&identity,sizeof(identity)) && identity==instance;
}

NSArray *readOwned(uintptr_t inventory, const std::array<ItemList,2>& lists) {
    NSMutableOrderedSet *found=[NSMutableOrderedSet orderedSet];
    for (size_t list=0; list<lists.size(); ++list) {
        const ItemList items=lists[list];
        std::vector<ItemRow> rows(items.count);
        if (items.count && !snapshot(items.entries,rows.data(),rows.size()*sizeof(ItemRow))) return nil;
        for (const auto &row : rows) {
            uint64_t type=0;
            if (!readArchetype(row.instance,type)) continue;
            for (size_t i=0;i<control::cheatItemCount();++i)
                if (control::weaponForm(i)==(list==0) && control::matchesItemArchetype(i,type))
                    [found addObject:@(control::cheatItemKey(i))];
        }
    }
    std::array<ItemList,2> latest{};
    if (!snapshot(inventory+0x38,latest.data(),sizeof(latest)) ||
        memcmp(lists.data(),latest.data(),sizeof(latest))) return nil;
    return found.array;
}
}
NSDictionary *storeInventoryCounts() {
    static const uintptr_t instances=[]{
        auto sym=dlsym(RTLD_DEFAULT,"_ZN8coregame22PersistentStateManager12sm_instancesE");
        return matchesCore(sym)?reinterpret_cast<uintptr_t>(sym):uintptr_t(0);
    }();
    uintptr_t manager=0;
    if(!instances || !snapshot(instances+8,&manager,sizeof(manager)) || !manager) return nil;
    Registry reg{};
    if(!snapshot(manager+0x30,&reg,sizeof(reg)) || !reg.count || reg.count>4096 || reg.count>reg.capacity) return nil;
    std::vector<Entry> entries(reg.count);
    if(!snapshot(reg.rows,entries.data(),entries.size()*sizeof(Entry))) return nil;
    for(size_t i=0;i<entries.size();i++){
        const Entry entry=entries[i];
        if(entry.key!=playerInventory || !entry.component) continue;
        std::array<ItemList,2> lists{};
        if (!snapshot(entry.component+0x38,lists.data(),sizeof(lists))) return nil;
        uint32_t bag=lists[0].count, powers=lists[1].count;
        if (bag>4096 || powers>4096) return nil;
        NSArray *owned=readOwned(entry.component,lists);
        Entry current{}; Registry now{}; uintptr_t currentManager=0;
        if(!snapshot(entry.component+0x40,&bag,sizeof(bag)) || !snapshot(entry.component+0x50,&powers,sizeof(powers))
           || bag>4096 || powers>4096 || !snapshot(instances+8,&currentManager,sizeof(currentManager)) || currentManager!=manager
           || !snapshot(manager+0x30,&now,sizeof(now)) || now.rows!=reg.rows || now.count!=reg.count
           || !snapshot(now.rows+i*sizeof(Entry),&current,sizeof(current)) || current.key!=entry.key || current.component!=entry.component) return nil;
        NSMutableDictionary *result=[@{@"bag":@(bag),@"powers":@(powers)} mutableCopy];
        if (owned) result[@"observedItems"]=owned;
        return result;
    }
    return nil;
}
