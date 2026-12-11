// The live navmesh round a point, sorted into groups a viewer can draw.
#pragma once

#include <array>
#include <string>
#include <vector>

namespace View {

struct P3 {
  float x, y, z; // game space
};

// How the polygons are sorted into groups.
enum class Mode { Area = 0, Layer = 1, Tile = 2, Island = 3 };

struct Group {
  std::string key;        // what the group is, e.g. "area:4", "layer:1", "tool", "tile:18,-20,0", "island:2"
  std::vector<P3> outer;  // line pairs: edges with nothing beyond them
  std::vector<P3> inner;  // line pairs: edges shared by two polygons, and portals between tiles
  std::vector<P3> fill;   // triangle corner triples
  int polys = 0;
};

struct Build {
  std::vector<Group> groups;
  std::vector<P3> links;               // line pairs, start then end
  std::vector<std::string> linkTexts;  // one per pair
  std::vector<P3> labels;
  std::vector<std::string> labelTexts; // one per label
  std::string summary;
};

// Reads every tile within aRadius of the centre (and aHeight above or below it) for an agent size.
// With aBias above 0 every point is moved toward aEye by that share of its distance (at least
// 1 cm): a depth-tested drawer needs it, because the game jitters its depth buffer each frame and
// a line lying on a surface otherwise wins and loses the depth test on alternate frames.
Build Make(const P3 &aCenter, float aRadius, float aHeight, int aAgent, Mode aMode, const P3 &aEye, float aBias);

// What is under a point: tile, layer, polygon, area, flags, type and whose tile it is. One line.
std::string Probe(const P3 &aPoint, int aAgent);

// The navmesh at many points at once: for each the height nearest its own within 2 m, or kNoHeight,
// and its area.
inline constexpr float kNoHeight = -100000.0F;
std::vector<float> Heights(const std::vector<P3> &aPoints, int aAgent);

// How much floor can be walked to from each point. For each point two numbers: the size in square
// metres of all the floor joined to the navmesh nearest it, within aReach in height, and a number
// for that floor, -1 with no navmesh there. Then one more: the size of the largest within aRadius.
std::vector<float> Islands(const std::vector<P3> &aPoints, const P3 &aCenter, float aRadius, float aReach, int aAgent);

// The edges of the navmesh near a point that nothing is across, as pairs of ends.
std::vector<P3> Border(const P3 &aCenter, float aRadius, float aHeight, int aAgent);

// The off-mesh link of an area (-1 for any) whose middle is nearest a point, within aRadius on plan
// and 1.5 m in height: its area, flags and id, or "none".
std::string LinkNear(const P3 &aPoint, float aRadius, int aArea, int aAgent);

// Every off-mesh link in the game's own tiles that comes within aRadius of a point, the nearest
// first: "id|area|two-way|from x|y|z|to x|y|z".
std::vector<std::string> LinksNear(const P3 &aPoint, float aRadius, int aAgent);

} // namespace View