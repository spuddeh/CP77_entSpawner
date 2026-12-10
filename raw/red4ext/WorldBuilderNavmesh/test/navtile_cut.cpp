// Cuts a square hole out of one tile along the square's edges and writes the tile back as the
// game loads it. Prints the floor area before and after, and how many edges have no neighbour.
// usage: navtile_cut <in.bin> <out.bin> <x> <y> <half side> [z]
#include "tile/Builder.hpp"
#include "tile/Tile.hpp"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>
#include <vector>

namespace {

double FloorArea(const navtile::Tile &aTile, int &aOpenEdges) {
  double area = 0;
  aOpenEdges = 0;
  for (const navtile::Poly &p : aTile.polys) {
    if (p.Type() == 1) {
      continue;
    }
    const navtile::Vert &a = aTile.verts[p.verts[0]], &b = aTile.verts[p.verts[1]], &c = aTile.verts[p.verts[2]];
    area += std::fabs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2;
    for (int j = 0; j < 3; ++j) {
      aOpenEdges += p.neis[j] == 0 ? 1 : 0;
    }
  }
  return area;
}

} // namespace

int main(int argc, char **argv) {
  if (argc < 6) {
    std::printf("usage: navtile_cut <in.bin> <out.bin> <x> <y> <half side> [z]\n");
    return 2;
  }
  std::ifstream in(argv[1], std::ios::binary);
  const std::vector<uint8_t> bytes((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
  const float x = static_cast<float>(std::atof(argv[3])), y = static_cast<float>(std::atof(argv[4]));
  const float half = static_cast<float>(std::atof(argv[5]));

  navtile::Tile tile;
  std::string error;
  if (!navtile::Parse(bytes, tile, error)) {
    std::printf("cannot read %s: %s\n", argv[1], error.c_str());
    return 1;
  }
  // With no height given, the height of the floor nearest the square's middle.
  float z = 0;
  if (argc > 6) {
    z = static_cast<float>(std::atof(argv[6]));
  } else {
    double best = 1e30;
    for (const navtile::Vert &v : tile.verts) {
      const double d = std::hypot(v.x - x, v.y - y);
      if (d < best) {
        best = d;
        z = v.up;
      }
    }
  }

  int openBefore = 0, openAfter = 0;
  const double before = FloorArea(tile, openBefore);
  const size_t polysBefore = tile.polys.size(), linksBefore = tile.offMeshCons.size();

  navbuild::Area cut;
  cut.name = "cut";
  cut.cutOut = true;
  cut.shrinkEdges = false;
  cut.corners = {{x - half, y - half, z}, {x + half, y - half, z}, {x + half, y + half, z}, {x - half, y + half, z}};
  double removed = 0;
  const std::string fault = navbuild::CutTile(tile, {cut}, navbuild::Settings{}, removed);
  if (!fault.empty()) {
    std::printf("not cut: %s\n", fault.c_str());
    return 1;
  }
  const double after = FloorArea(tile, openAfter);
  const std::vector<uint8_t> out = navtile::Serialize(tile);
  std::ofstream(argv[2], std::ios::binary).write(reinterpret_cast<const char *>(out.data()), static_cast<std::streamsize>(out.size()));
  std::printf("floor %.2f -> %.2f m2 (removed %.2f, the square is %.2f); polygons %zu -> %zu; links %zu -> %zu; edges with no neighbour %d -> %d; %zu bytes\n",
              before, after, removed, 4.0 * half * half, polysBefore, tile.polys.size(), linksBefore, tile.offMeshCons.size(), openBefore,
              openAfter, out.size());
  return 0;
}
