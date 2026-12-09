// Writes one test tile to a file: a flat square with an off-mesh connection down to a point.
// navtile_slab <out.bin> <layer> <cx> <cy> <cz> <half> <linkX> <linkY> <linkZ> <twoWay 0|1> <linkId>
#include "../src/tile/Tile.hpp"

#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <string>

int main(int argc, char **argv) {
  if (argc != 12) {
    std::printf("usage: navtile_slab <out.bin> <layer> <cx> <cy> <cz> <half> <linkX> <linkY> <linkZ> <twoWay 0|1> <linkId>\n");
    return 2;
  }
  navtile::SlabSpec spec;
  spec.center = {std::strtof(argv[3], nullptr), std::strtof(argv[4], nullptr), std::strtof(argv[5], nullptr)};
  spec.half = std::strtof(argv[6], nullptr);
  spec.link = true;
  spec.linkTo = {std::strtof(argv[7], nullptr), std::strtof(argv[8], nullptr), std::strtof(argv[9], nullptr)};
  spec.twoWay = std::atoi(argv[10]) != 0;
  spec.linkId = std::strtoull(argv[11], nullptr, 10);

  navtile::Tile tile;
  std::string error;
  if (!navtile::MakeSlab(spec, tile, error)) {
    std::printf("no tile: %s\n", error.c_str());
    return 1;
  }
  tile.header.layer = std::atoi(argv[2]);
  navtile::BuildDerived(tile);
  const std::string fault = navtile::Validate(tile);
  if (!fault.empty()) {
    std::printf("tile is not sound: %s\n", fault.c_str());
    return 1;
  }
  const std::vector<uint8_t> bytes = navtile::Serialize(tile);
  std::ofstream(argv[1], std::ios::binary).write(reinterpret_cast<const char *>(bytes.data()), static_cast<std::streamsize>(bytes.size()));
  std::printf("tile (%d, %d) layer %d, %zu bytes, %zu polygons\n", tile.header.x, tile.header.y, tile.header.layer, bytes.size(),
              tile.polys.size());
  return 0;
}
