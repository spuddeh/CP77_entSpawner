// The tiles this tool has put into the running game's navmesh, and their buffers.
#pragma once

#include "tile/Tile.hpp"

#include <set>
#include <string>

namespace LiveTiles {

// Puts the tile into the live mesh for an agent size, on the first layer that is free in its cell
// (from aFirstLayer up). The header's layer is set to the one taken. Returns a line for the log
// that starts "ok" on success.
std::string Add(navtile::Tile aTile, int aAgent, int aFirstLayer);

// Replaces the game's own layer-0 tile at a position with a copy that has the polygons within
// aRadius of it (and 2 m of its height) cut out. The game's buffer is left untouched and unused.
std::string CutVanilla(float aX, float aY, float aZ, float aRadius, int aAgent);

// Takes every tile this tool added out of the live mesh and frees its buffer. A replaced game tile
// gets a copy of its first bytes back; that copy stays this tool's for the rest of the session.
std::string RemoveAll();

// The buffers of the tiles this tool holds, to tell its tiles from the game's.
std::set<const uint8_t *> OwnedBuffers();

// One line: how many tiles are held and how many of them the live mesh still has.
std::string Status();

} // namespace LiveTiles
