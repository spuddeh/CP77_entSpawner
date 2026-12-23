// The meshes a sector's file holds that the game can switch on and off. No game or SDK dependency, so it builds and tests anywhere.
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace sectorfile {

struct Item {
  uint64_t mesh = 0;  // the number its path stands for
  uint32_t row = 0;   // of the sector's nodes
  uint16_t range = 0; // of the sector's variants, 0 for what is always there
  float at[3] = {}, turn[4] = {0, 0, 0, 1}, size[3] = {1, 1, 1};
};

struct Sector {
  std::vector<Item> items;
  uint32_t rows = 0;
};

// The number a path stands for in the game's files.
uint64_t PathNumber(const char *aText, size_t aSize);

// Reads a sector from its file's main part, unpacked. Decals, lights and other things nothing walks into are left out, and what is
// always there too unless aAll. aBlock unpacks one of the blocks behind the main part.
using BlockReader = bool (*)(void *aContext, size_t aIndex, std::vector<uint8_t> &aOut, std::string &aError);
bool Read(const uint8_t *aData, size_t aSize, bool aAll, BlockReader aBlock, void *aContext, Sector &aOut, std::string &aError);

} // namespace sectorfile
