// Builds one rectangular floor with a two-way link and writes each tile to a file.
// navbuild_rect <out folder> <layer> <x0> <y0> <x1> <y1> <z> <linkToX> <linkToY> <linkToZ> <linkId>
#include "../src/tile/Builder.hpp"

#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <string>

int main(int argc, char **argv) {
  if (argc != 12) {
    std::printf("usage: navbuild_rect <out folder> <layer> <x0> <y0> <x1> <y1> <z> <linkToX> <linkToY> <linkToZ> <linkId>\n");
    return 2;
  }
  const auto f = [&](int aIndex) { return std::strtof(argv[aIndex], nullptr); };
  navbuild::Area floor;
  floor.name = "floor";
  floor.corners = {{f(3), f(4), f(7)}, {f(5), f(4), f(7)}, {f(5), f(6), f(7)}, {f(3), f(6), f(7)}};
  navbuild::Link link;
  link.name = "link";
  link.from = {(f(3) + f(5)) / 2, (f(4) + f(6)) / 2, f(7)};
  link.to = {f(8), f(9), f(10)};
  link.id = std::strtoull(argv[11], nullptr, 10);

  navbuild::Result result = navbuild::Build({floor}, {link}, navbuild::Settings{});
  for (const std::string &issue : result.issues) {
    std::printf("issue: %s\n", issue.c_str());
  }
  int index = 0;
  for (navtile::Tile &tile : result.tiles) {
    tile.header.layer = std::atoi(argv[2]);
    const std::vector<uint8_t> bytes = navtile::Serialize(tile);
    const std::string path = std::string(argv[1]) + "/tile_" + std::to_string(index++) + ".bin";
    std::ofstream(path, std::ios::binary).write(reinterpret_cast<const char *>(bytes.data()), static_cast<std::streamsize>(bytes.size()));
    std::printf("tile (%d, %d) layer %d, %zu bytes, %zu polygons -> %s\n", tile.header.x, tile.header.y, tile.header.layer, bytes.size(),
                tile.polys.size(), path.c_str());
  }
  return result.tiles.empty() ? 1 : 0;
}
