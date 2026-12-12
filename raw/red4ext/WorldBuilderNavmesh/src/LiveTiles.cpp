// The tiles this tool has put into the running game's navmesh, and their buffers.
#include "LiveTiles.hpp"

#include "tile/Builder.hpp"
#include <functional>

#include "Engine.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <iterator>
#include <memory>
#include <map>
#include <mutex>
#include <tuple>
#include <vector>

namespace LiveTiles {

namespace {

// Highest layer tried in a cell before giving up.
constexpr int kMaxLayer = 31;

struct Held {
  std::unique_ptr<uint8_t[]> buffer; // the live tile points into this
  int agent;
  int32_t x, y, layer;
  std::vector<uint8_t> original; // the game's tile at this cell as first read, when this entry stands in its place
  bool standIn = false;          // a copy of a game tile put back after a replacement: never removed
  bool built = false;            // made by the last build from the project's areas and links
  size_t size = 0;               // bytes in buffer
};

// The user id of an exported tile's header, which the game leaves at 0: a tile with it came from a mod.
constexpr uint32_t kExportedMark = 0x564E4257; // "WBNV"

// The navmesh grid: square cells this wide.
constexpr float kTileSize = 32.4F;

std::mutex s_mutex;
std::vector<Held> s_held;

// The last build's tiles, as serialised. Guarded by s_mutex.
std::vector<std::vector<uint8_t>> s_builtBytes;

// A cell of one agent size: agent, x, y.
using CellKey = std::tuple<int, int32_t, int32_t>;

// The game's own tiles as they were read in some session, for an export made away from them. Empty
// bytes: the game has no tile there. Guarded by s_mutex, as are the three below.
std::map<CellKey, std::vector<uint8_t>> s_saved;

// The cells the last build found no tile of the game's in.
std::set<CellKey> s_missing;

// While set, edits are made to copies and nothing in the live mesh changes: what an export writes
// is worked out this way, whatever is loaded.
struct Offline {
  std::map<CellKey, std::vector<uint8_t>> edited;
  std::vector<std::vector<uint8_t>> built;
};
std::unique_ptr<Offline> s_offline;

// The live tile that is this entry's, or null when the mesh no longer has it (a new world was
// loaded, which builds a new mesh). The data pointer is the proof: a tile at the same cell and
// layer with another buffer is someone else's.
const void *Find(const void *aNavmesh, const Held &aHeld) {
  const void *tile = Engine::TileAt(aNavmesh, aHeld.x, aHeld.y, aHeld.layer);
  return tile && Engine::TileData(tile) == aHeld.buffer.get() ? tile : nullptr;
}

// Serialises the tile into a buffer of its own and adds it. On success the entry is held.
uint32_t AddBytes(void *aNavmesh, const std::vector<uint8_t> &aBytes, Held aHeld, uint64_t &aRef) {
  aHeld.buffer = std::make_unique<uint8_t[]>(aBytes.size());
  aHeld.size = aBytes.size();
  std::memcpy(aHeld.buffer.get(), aBytes.data(), aBytes.size());
  const uint32_t status = Engine::AddTile(aNavmesh, aHeld.buffer.get(), static_cast<int32_t>(aBytes.size()), &aRef);
  if (!(status & 0x80000000U)) {
    s_held.push_back(std::move(aHeld));
  }
  return status;
}

} // namespace

std::string CutVanilla(float aX, float aY, float aZ, float aRadius, int aAgent) {
  std::lock_guard guard(s_mutex);
  Engine::ExclusiveLock lock;
  void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
  if (!navmesh) {
    return "no navmesh: no world is loaded";
  }
  const int32_t tx = static_cast<int32_t>(std::floor(aX / kTileSize)), ty = static_cast<int32_t>(std::floor(aY / kTileSize));
  const void *live = Engine::TileAt(navmesh, tx, ty, 0);
  if (!live || !Engine::TileData(live) || Engine::TileDataSize(live) <= 0) {
    return "no layer-0 tile in this cell";
  }
  // A layer-0 tile that is already this tool's (a cut, or a game tile put back) is cut again from
  // the game's first bytes, which its entry holds.
  auto mine = s_held.end();
  for (auto it = s_held.begin(); it != s_held.end(); ++it) {
    if (it->agent == aAgent && it->x == tx && it->y == ty && it->layer == 0 && Find(navmesh, *it) == live) {
      mine = it;
    }
  }
  const std::vector<uint8_t> original = mine != s_held.end()
                                            ? mine->original
                                            : std::vector<uint8_t>(Engine::TileData(live), Engine::TileData(live) + Engine::TileDataSize(live));
  navtile::Tile tile;
  std::string error;
  if (!navtile::Parse(original, tile, error)) {
    return "the game's tile does not parse: " + error;
  }
  const size_t before = tile.polys.size();
  const int32_t cut = navtile::CutPolys(tile, [&](const navtile::Tile &t, const navtile::Poly &p) {
    float x = 0, up = 0, y = 0;
    for (int j = 0; j < p.vertCount; ++j) {
      const navtile::Vert &v = t.verts[p.verts[j]];
      x += v.x / p.vertCount, up += v.up / p.vertCount, y += v.y / p.vertCount;
    }
    return (x - aX) * (x - aX) + (y - aY) * (y - aY) < aRadius * aRadius && std::fabs(up - aZ) < 2.0F;
  });
  if (cut == 0) {
    return "nothing to cut there";
  }
  navtile::BuildDerived(tile);
  const std::string fault = navtile::Validate(tile);
  if (!fault.empty()) {
    return "cut tile is not sound: " + fault;
  }

  const uint32_t removed = Engine::RemoveTile(navmesh, Engine::TileRef(navmesh, live));
  if (removed & 0x80000000U) {
    return "removeTile of the game's tile failed";
  }
  if (mine != s_held.end()) {
    s_held.erase(mine); // out of the mesh now, so its buffer can go
  }
  uint64_t ref = 0;
  Held held{nullptr, aAgent, tx, ty, 0, original, false};
  uint32_t status = AddBytes(navmesh, navtile::Serialize(tile), std::move(held), ref);
  if (status & 0x80000000U) {
    // Put a copy of the game's tile back so the cell is not left empty.
    status = AddBytes(navmesh, original, Held{nullptr, aAgent, tx, ty, 0, original, true}, ref);
    return status & 0x80000000U ? "addTile failed and the game's tile could not be put back" : "addTile of the cut tile failed; the game's tile is back";
  }
  char text[160];
  snprintf(text, sizeof(text), "ok tile (%d, %d) layer 0: cut %d of %zu polygons, ref 0x%llX", tx, ty, cut, before,
           static_cast<unsigned long long>(ref));
  return text;
}

namespace {

bool IsExported(const std::vector<uint8_t> &aBytes) {
  navtile::Tile tile;
  std::string error;
  return navtile::Parse(aBytes, tile, error) && tile.header.userId == kExportedMark;
}

// The game's own tile in a cell, before any edit: what an edited one replaced, else the one that is
// loaded, else the one saved from another session. A loaded one that an exported mod brought is
// only taken when there is no saved one. False when there is none to be had.
bool Original(int32_t aX, int32_t aY, int aAgent, std::vector<uint8_t> &aOut) {
  const CellKey key{aAgent, aX, aY};
  aOut.clear();
  for (const Held &held : s_held) {
    if (held.agent == aAgent && held.x == aX && held.y == aY && held.layer == 0 && !held.built && !held.original.empty()) {
      aOut = held.original;
    }
  }
  if (aOut.empty()) {
    Engine::ExclusiveLock lock;
    const void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
    const void *live = navmesh ? Engine::TileAt(navmesh, aX, aY, 0) : nullptr;
    if (live && Engine::TileData(live) && Engine::TileDataSize(live) > 0) {
      aOut.assign(Engine::TileData(live), Engine::TileData(live) + Engine::TileDataSize(live));
    }
  }
  const auto saved = s_saved.find(key);
  if (saved != s_saved.end() && (aOut.empty() || (!saved->second.empty() && IsExported(aOut)))) {
    aOut = saved->second;
    return true;
  }
  return !aOut.empty();
}

// EditGame for an export: the edit is made to a copy.
std::string EditCopy(int32_t aX, int32_t aY, int aAgent, const std::function<std::string(navtile::Tile &)> &aEdit, navtile::Tile *aResult) {
  const CellKey key{aAgent, aX, aY};
  std::vector<uint8_t> bytes;
  const auto edited = s_offline->edited.find(key);
  if (edited != s_offline->edited.end()) {
    bytes = edited->second;
  } else if (!Original(aX, aY, aAgent, bytes)) {
    s_missing.insert(key);
  }
  if (bytes.empty()) {
    return "no layer-0 tile in this cell";
  }
  navtile::Tile tile;
  std::string error;
  if (!navtile::Parse(bytes, tile, error)) {
    return "the tile does not parse: " + error;
  }
  const std::string why = aEdit(tile);
  if (!why.empty()) {
    return why;
  }
  tile.header.userId = kExportedMark;
  navtile::BuildDerived(tile);
  const std::string fault = navtile::Validate(tile);
  if (!fault.empty()) {
    return "the edited tile is not sound: " + fault;
  }
  s_offline->edited[key] = navtile::Serialize(tile);
  if (aResult) {
    *aResult = std::move(tile);
  }
  return "";
}

// Applies an edit to the game's own tile in a cell, as that tile is now, and swaps the result in.
// Edits add up; the game's first bytes are kept to put back. aEdit returns "" when it changed
// the tile, else why not, and then nothing is swapped. Call with s_mutex held.
std::string EditGame(int32_t aX, int32_t aY, int aAgent, const std::function<std::string(navtile::Tile &)> &aEdit,
                     navtile::Tile *aResult = nullptr) {
  if (s_offline) {
    return EditCopy(aX, aY, aAgent, aEdit, aResult);
  }
  Engine::ExclusiveLock lock;
  void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
  if (!navmesh) {
    return "no navmesh: no world is loaded";
  }
  const void *live = Engine::TileAt(navmesh, aX, aY, 0);
  if (!live || !Engine::TileData(live) || Engine::TileDataSize(live) <= 0) {
    s_missing.insert({aAgent, aX, aY});
    return "no layer-0 tile in this cell";
  }
  auto mine = s_held.end();
  for (auto it = s_held.begin(); it != s_held.end(); ++it) {
    if (it->agent == aAgent && it->x == aX && it->y == aY && it->layer == 0 && Find(navmesh, *it) == live) {
      mine = it;
    }
  }
  const std::vector<uint8_t> current(Engine::TileData(live), Engine::TileData(live) + Engine::TileDataSize(live));
  const std::vector<uint8_t> original = mine != s_held.end() ? mine->original : current;
  navtile::Tile tile;
  std::string error;
  if (!navtile::Parse(current, tile, error)) {
    return "the tile does not parse: " + error;
  }
  const std::string why = aEdit(tile);
  if (!why.empty()) {
    return why;
  }
  navtile::BuildDerived(tile);
  const std::string fault = navtile::Validate(tile);
  if (!fault.empty()) {
    return "the edited tile is not sound: " + fault;
  }

  if (Engine::RemoveTile(navmesh, Engine::TileRef(navmesh, live)) & 0x80000000U) {
    return "removeTile of the game's tile failed";
  }
  if (mine != s_held.end()) {
    s_held.erase(mine);
  }
  uint64_t ref = 0;
  uint32_t status = AddBytes(navmesh, navtile::Serialize(tile), Held{nullptr, aAgent, aX, aY, 0, original, false}, ref);
  if (status & 0x80000000U) {
    status = AddBytes(navmesh, original, Held{nullptr, aAgent, aX, aY, 0, original, true}, ref);
    return status & 0x80000000U ? "addTile failed and the game's tile could not be put back" : "addTile of the edited tile failed; the game's tile is back";
  }
  if (aResult) {
    *aResult = std::move(tile);
  }
  return "";
}

} // namespace

std::string LinkVanilla(const navtile::Connection &aConnection, int aAgent) {
  std::lock_guard guard(s_mutex);
  const int32_t tx = static_cast<int32_t>(std::floor(aConnection.from.x / kTileSize));
  const int32_t ty = static_cast<int32_t>(std::floor(aConnection.from.y / kTileSize));
  navtile::Tile tile;
  const std::string why = EditGame(tx, ty, aAgent, [&](navtile::Tile &aTile) {
    navtile::AddConnection(aTile, aConnection);
    return std::string();
  }, &tile);
  if (!why.empty()) {
    return why;
  }
  char text[120];
  snprintf(text, sizeof(text), "ok tile (%d, %d) layer 0: %zu connections", tx, ty, tile.offMeshCons.size());
  return text;
}

std::string UnlinkGame(uint64_t aId, const navtile::GamePoint &aFrom, const navtile::GamePoint &aTo, int aAgent) {
  std::lock_guard guard(s_mutex);
  const auto cell = [](float aValue) { return static_cast<int32_t>(std::floor(aValue / kTileSize)); };
  const auto remove = [&](const navtile::GamePoint &aAt) {
    return EditGame(cell(aAt.x), cell(aAt.y), aAgent, [&](navtile::Tile &aTile) {
      return navtile::RemoveConnection(aTile, aId) ? std::string() : std::string("no such link");
    });
  };
  std::string why = remove(aFrom);
  if (why == "no such link" && (cell(aFrom.x) != cell(aTo.x) || cell(aFrom.y) != cell(aTo.y))) {
    why = remove(aTo);
  }
  return why.empty() ? "ok" : why;
}

std::string CutGame(const std::vector<navbuild::Area> &aCuts, int aAgent) {
  std::lock_guard guard(s_mutex);
  // Every cell a cut-out reaches, with a person's width to spare for cut-outs that grow by it.
  std::set<std::pair<int32_t, int32_t>> cells;
  for (const navbuild::Area &cut : aCuts) {
    if (cut.corners.size() < 3) {
      continue;
    }
    float minX = cut.corners[0].x, maxX = minX, minY = cut.corners[0].y, maxY = minY;
    for (const navtile::GamePoint &p : cut.corners) {
      minX = std::min(minX, p.x), maxX = std::max(maxX, p.x), minY = std::min(minY, p.y), maxY = std::max(maxY, p.y);
    }
    for (int32_t y = static_cast<int32_t>(std::floor((minY - 1) / kTileSize)); y <= static_cast<int32_t>(std::floor((maxY + 1) / kTileSize)); ++y) {
      for (int32_t x = static_cast<int32_t>(std::floor((minX - 1) / kTileSize)); x <= static_cast<int32_t>(std::floor((maxX + 1) / kTileSize)); ++x) {
        cells.insert({x, y});
      }
    }
  }
  navbuild::Settings settings;
  double total = 0;
  int tiles = 0;
  std::string problem;
  for (const auto &[x, y] : cells) {
    double removed = 0;
    const std::string why = EditGame(x, y, aAgent, [&](navtile::Tile &aTile) { return navbuild::CutTile(aTile, aCuts, settings, removed); });
    if (why.empty()) {
      total += removed;
      ++tiles;
    } else if (why != "nothing to cut there" && why != "no layer-0 tile in this cell") {
      problem = why;
    }
  }
  char text[200];
  if (!problem.empty() && tiles == 0) {
    snprintf(text, sizeof(text), "fail %s", problem.c_str());
  } else {
    snprintf(text, sizeof(text), "ok cut %.2f m2 from %d game tile(s)%s%s", total, tiles, problem.empty() ? "" : "; ", problem.c_str());
  }
  return text;
}

std::string FloorGame(const std::vector<navbuild::Area> &aAreas, int aAgent, std::set<std::pair<int, int>> &aMerged,
                      std::vector<std::string> &aIssues) {
  std::lock_guard guard(s_mutex);
  navbuild::Settings settings;
  std::vector<navbuild::Area> floors;
  std::copy_if(aAreas.begin(), aAreas.end(), std::back_inserter(floors), [](const navbuild::Area &a) { return !a.paintOnly; });

  // Which of them are platforms or stairs over the game's floor. The tiles are only read here.
  std::map<std::pair<int, int>, navtile::Tile> seen;
  for (navbuild::Area &area : floors) {
    area.raised = navbuild::IsRaised(area, [&](const navtile::GamePoint &aPoint) {
      const std::pair<int, int> key{static_cast<int>(std::floor(aPoint.x / navtile::kCellSize)), static_cast<int>(std::floor(aPoint.y / navtile::kCellSize))};
      if (!seen.count(key)) {
        navtile::Tile &copy = seen[key];
        EditGame(key.first, key.second, aAgent, [&](navtile::Tile &aTile) {
          copy = aTile;
          return std::string("only read");
        });
      }
      return navbuild::HeightsAt(seen[key], aPoint);
    });
  }
  const auto cells = navbuild::FloorsByCell(floors, settings, aIssues);

  // Floors that also change what is there, the last drawn first so that it wins. The whole outline
  // counts: a strip left at its edge is one an NPC can still walk along.
  std::vector<navbuild::Area> painting;
  for (auto it = aAreas.rbegin(); it != aAreas.rend(); ++it) {
    if (it->cutOut || it->repaint) {
      painting.push_back(*it);
      painting.back().shrinkEdges = it->cutOut && it->shrinkEdges;
    }
  }
  const auto paint = navbuild::PaintsByCell(painting, settings);

  std::set<std::pair<int, int>> keys;
  for (const auto &entry : cells) {
    keys.insert(entry.first);
  }
  for (const auto &entry : paint) {
    keys.insert(entry.first);
  }
  static const std::vector<navbuild::FloorTri> kNone;
  double total = 0, changed = 0;
  for (const auto &key : keys) {
    const auto floorAt = cells.find(key);
    const auto paintAt = paint.find(key);
    const std::vector<navbuild::FloorTri> &floor = floorAt == cells.end() ? kNone : floorAt->second;
    double added = 0, painted = 0;
    const std::string why = EditGame(key.first, key.second, aAgent, [&](navtile::Tile &aTile) {
      const std::string merged = navbuild::MergeFloor(aTile, floor, settings, added);
      if (paintAt == paint.end()) {
        return merged;
      }
      const std::string painting = navbuild::PaintTile(aTile, paintAt->second, settings, painted);
      return painting.empty() ? painting : merged;
    });
    if (why.empty()) {
      total += added;
      changed += painted;
      aMerged.insert(key);
    } else if (why == "the tile already has floor everywhere this one would go") {
      // Nothing to add here, and nothing to build beside it either.
      aMerged.insert(key);
    } else if (why != "no layer-0 tile in this cell") {
      aIssues.push_back("Floor in cell " + std::to_string(key.first) + ", " + std::to_string(key.second) +
                        " could not be joined to the game's navmesh (" + why + ") and was built beside it.");
    }
  }
  char text[200];
  snprintf(text, sizeof(text), "%.2f m2 of floor joined to the game's navmesh in %zu tile(s)", total, aMerged.size());
  std::string out = text;
  if (changed > 0) {
    snprintf(text, sizeof(text), ", and %.2f m2 of floor already there changed", changed);
    out += text;
  }
  return out;
}

std::string Add(navtile::Tile aTile, int aAgent, int aFirstLayer) {
  std::lock_guard guard(s_mutex);
  Engine::ExclusiveLock lock;
  void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
  if (!navmesh) {
    return "no navmesh: no world is loaded";
  }
  int layer = aFirstLayer;
  while (layer <= kMaxLayer && Engine::TileAt(navmesh, aTile.header.x, aTile.header.y, layer)) {
    ++layer;
  }
  if (layer > kMaxLayer) {
    return "no free layer in this cell";
  }
  aTile.header.layer = layer;
  navtile::BuildDerived(aTile);
  const std::string fault = navtile::Validate(aTile);
  if (!fault.empty()) {
    return "tile is not sound: " + fault;
  }
  const std::vector<uint8_t> bytes = navtile::Serialize(aTile);
  Held held{std::make_unique<uint8_t[]>(bytes.size()), aAgent, aTile.header.x, aTile.header.y, layer};
  std::memcpy(held.buffer.get(), bytes.data(), bytes.size());

  uint64_t ref = 0;
  const uint32_t status = Engine::AddTile(navmesh, held.buffer.get(), static_cast<int32_t>(bytes.size()), &ref);
  if (status & 0x80000000U) {
    char text[64];
    snprintf(text, sizeof(text), "addTile failed, status 0x%08X", status);
    return text;
  }
  s_held.push_back(std::move(held));
  char text[160];
  snprintf(text, sizeof(text), "ok tile (%d, %d) layer %d, %zu bytes, %zu polygons, ref 0x%llX", aTile.header.x,
           aTile.header.y, layer, bytes.size(), aTile.polys.size(), static_cast<unsigned long long>(ref));
  return text;
}

std::string RemoveAll() {
  std::lock_guard guard(s_mutex);
  s_builtBytes.clear();
  int removed = 0, gone = 0, failed = 0, restored = 0;
  {
    Engine::ExclusiveLock lock;
    std::vector<Held> standIns;
    for (auto it = s_held.begin(); it != s_held.end();) {
      void *navmesh = lock.Held() ? Engine::Navmesh(it->agent) : nullptr;
      const void *tile = navmesh ? Find(navmesh, *it) : nullptr;
      if (!tile) {
        ++gone; // not in any live mesh, so nothing points at the buffer
        it = s_held.erase(it);
        continue;
      }
      if (it->standIn) {
        ++it;
        continue;
      }
      const uint32_t status = Engine::RemoveTile(navmesh, Engine::TileRef(navmesh, tile));
      if (status & 0x80000000U) {
        ++failed; // still in the mesh: the buffer has to stay
        ++it;
        continue;
      }
      ++removed;
      if (!it->original.empty()) {
        Held standIn{std::make_unique<uint8_t[]>(it->original.size()), it->agent, it->x, it->y, it->layer, it->original, true};
        std::memcpy(standIn.buffer.get(), it->original.data(), it->original.size());
        uint64_t ref = 0;
        const uint32_t back = Engine::AddTile(navmesh, standIn.buffer.get(), static_cast<int32_t>(it->original.size()), &ref);
        if (back & 0x80000000U) {
          ++failed;
        } else {
          ++restored;
          standIns.push_back(std::move(standIn));
        }
      }
      it = s_held.erase(it);
    }
    for (Held &standIn : standIns) {
      s_held.push_back(std::move(standIn));
    }
  }
  char text[120];
  snprintf(text, sizeof(text), "%s removed %d, game tiles put back %d, already gone %d, failed %d",
           failed == 0 ? "ok" : "fail", removed, restored, gone, failed);
  return text;
}

namespace {

// Takes every built tile out of the mesh. The caller holds s_mutex and the navigation lock.
int DropBuilt(const Engine::ExclusiveLock &aLock) {
  int failed = 0;
  for (auto it = s_held.begin(); it != s_held.end();) {
    if (!it->built) {
      ++it;
      continue;
    }
    void *navmesh = aLock.Held() ? Engine::Navmesh(it->agent) : nullptr;
    const void *tile = navmesh ? Find(navmesh, *it) : nullptr;
    if (tile && (Engine::RemoveTile(navmesh, Engine::TileRef(navmesh, tile)) & 0x80000000U)) {
      ++failed; // still in the mesh: the buffer has to stay
      ++it;
      continue;
    }
    it = s_held.erase(it);
  }
  return failed;
}

} // namespace

std::string ReplaceBuilt(std::vector<navtile::Tile> aTiles, int aAgent) {
  std::lock_guard guard(s_mutex);
  if (s_offline) {
    for (navtile::Tile &tile : aTiles) {
      tile.header.layer = 1;
      s_offline->built.push_back(navtile::Serialize(tile));
    }
    return "ok " + std::to_string(aTiles.size()) + " tiles for the export";
  }
  Engine::ExclusiveLock lock;
  void *navmesh = lock.Held() ? Engine::Navmesh(aAgent) : nullptr;
  if (!navmesh) {
    return "no navmesh: no world is loaded";
  }
  int failed = DropBuilt(lock);
  s_builtBytes.clear();
  int added = 0;
  for (navtile::Tile &tile : aTiles) {
    int layer = 1;
    while (layer <= kMaxLayer && Engine::TileAt(navmesh, tile.header.x, tile.header.y, layer)) {
      ++layer;
    }
    if (layer > kMaxLayer) {
      ++failed;
      continue;
    }
    tile.header.layer = layer;
    std::vector<uint8_t> bytes = navtile::Serialize(tile);
    Held held;
    held.buffer = std::make_unique<uint8_t[]>(bytes.size());
    held.agent = aAgent;
    held.x = tile.header.x, held.y = tile.header.y, held.layer = layer;
    held.built = true;
    std::memcpy(held.buffer.get(), bytes.data(), bytes.size());
    uint64_t ref = 0;
    if (Engine::AddTile(navmesh, held.buffer.get(), static_cast<int32_t>(bytes.size()), &ref) & 0x80000000U) {
      ++failed;
      continue;
    }
    s_held.push_back(std::move(held));
    s_builtBytes.push_back(std::move(bytes));
    ++added;
  }
  char text[96];
  snprintf(text, sizeof(text), "%s %d tiles in the live mesh, %d failed", failed == 0 ? "ok" : "fail", added, failed);
  return text;
}

std::string RemoveBuilt() {
  std::lock_guard guard(s_mutex);
  Engine::ExclusiveLock lock;
  const int failed = DropBuilt(lock);
  s_builtBytes.clear();
  return failed == 0 ? "ok" : "fail: " + std::to_string(failed) + " tiles would not leave the mesh";
}

std::string RestoreGame() {
  std::lock_guard guard(s_mutex);
  s_missing.clear();
  if (s_offline) {
    s_offline->edited.clear();
    s_offline->built.clear();
    return "ok";
  }
  int restored = 0, failed = 0;
  Engine::ExclusiveLock lock;
  std::vector<Held> standIns;
  for (auto it = s_held.begin(); it != s_held.end();) {
    const bool edited = it->layer == 0 && !it->standIn && !it->built && !it->original.empty();
    void *navmesh = edited && lock.Held() ? Engine::Navmesh(it->agent) : nullptr;
    const void *tile = navmesh ? Find(navmesh, *it) : nullptr;
    if (!tile) {
      ++it;
      continue;
    }
    if (Engine::RemoveTile(navmesh, Engine::TileRef(navmesh, tile)) & 0x80000000U) {
      ++failed;
      ++it;
      continue;
    }
    Held standIn{std::make_unique<uint8_t[]>(it->original.size()), it->agent, it->x, it->y, it->layer, it->original, true};
    standIn.size = it->original.size();
    std::memcpy(standIn.buffer.get(), it->original.data(), it->original.size());
    uint64_t ref = 0;
    if (Engine::AddTile(navmesh, standIn.buffer.get(), static_cast<int32_t>(it->original.size()), &ref) & 0x80000000U) {
      ++failed;
    } else {
      ++restored;
      standIns.push_back(std::move(standIn));
    }
    it = s_held.erase(it);
  }
  for (Held &standIn : standIns) {
    s_held.push_back(std::move(standIn));
  }
  char text[100];
  snprintf(text, sizeof(text), "%s game tiles put back %d, failed %d", failed == 0 ? "ok" : "fail", restored, failed);
  return text;
}

std::vector<GameTile> EditedGameTiles() {
  std::lock_guard guard(s_mutex);
  std::vector<GameTile> out;
  if (s_offline) {
    for (const auto &[key, bytes] : s_offline->edited) {
      out.push_back({std::get<0>(key), std::get<1>(key), std::get<2>(key), bytes});
    }
    return out;
  }
  for (const Held &held : s_held) {
    if (held.layer == 0 && !held.standIn && !held.built && !held.original.empty() && held.size > 0) {
      out.push_back({held.agent, held.x, held.y, std::vector<uint8_t>(held.buffer.get(), held.buffer.get() + held.size)});
    }
  }
  return out;
}

std::vector<std::vector<uint8_t>> BuiltBytes() {
  std::lock_guard guard(s_mutex);
  return s_offline ? s_offline->built : s_builtBytes;
}

void SetOffline(bool aOn) {
  std::lock_guard guard(s_mutex);
  s_offline = aOn ? std::make_unique<Offline>() : nullptr;
}

void Save(const GameTile &aTile) {
  std::lock_guard guard(s_mutex);
  s_saved[{aTile.agent, aTile.x, aTile.y}] = aTile.bytes;
}

std::vector<GameTile> Originals(bool &aExported) {
  std::lock_guard guard(s_mutex);
  std::vector<GameTile> out;
  aExported = false;
  for (const Held &held : s_held) {
    if (held.layer != 0 || held.built || held.original.empty()) {
      continue;
    }
    // One that an exported mod brought is not the game's.
    if (IsExported(held.original)) {
      aExported = true;
    } else {
      out.push_back({held.agent, held.x, held.y, held.original});
    }
  }
  return out;
}

std::vector<GameTile> Missing() {
  std::lock_guard guard(s_mutex);
  std::vector<GameTile> out;
  for (const CellKey &key : s_missing) {
    out.push_back({std::get<0>(key), std::get<1>(key), std::get<2>(key), {}});
  }
  return out;
}

std::set<const uint8_t *> OwnedBuffers() {
  std::lock_guard guard(s_mutex);
  std::set<const uint8_t *> out;
  for (const Held &held : s_held) {
    out.insert(held.buffer.get());
  }
  return out;
}

std::string Status() {
  std::lock_guard guard(s_mutex);
  int live = 0;
  {
    Engine::ExclusiveLock lock;
    for (const Held &held : s_held) {
      void *navmesh = lock.Held() ? Engine::Navmesh(held.agent) : nullptr;
      if (navmesh && Find(navmesh, held)) {
        ++live;
      }
    }
  }
  char text[96];
  snprintf(text, sizeof(text), "held %zu, in the live mesh %d", s_held.size(), live);
  return text;
}

} // namespace LiveTiles
