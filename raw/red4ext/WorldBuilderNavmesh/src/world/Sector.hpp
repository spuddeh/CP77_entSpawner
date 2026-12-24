// The things a sector's file holds that the game can switch on and off. No game or SDK dependency, so it builds and tests anywhere.
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace sectorfile {

struct Item {
  uint64_t file = 0;  // the number the path of its mesh stands for, or of its template for an entity
  uint32_t row = 0;   // of the sector's nodes
  uint16_t range = 0; // of the sector's variants, 0 for what is always there
  bool entity = false;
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

// A sector as a streaming block lists it.
struct Listed {
  uint64_t path = 0;
  bool quest = false;
  float low[3] = {}, high[3] = {}; // whoever stands in this box has the sector loaded, but for a quest's, which says nothing
  std::vector<std::pair<uint32_t, std::string>> names; // of its variants, by range
};

// Adds the sectors of a block that hold something the game switches on and off, from the main part of the block's file. aTotal gets
// how many it lists in all.
bool ReadBlock(const uint8_t *aData, size_t aSize, std::vector<Listed> &aOut, size_t &aTotal, std::string &aError);

// The box round a mesh, in its own space, from the main part of its file. False when it has none.
bool MeshBox(const uint8_t *aData, size_t aSize, float aLow[3], float aHigh[3]);

// Whether an entity can be seen, from the main part of its template's file: one that names no mesh and no appearance cannot.
bool IsSeen(const uint8_t *aData, size_t aSize);

} // namespace sectorfile
