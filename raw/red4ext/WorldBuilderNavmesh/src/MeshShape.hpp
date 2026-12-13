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

// "shapes <n>, <n> MB, unread <n>"
std::string Status();

} // namespace MeshShape
