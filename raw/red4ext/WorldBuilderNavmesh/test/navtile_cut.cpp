// Cuts a round hole out of one tile: every ground polygon whose middle is within a radius of a
// point goes. Writes the tile back as the game loads it.
// usage: navtile_cut <in.bin> <out.bin> <x> <y> <radius>
#include "tile/Tile.hpp"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>
#include <vector>

int main(int argc, char **argv) {
  if (argc < 6) {
    std::printf("usage: navtile_cut <in.bin> <out.bin> <x> <y> <radius>\n");
    return 2;
  }
  std::ifstream in(argv[1], std::ios::binary);
  const std::vector<uint8_t> bytes((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
  const double x = std::atof(argv[3]), y = std::atof(argv[4]), radius = std::atof(argv[5]);

  navtile::Tile tile;
  std::string error;
  if (!navtile::Parse(bytes, tile, error)) {
    std::printf("cannot read %s: %s\n", argv[1], error.c_str());
    return 1;
  }
  const int32_t before = tile.header.polyCount;
  const int32_t cut = navtile::CutPolys(tile, [&](const navtile::Tile &aTile, const navtile::Poly &aPoly) {
    double cx = 0, cy = 0;
    for (int j = 0; j < 3; ++j) {
      cx += aTile.verts[aPoly.verts[j]].x / 3.0;
      cy += aTile.verts[aPoly.verts[j]].y / 3.0;
    }
    return std::hypot(cx - x, cy - y) <= radius;
  });
  navtile::BuildDerived(tile);
  const std::string fault = navtile::Validate(tile);
  if (!fault.empty()) {
    std::printf("the cut tile is not sound: %s\n", fault.c_str());
    return 1;
  }
  const std::vector<uint8_t> out = navtile::Serialize(tile);
  std::ofstream(argv[2], std::ios::binary).write(reinterpret_cast<const char *>(out.data()), static_cast<std::streamsize>(out.size()));
  std::printf("cut %d of %d polygons; %zu bytes\n", cut, before, out.size());
  return 0;
}
