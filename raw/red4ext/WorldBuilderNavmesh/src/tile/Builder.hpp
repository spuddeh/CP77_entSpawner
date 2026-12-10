// Turns authored floors, cut-outs and links into navmesh tiles.
#pragma once

#include "Tile.hpp"

#include <string>
#include <vector>

namespace navbuild {

// A floor NPCs can walk, or a hole cut out of the floors near its own height.
struct Area {
  std::string name;
  std::vector<navtile::GamePoint> corners; // in order round the outline, either way
  bool cutOut = false;
  uint8_t areaId = 3;      // the surface, for a floor
  bool shrinkEdges = true; // move the outline by the agent's radius: a floor in, a cut-out out
};

// A connection between two places no floor joins.
struct Link {
  std::string name;
  navtile::GamePoint from{}, to{};
  bool twoWay = true;
  float radius = 0.5F;
  uint8_t areaId = 3;
  uint64_t id = 0;
};

struct Settings {
  float agentRadius = 0.3F;
  float agentHeight = 1.8F;
  float agentClimb = 0.6F;
};

struct Result {
  std::vector<navtile::Tile> tiles; // layer 0 in each header; derived blocks built
  std::vector<std::string> issues;  // one line per thing that was left out or changed, for the user
  int polygons = 0;
  int links = 0;
};

// Floors are shrunk, cut, triangulated and split on the cell grid; each cell that ends up with
// floor becomes one tile. A cut-out, and an earlier floor, only cuts floor within
// kSameFloorHeight of its own height, so one storey does not cut the storey above it.
Result Build(const std::vector<Area> &aAreas, const std::vector<Link> &aLinks, const Settings &aSettings);

// Floors closer in height than this are one floor where they overlap.
inline constexpr double kSameFloorHeight = 1.0;

} // namespace navbuild
