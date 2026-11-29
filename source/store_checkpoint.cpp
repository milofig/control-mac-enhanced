#include "store_checkpoint.hpp"
#include <cstring>
#include <limits>
#include <zlib.h>

namespace {
uint32_t number(const uint8_t *p) {
    return uint32_t(p[0]) | uint32_t(p[1])<<8 | uint32_t(p[2])<<16 | uint32_t(p[3])<<24;
}
void store(uint8_t *p, uint32_t x) {
    for (unsigned i=0; i<4; ++i) p[i]=uint8_t(x>>(i*8));
}
}

bool filterStoreCheckpoint(std::vector<uint8_t>& checkpoint,
                           const std::multiset<std::pair<uint64_t,uint64_t>>& powers,
                           const std::set<uint64_t>& weapons, uint64_t priorWeapon) {
    const auto& src=checkpoint;
    if (src.size()<35 || src.size()>std::numeric_limits<uInt>::max() ||
        number(src.data()+8)!=crc32(0,src.data()+12,uInt(src.size()-12))) return false;
    std::set<std::string> earned;
    control::InventoryRange range{};
    if (!control::readEarnedItems(src.data(),src.size(),earned,&range)) return false;
    if (powers.empty() && weapons.empty()) return true;
    auto begin=src.begin()+range.offset, end=begin+range.length;
    std::vector<uint8_t> inventory(begin,end);
    if (!control::omitTemporaryAbilityRows(inventory,powers) ||
        !control::omitTemporaryWeaponRows(inventory,weapons,priorWeapon)) return false;
    if (inventory.size()==range.length) return true;
    std::vector<uint8_t> out(src.begin(),begin);
    store(out.data()+range.offset-4,uint32_t(inventory.size()));
    out.insert(out.end(),inventory.begin(),inventory.end());
    out.insert(out.end(),end,src.end());
    store(out.data()+8,uint32_t(crc32(0,out.data()+12,uInt(out.size()-12))));
    checkpoint.swap(out);
    return true;
}
