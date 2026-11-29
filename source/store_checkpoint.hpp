#pragma once
#include "cheat_inventory.hpp"

// For the App Store storage adapter. Only replace a validated persistent v6
// checkpoint after every inventory row and enclosing chunk has been checked.
bool filterStoreCheckpoint(std::vector<uint8_t>& checkpoint,
                           const std::multiset<std::pair<uint64_t,uint64_t>>& powers,
                           const std::set<uint64_t>& weapons, uint64_t priorWeapon);
