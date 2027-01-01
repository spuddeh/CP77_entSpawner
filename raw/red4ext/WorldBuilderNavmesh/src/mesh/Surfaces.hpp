// The places on a mesh where a person can stand, and the stairs between them. No game or SDK dependency.
#pragma once

#include <string>
#include <vector>

namespace meshshape {

struct Point {
  double x = 0, y = 0, z = 0;
};

// Collision for something to stand on. The axes are one metre long.
struct Slab {
  Point middle, right, forward;
  double half[3] = {0, 0, 0}; // along right, forward and up
  bool stairs = false;
};

struct Surface {
  bool stairs = false;
  std::vector<Point> corners;            // counter-clockwise from above
  std::vector<std::vector<Point>> holes; // what stands on it or goes through it
  std::vector<bool> holesClear;          // for each hole, whether its outline keeps a person's width already
  std::vector<Slab> slabs;
  double area = 0; // on plan, square metres
};

// Finds them from triangles in the world, nine numbers each, with their front counter-clockwise. Stairs come first, then
// floors from the smallest up, as an earlier floor is cut out of a later one when tiles are built. The outline of a floor keeps
// half a person's width from what is solid beside it, and less where there is no other way through. Its slabs do not.
std::vector<Surface> FindSurfaces(const std::vector<double> &aTriangles);

// Which cells something solid is over. Cells are x, y and the height of the floor, three numbers each, on a grid with sides of
// aStep. 2 for one with something between aTall and aTop over its floor, 1 for one with something from aLow up, and 0 for none.
// The inside of something closed counts as solid.
std::vector<float> FindBlocked(const std::vector<double> &aTriangles, const std::vector<double> &aCells, double aStep, double aLow, double aTall,
                               double aTop);

} // namespace meshshape
