// Turns authored floors, cut-outs and links into navmesh tiles.
#pragma once

#include "Tile.hpp"

#include <functional>
#include <map>
#include <set>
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
  bool repaint = false;   // a floor also changes the surface of floor already there
  bool paintOnly = false; // it adds no floor: it only changes the surface of what is there
  bool raised = false;    // a platform or stairs over a tile's floor, see IsRaised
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
  bool tidy = true; // undo the needless splits that putting floors together makes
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
// aSkip names cells to leave out: the ones whose floor went into an existing tile instead.
Result Build(const std::vector<Area> &aAreas, const std::vector<Link> &aLinks, const Settings &aSettings,
             const std::set<std::pair<int, int>> *aSkip = nullptr);

// One triangle of floor, counter-clockwise or not, with its corners' heights.
struct FloorTri {
  double x[3], y[3], z[3];
  uint8_t areaId;
  bool raised;
};

// The areas' floors as triangles per cell, as Build would put them in tiles: shrunk, cut by the
// cut-outs and split on the cell grid.
std::map<std::pair<int, int>, std::vector<FloorTri>> FloorsByCell(const std::vector<Area> &aAreas, const Settings &aSettings,
                                                                  std::vector<std::string> &aIssues);

// The heights of a tile's floor at a place, the layers drones fly along left out.
std::vector<double> HeightsAt(const navtile::Tile &aTile, const navtile::GamePoint &aPoint);

// Whether a floor stands over the one that is there: a corner is kRaised or more above the floor nearest
// it. aHeights gives the heights of the floor at a place. A floor drawn on uneven ground has its
// corners on the ground, so it is not raised.
bool IsRaised(const Area &aArea, const std::function<std::vector<double>(const navtile::GamePoint &)> &aHeights);

// Adds floor to an existing tile wherever the tile has none at that height, joined to the floor
// it meets, and keeps the tile's links. Raised floor goes in at its own height, and takes away the
// tile's floor under it where a person has no room to stand. Returns "" and the square metres added, or why nothing
// was done; the tile is then untouched.
std::string MergeFloor(navtile::Tile &aTile, const std::vector<FloorTri> &aFloor, const Settings &aSettings, double &aAdded);

// The area id of a place PaintTile leaves as it is.
inline constexpr uint8_t kNoPaint = 0xFF;

// The areas as PaintTile takes them, by cell: cut-outs first, as places to leave, then the floors in
// the order given.
std::map<std::pair<int, int>, std::vector<FloorTri>> PaintsByCell(const std::vector<Area> &aAreas, const Settings &aSettings);

// Gives a tile's floor the surface of the painted triangles that cover it at its height. The floor
// keeps its shape and heights; a polygon is split along the edge of the paint. Where two painted
// triangles overlap the first wins. Returns "" and the square metres changed, or why nothing was
// done; the tile is then untouched.
std::string PaintTile(navtile::Tile &aTile, const std::vector<FloorTri> &aPaint, const Settings &aSettings, double &aPainted);

// Cuts cut-outs out of an existing tile's floor: every polygon is kept less the parts inside a
// cut-out near its own height, and the tile's links stay. Returns "" and the square metres
// removed, or why nothing was done; the tile is then untouched.
std::string CutTile(navtile::Tile &aTile, const std::vector<Area> &aCuts, const Settings &aSettings, double &aRemoved);

// Floors closer in height than this are one floor where they overlap.
inline constexpr double kSameFloorHeight = 1.0;

// A floor with a corner this far above the one that is there is raised.
inline constexpr double kRaised = 0.3;

// Raised floor and the one under it are joined along the line where they are this far apart, so stairs run down
// to their first step.
inline constexpr double kJoin = 0.05;

} // namespace navbuild
