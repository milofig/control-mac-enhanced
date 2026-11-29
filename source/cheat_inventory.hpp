#pragma once
#include <cstddef>
#include <cstdint>
#include <set>
#include <string>
#include <utility>
#include <vector>

namespace control {
// Reads earned item records from a complete Northlight version-6 persistent save.
// On failure, the output retains its previous contents.
struct InventoryRange {
    size_t offset, length;
    uint64_t equippedWeaponId; // Persistent instance ID; zero when no known form is equipped.
};
bool readEarnedItems(const uint8_t *bytes, size_t length, std::set<std::string> &earned,
                    InventoryRange *range=nullptr);

// Filters only the serialized GameInventory v4 payload, before the enclosing
// checkpoint calculates its chunk size and checksum. Supply one row per live
// cheat-owned instance. A separately earned instance with the same ID survives.
bool omitTemporaryAbilityRows(std::vector<uint8_t> &payload,
                              const std::multiset<std::pair<uint64_t,uint64_t>> &temporary);

// Identify borrowed weapons by the engine-assigned persistent instance ID.
// Supply the last naturally equipped weapon's instance ID, or zero for none.
bool omitTemporaryWeaponRows(std::vector<uint8_t> &payload,
                             const std::set<uint64_t> &temporaryIds,
                             uint64_t previousWeaponId);
}

namespace control {
size_t cheatItemCount();
const char *cheatItemKey(size_t index);
bool weaponForm(size_t index);
bool matchesItemArchetype(size_t index,uint64_t type);
uint64_t weaponLootType(size_t index);
uint64_t cheatItemArchetype(size_t index);
}
