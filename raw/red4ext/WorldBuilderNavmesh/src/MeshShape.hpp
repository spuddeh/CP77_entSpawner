// The triangles of a mesh the game has loaded.
#pragma once

#include <string>
#include <vector>

namespace MeshShape {

// Reads the closest level of detail of a mesh that is loaded now, as nine numbers a triangle in the mesh's own space.
// "ok <triangles>", or "fail <why>".
std::string Read(const char *aPath, std::vector<float> &aOut);

// How far along a ray the mesh is, in its own space: a share of the direction's length, -1 when it is missed and -2 when its
// shape could not be read. Shapes are kept, the ones used last, up to 64 MB of them.
float Cast(const char *aPath, const float aOrigin[3], const float aDirection[3]);

// A mesh in the world: where it is and its axes, each as long as its size.
struct Placed {
  std::string path;
  double at[3], x[3], y[3], z[3];
  // For StartOver: what it is called in the answer, and the only places it is asked about.
  int number = 0;
  std::vector<size_t> over;
};

// Floor as cells on a grid: x, y, z in the world for each.
struct Cells {
  double step = 0;
  std::vector<double> places;
};

// Starts looking for the places to stand on some meshes, taken as one thing, and answers the number to ask Answer by. For each:
//   1 for stairs or 0, its area, the corners n, 3 n numbers,
//   the holes n, for each its corners n and 3 n numbers,
//   the boxes n, for each its middle, right and forward, half its size along right, forward and up, and 1 for stairs or 0.
// Places are from the first mesh's.
int StartSurfaces(const std::vector<Placed> &aMeshes);

// The same for which cells some meshes block, see meshshape::FindBlocked. Cells are x, y, z in the world. One number a cell.
int StartBlocked(const std::vector<Placed> &aMeshes, std::vector<double> aCells, double aStep, double aLow, double aTall, double aTop);

// The same for which meshes have some of them over which floors, from aLow to aTop over it. A mesh's number and a floor's place in
// aCells, counted from 0, for each such pair.
int StartOver(const std::vector<Placed> &aMeshes, std::vector<Cells> aCells, double aLow, double aTop);

// Called every frame until it is done: meshes are read a few at a time, and the rest is done away from the game's own thread.
// {0} until then, {-1} for a number that is not known, and once 1, the meshes left out n, which ones, and what was found.
std::vector<float> Answer(int aNumber);

// "shapes <n>, <n> MB, unread <n>"
std::string Status();

} // namespace MeshShape
