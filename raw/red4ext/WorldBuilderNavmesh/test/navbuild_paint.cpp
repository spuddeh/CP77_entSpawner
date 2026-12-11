// Paints outlines from files over a flat tile and prints how many polygons it comes out as.
// navbuild_paint <outline file> ...; a file holds, for each outline, its corner count and its corners.
#include "../src/tile/Builder.hpp"

#include <cmath>
#include <cstdio>
#include <fstream>

int main(int argc, char **argv) {
  int failed = 0;
  for (int i = 1; i < argc; ++i) {
    std::ifstream in(argv[i]);
    std::vector<navbuild::Area> areas;
    int corners = 0;
    while (in >> corners) {
      navbuild::Area area;
      area.name = "paint";
      area.areaId = 5;
      area.shrinkEdges = false;
      for (int c = 0; c < corners; ++c) {
        navtile::GamePoint p{};
        in >> p.x >> p.y >> p.z;
        area.corners.push_back(p);
      }
      areas.insert(areas.begin(), area);
    }
    if (areas.empty()) {
      std::printf("%s: nothing in it\n", argv[i]);
      return 2;
    }
    const navtile::GamePoint &at = areas[0].corners[0];
    const float x0 = std::floor(at.x / 32.4F) * 32.4F, y0 = std::floor(at.y / 32.4F) * 32.4F;
    navbuild::Area ground;
    ground.name = "ground";
    ground.areaId = 1;
    ground.shrinkEdges = false;
    ground.corners = {{x0, y0, at.z}, {x0 + 32.4F, y0, at.z}, {x0 + 32.4F, y0 + 32.4F, at.z}, {x0, y0 + 32.4F, at.z}};
    navbuild::Settings settings;
    navbuild::Result result = navbuild::Build({ground}, {}, settings);
    const auto cells = navbuild::PaintsByCell(areas, settings);
    for (navtile::Tile &tile : result.tiles) {
      const auto here = cells.find({tile.header.x, tile.header.y});
      if (here == cells.end()) {
        continue;
      }
      double painted = 0;
      const size_t before = tile.polys.size();
      const std::string why = navbuild::PaintTile(tile, here->second, settings, painted);
      std::printf("%s: %zu corners, %zu polygons, then %zu, %.2f m2 painted %s\n", argv[i], areas[0].corners.size(), before, tile.polys.size(), painted,
                  why.c_str());
      failed += why.empty() && tile.polys.size() < 400 ? 0 : 1;
    }
  }
  return failed;
}
