#include "cheat_inventory.hpp"
#include <cstring>

namespace {
struct Reader {
    const uint8_t *p;
    size_t left;
    bool skip(size_t n) {
        if (n > left) return false;
        p += n;
        left -= n;
        return true;
    }
    bool u32(uint32_t &v) {
        if (left < 4) return false;
        v = uint32_t(p[0]) | uint32_t(p[1]) << 8 | uint32_t(p[2]) << 16 | uint32_t(p[3]) << 24;
        return skip(4);
    }
    bool u64(uint64_t &v) {
        uint32_t low, high;
        if (!u32(low) || !u32(high)) return false;
        v = uint64_t(high) << 32 | low;
        return true;
    }
};

struct Item { const char *key; uint64_t ids[3]; };
// IDs from the installed base game's cid_loot_drop_item and cid_entity_archetype.
// A weapon's three craft tiers all grant ownership of the same form.
constexpr Item weapons[] = {
    {"grip", {0x0a923040682d8054, 0x307bfcbbbd8f4054, 0x235ec2e34bb9c054}},
    {"shatter", {0x1ba2ae67dc15c054, 0x194bfcc92d8c0054, 0x111b9aaaa6564054}},
    {"spin", {0x20c82abe91744054, 0x1e681baec41ac054, 0x3c0c85ca089ec054}},
    {"pierce", {0x075c025463838054, 0x29b48debcedcc054, 0x06a3d4190fa50054}},
    {"charge", {0x2fa4fae703698054, 0x38dbcc4bf8ecc054, 0x011d25f6a50c8054}},
    {"surge", {0x3d762e449eac8054, 0x34d9a10209118054, 0x3ce615c0707c4054}}
};
constexpr Item abilities[] = {
    {"melee", {0x3ebee072733c804d}}, {"evade", {0x3ae684b975d8804d}},
    {"launch", {0x104f9551f082404d}}, {"levitate", {0x36680abb6624c04d}},
    {"seize", {0x0261e8a854fd404d}}, {"shield", {0x226e730f0015404d}}, {"ground_slam", {0x17e2d06fe53f404d}}
};
template<size_t N>
void record(uint64_t gid, const Item (&items)[N], std::set<std::string> &earned) {
    if (gid == 0) return;
    for (const auto &item : items)
        for (uint64_t id : item.ids)
            if (id == gid) { earned.insert(item.key); return; }
}
bool inventory(Reader r, std::set<std::string> &earned, uint64_t *equippedId=nullptr) {
    uint32_t version, count;
    if (!r.u32(version) || version != 4 || !r.u32(count) || count > r.left / 32) return false;
    const Reader bag = r;
    for (uint32_t i = 0; i < count; ++i) {
        uint64_t gid;
        uint32_t rowVersion, quantity;
        if (!r.u32(rowVersion) || rowVersion != 4 || !r.u64(gid) || !r.skip(16) || !r.u32(quantity)) return false;
        if (quantity) record(gid, weapons, earned);
    }
    uint32_t slot;
    if (!r.u32(slot) || (slot!=UINT32_MAX && slot>=count)) return false;
    if (equippedId && slot!=UINT32_MAX) {
        Reader row=bag;
        uint64_t type, instance;
        uint32_t quantity;
        if (!row.skip(size_t(slot)*32+4) || !row.u64(type) || !row.skip(8) ||
            !row.u64(instance) || !row.u32(quantity)) return false;
        std::set<std::string> form;
        record(type,weapons,form);
        if (quantity && !form.empty()) *equippedId=instance;
    }
    if (!r.u32(count) || count > r.left / 16) return false;
    for (uint32_t i = 0; i < count; ++i) {
        uint64_t gid;
        if (!r.u64(gid) || !r.skip(8)) return false;
        record(gid, abilities, earned);
    }
    return r.u32(count) && count <= r.left / 12 && r.skip(size_t(count) * 12) && r.left == 1;
}
}

bool control::readEarnedItems(const uint8_t *bytes, size_t length, std::set<std::string> &earned,
                             InventoryRange *range) {
    if (!bytes) return false;
    Reader r{bytes,length};
    uint32_t major, minor, nameLength;
    if (!r.u32(major) || !r.u32(minor) || major != 6 || minor != 6 || !r.skip(4) || !r.u32(nameLength)) return false;
    if (nameLength != 10 || r.left < 11 || std::memcmp(r.p,"persistent",10) || r.p[10]!=0 || !r.skip(11)) return false;
    std::set<std::string> result;
    InventoryRange located{};
    // Each group has its own count. The stock loader resolves delegate records
    // and component records against separate registries, even for equal keys.
    for (unsigned group=0; group<2; ++group) {
        uint32_t chunks;
        if (!r.u32(chunks) || chunks > r.left/12) return false;
        for (uint32_t i=0; i<chunks; ++i) {
            uint64_t key;
            uint32_t size;
            if (!r.u64(key) || !r.u32(size) || size>r.left) return false;
            if (group==1 && key==0xc9f86520c729daa7ULL) {
                if (located.length || !inventory({r.p,size},result,&located.equippedWeaponId)) return false;
                located.offset=size_t(r.p-bytes);
                located.length=size;
            }
            if (!r.skip(size)) return false;
        }
    }
    if (!located.length || r.left) return false;
    earned.swap(result);
    if (range) *range=located;
    return true;
}

bool control::omitTemporaryAbilityRows(std::vector<uint8_t> &payload,
                                       const std::multiset<std::pair<uint64_t,uint64_t>> &temporary) {
    if (temporary.empty()) return true;
    Reader r{payload.data(), payload.size()};
    std::set<std::string> earned;
    if (!inventory(r, earned)) return false;

    uint32_t version, bagCount, rowCount;
    if (!r.u32(version) || !r.u32(bagCount) || !r.skip(size_t(bagCount)*32+4)) return false;
    const size_t countOffset = payload.size() - r.left;
    if (!r.u32(rowCount)) return false;
    auto remaining = temporary;
    std::vector<uint8_t> filtered(payload.begin(), payload.begin()+countOffset+4);
    uint32_t kept = 0;
    for (uint32_t i = 0; i < rowCount; ++i) {
        const uint8_t *start = r.p;
        uint64_t archetype, parent;
        if (!r.u64(archetype) || !r.u64(parent)) return false;
        auto found = remaining.find({archetype,parent});
        if (found != remaining.end()) {
            remaining.erase(found);
        } else {
            filtered.insert(filtered.end(),start,r.p);
            ++kept;
        }
    }
    // A missing instance may already have been removed by the game.
    if (kept == rowCount) return true;
    for (unsigned i = 0; i < 4; ++i) filtered[countOffset+i] = uint8_t(kept >> (8*i));
    filtered.insert(filtered.end(),r.p,r.p+r.left);
    payload.swap(filtered);
    return true;
}

namespace {
void appendU32(std::vector<uint8_t> &out, uint32_t value) {
    for (unsigned i = 0; i < 4; ++i) out.push_back(uint8_t(value >> (8*i)));
}

bool weaponType(uint64_t id) {
    for (const auto &weapon : weapons)
        for (uint64_t tier : weapon.ids)
            if (id == tier) return true;
    return false;
}
}

bool control::omitTemporaryWeaponRows(std::vector<uint8_t> &payload,
                                      const std::set<uint64_t> &temporaryIds,
                                      uint64_t previousWeaponId) {
    if (temporaryIds.empty()) return true;
    if (temporaryIds.count(0)) return false;
    Reader r{payload.data(), payload.size()};
    uint32_t version, count;
    if (!r.u32(version) || version != 4 || !r.u32(count) || count > r.left / 32) return false;
    std::vector<uint32_t> newIndex(count, UINT32_MAX);
    std::vector<uint8_t> rows;
    std::set<uint64_t> removed;
    uint32_t previousIndex = UINT32_MAX;
    for (uint32_t i = 0; i < count; ++i) {
        const auto *start = r.p;
        uint32_t rowVersion, quantity;
        uint64_t type, instance;
        if (!r.u32(rowVersion) || rowVersion != 4 || !r.u64(type) || !r.skip(8) ||
            !r.u64(instance) || !r.u32(quantity)) return false;
        if (temporaryIds.count(instance)) {
            if (!weaponType(type) || quantity != 1 || !removed.insert(instance).second) return false;
            continue;
        }
        newIndex[i] = uint32_t(rows.size()/32);
        if (previousWeaponId && instance == previousWeaponId && weaponType(type))
            previousIndex = newIndex[i];
        rows.insert(rows.end(),start,r.p);
    }
    if (removed.empty()) return true;
    uint32_t equipped, powers, links;
    if (!r.u32(equipped) || (equipped != UINT32_MAX && equipped >= count)) return false;
    const auto *powerStart = r.p;
    if (!r.u32(powers) || powers > r.left/16 || !r.skip(size_t(powers)*16)) return false;
    const auto *powerEnd = r.p;
    if (!r.u32(links) || links > r.left/12) return false;
    std::vector<uint8_t> active;
    for (uint32_t i = 0; i < links; ++i) {
        uint32_t linkVersion, item, parent;
        if (!r.u32(linkVersion) || linkVersion != 1 || !r.u32(item) || item >= count ||
            !r.u32(parent)) return false;
        if (newIndex[item] == UINT32_MAX) continue;
        if (parent < count) {
            parent = newIndex[parent];
            if (parent == UINT32_MAX) continue; // Retain the mod in the bag, unequipped.
        } else if (parent != UINT32_MAX && parent != UINT32_MAX-1) {
            return false;
        }
        appendU32(active,linkVersion);
        appendU32(active,newIndex[item]);
        appendU32(active,parent);
    }
    if (r.left != 1) return false;
    if (equipped != UINT32_MAX) {
        equipped = newIndex[equipped];
        if (equipped == UINT32_MAX) equipped = previousIndex;
    }
    std::vector<uint8_t> out;
    appendU32(out,version);
    appendU32(out,uint32_t(rows.size()/32));
    out.insert(out.end(),rows.begin(),rows.end());
    appendU32(out,equipped);
    out.insert(out.end(),powerStart,powerEnd);
    appendU32(out,uint32_t(active.size()/12));
    out.insert(out.end(),active.begin(),active.end());
    out.push_back(*r.p);
    payload.swap(out);
    return true;
}

namespace {
// Entity archetypes referenced by each tier in cid_loot_drop_item.bin.
constexpr uint64_t weaponArchetypes[][3] = {
    {0x2be6dde08e67404d,0x17bced7f626b004d,0x1da956f4cfd6c04d},
    {0x0cf31e8c0aff404d,0x1ac12b76f407804d,0x3d2abcbbe66d804d},
    {0x16e6bcf7432f004d,0x1a0bc9e3288f804d,0x3ef4c226e297404d},
    {0x35b59f03144e804d,0x3ec58d9017d804d,0x29f6d8dc1cfb804d},
    {0x1d7f1dbfd95bc04d,0x28c21cd3df57804d,0x39230f9063d7c04d},
    {0x047c37cc3310804d,0x0ced06fc0e9b404d,0x1c0795ae5637004d}
};
constexpr size_t powerCount = sizeof(abilities)/sizeof(abilities[0]);
constexpr size_t formCount = sizeof(weapons)/sizeof(weapons[0]);
static_assert(formCount == sizeof(weaponArchetypes)/sizeof(weaponArchetypes[0]));
}
size_t control::cheatItemCount() { return powerCount+formCount; }
bool control::weaponForm(size_t index) { return index>=powerCount && index<cheatItemCount(); }
const char *control::cheatItemKey(size_t index) {
    if (weaponForm(index)) return weapons[index-powerCount].key;
    return index<powerCount ? abilities[index].key : nullptr;
}
uint64_t control::cheatItemArchetype(size_t index) {
    if (weaponForm(index)) return weaponArchetypes[index-powerCount][0];
    return index<powerCount ? abilities[index].ids[0] : 0;
}
bool control::matchesItemArchetype(size_t index,uint64_t type) {
    if (!weaponForm(index)) return type && type==cheatItemArchetype(index);
    for (uint64_t tier : weaponArchetypes[index-powerCount]) if (tier==type) return true;
    return false;
}
uint64_t control::weaponLootType(size_t index) { return weaponForm(index) ? weapons[index-powerCount].ids[0] : 0; }
