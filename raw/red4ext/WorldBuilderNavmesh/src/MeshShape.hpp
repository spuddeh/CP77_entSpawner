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
};

// Starts looking for the places to stand on some meshes, taken as one thing, away from the game's own thread. 0 while one of
// them is loading, -1 when one could not be read, and otherwise the number to ask Surfaces by.
int StartSurfaces(const std::vector<Placed> &aMeshes);

// {0} while it is being worked out, {-1} for a number that is not known, and otherwise 1 and then for each surface:
//   1 for stairs or 0, its area, the corners n, 3 n numbers,
//   the holes n, for each its corners n and 3 n numbers,
//   the boxes n, for each its middle, right and forward, half its size along right, forward and up, and 1 for stairs or 0.
// Places are from the origin StartSurfaces took: the first mesh's. An answer is given once.
std::vector<float> Surfaces(int aNumber);

// "shapes <n>, <n> MB, unread <n>"
std::string Status();

} // namespace MeshShape
