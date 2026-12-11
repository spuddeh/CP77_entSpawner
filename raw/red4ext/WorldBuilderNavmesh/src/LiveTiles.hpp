// The tiles this tool has put into the running game's navmesh, and their buffers.
#pragma once

#include "tile/Builder.hpp"
#include "tile/Tile.hpp"

#include <set>
#include <string>
#include <vector>

namespace LiveTiles {

// Puts the tile into the live mesh for an agent size, on the first layer that is free in its cell
// (from aFirstLayer up). The header's layer is set to the one taken. Returns a line for the log
// that starts "ok" on success.
std::string Add(navtile::Tile aTile, int aAgent, int aFirstLayer);

// Replaces the game's own layer-0 tile at a position with a copy that has the polygons within
// aRadius of it (and 2 m of its height) cut out. The game's buffer is left untouched and unused.
std::string CutVanilla(float aX, float aY, float aZ, float aRadius, int aAgent);

// Adds an off-mesh connection to the game's own tile in the cell the connection starts in, and
// swaps the edited copy in. Edits to one tile add up; RemoveAll puts the game's tile back.
std::string LinkVanilla(const navtile::Connection &aConnection, int aAgent);

// Takes one of the game's own links out of its tile. aFrom and aTo are its ends: the tile is the one
// the first is in, or else the second.
std::string UnlinkGame(uint64_t aId, const navtile::GamePoint &aFrom, const navtile::GamePoint &aTo, int aAgent);

// A game tile this tool has edited, as it is in the mesh now.
struct GameTile {
  int agent;
  int32_t x, y;
  std::vector<uint8_t> bytes;
};

// Cuts cut-outs out of the game's own navmesh, in every loaded cell they reach, and swaps the
// edited tiles in. Edits to one tile add up; RestoreGame puts the game's tiles back.
std::string CutGame(const std::vector<navbuild::Area> &aCuts, int aAgent);

// Adds the areas' floors to the game's own tiles, in every loaded cell they reach that has one,
// joined to the floor already there. aMerged gets those cells; the caller builds tiles of its own
// for the rest.
std::string FloorGame(const std::vector<navbuild::Area> &aAreas, int aAgent, std::set<std::pair<int, int>> &aMerged,
                      std::vector<std::string> &aIssues);

// Puts the game's own tile back wherever this tool has an edited copy of it in the mesh.
std::string RestoreGame();

// While on, floors, cuts and links are put into copies of the game's tiles and the live mesh is left
// alone. EditedGameTiles and BuiltBytes then give the copies: what an export writes.
void SetOffline(bool aOn);

// Hands over one of the game's tiles as read in another session, for a place that is not loaded.
// No bytes: the game has no tile there.
void Save(const GameTile &aTile);

// The game's tiles that edited ones stand in for, as they were first read. aExported: at least one
// of them came from a mod World Builder exported, and is left out.
std::vector<GameTile> Originals(bool &aExported);

// The cells the last build found no tile of the game's in.
std::vector<GameTile> Missing();

// Every game tile that stands edited, for the export.
std::vector<GameTile> EditedGameTiles();

// Takes every tile this tool added out of the live mesh and frees its buffer. A replaced game tile
// gets a copy of its first bytes back; that copy stays this tool's for the rest of the session.
std::string RemoveAll();

// Swaps the tiles of the last build for these: the old ones leave the live mesh, each new one
// goes in on the first free layer of its cell from 1 up. Returns a line that starts "ok" when
// every tile went in.
std::string ReplaceBuilt(std::vector<navtile::Tile> aTiles, int aAgent);

// Takes the last build's tiles out of the live mesh.
std::string RemoveBuilt();

// The last build's tiles as the game was given them, layer included: what an export writes.
std::vector<std::vector<uint8_t>> BuiltBytes();

// The buffers of the tiles this tool holds, to tell its tiles from the game's.
std::set<const uint8_t *> OwnedBuffers();

// One line: how many tiles are held and how many of them the live mesh still has.
std::string Status();

} // namespace LiveTiles
