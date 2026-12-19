// The engine's registers of off-mesh links: what makes a link in a tile usable as a door, a
// ladder or a jump. The same in game 2.5 and 2.51.
#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace Links {

// What a tile's bytes cannot carry about one of the tool's links.
struct Data {
  std::vector<std::string> tags;
  std::string smartObject; // file name under base\gameplay\smart_objects, without extension; empty for none
  std::string type;        // a worldOffMeshConnectionType name
  float trajectory[6]{};   // start then end, in the node's space
  float node[4]{};         // x, y, z, yaw in degrees
};

// Finds the addresses. False when one is missing; the rest then does nothing.
bool Load();

// Remembers a link's data by its id. The link is registered with it the next time its tile is added.
void Set(uint64_t aId, const Data &aData);

// Takes every link of a Human tile out of the registers, and keeps what the game had filed for
// them. Call before the tile is removed, with the navigation lock held.
void Forget(void *aNavmesh, uint64_t aTileRef);

// Files every link of a Human tile in the registers, as the engine does when it loads a tile.
// Call after the tile is added, with the navigation lock held.
void Register(void *aNavmesh, uint64_t aTileRef);

// How many links the last Register filed, and how many of those had data.
std::string Status();

} // namespace Links
