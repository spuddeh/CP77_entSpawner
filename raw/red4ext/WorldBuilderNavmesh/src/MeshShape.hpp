// The triangles of a mesh the game has loaded.
#pragma once

#include <string>
#include <vector>

namespace MeshShape {

// Reads the closest level of detail of a mesh that is loaded now, as nine numbers a triangle in the mesh's own space.
// "ok <triangles>", or "fail <why>".
std::string Read(const char *aPath, std::vector<float> &aOut);

} // namespace MeshShape
