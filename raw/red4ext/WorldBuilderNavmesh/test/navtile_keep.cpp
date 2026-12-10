// Adds a patch of floor to each tile in a folder and cuts one out of it, and checks that the tile's
// own floor is still there, by area and polygon type.
// usage: navtile_keep <folder of .bin files>
#include "tile/Builder.hpp"
#include "tile/Tile.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <map>
#include <vector>

namespace {

// Floor in square metres by areaAndType byte.
std::map<int, double> Floor(const navtile::Tile &aTile) {
  std::map<int, double> out;
  for (const navtile::Poly &p : aTile.polys) {
    if (p.Type() == 1) {
      continue;
    }
    const navtile::Vert &a = aTile.verts[p.verts[0]], &b = aTile.verts[p.verts[1]], &c = aTile.verts[p.verts[2]];
    out[p.areaAndType] += std::fabs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2;
  }
  return out;
}

// Whether every kind of floor is within 0.5% (or 0.1 m2) of what it was, but for aChange m2 in all.
bool Kept(const std::map<int, double> &aBefore, const std::map<int, double> &aAfter, double aChange) {
  for (const auto &[kind, area] : aBefore) {
    const auto it = aAfter.find(kind);
    const double now = it == aAfter.end() ? 0 : it->second;
    if (std::fabs(now - area) > std::max(0.1, area * 0.005) + aChange) {
      std::printf("    area %d type %d: %.2f -> %.2f m2\n", kind & 0x3F, kind >> 6, area, now);
      return false;
    }
  }
  return true;
}

} // namespace

int main(int argc, char **argv) {
  if (argc < 2) {
    std::printf("usage: navtile_keep <folder>\n");
    return 2;
  }
  int tiles = 0, failed = 0;
  for (const auto &entry : std::filesystem::directory_iterator(argv[1])) {
    if (entry.path().extension() != ".bin") {
      continue;
    }
    std::ifstream in(entry.path(), std::ios::binary);
    const std::vector<uint8_t> bytes((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    navtile::Tile tile;
    std::string error;
    if (!navtile::Parse(bytes, tile, error)) {
      std::printf("cannot read %s: %s\n", entry.path().string().c_str(), error.c_str());
      return 1;
    }
    ++tiles;
    const auto before = Floor(tile);
    const double x = (tile.header.x + 0.5) * navtile::kCellSize, y = (tile.header.y + 0.5) * navtile::kCellSize;
    double top = -1e9;
    for (const navtile::Vert &v : tile.verts) {
      top = std::max(top, static_cast<double>(v.up));
    }

    // A 2 m square well above everything.
    navtile::Tile merged = tile;
    navbuild::FloorTri a{}, b{};
    const double px[4] = {x - 1, x + 1, x + 1, x - 1}, py[4] = {y - 1, y - 1, y + 1, y + 1};
    for (int j = 0; j < 3; ++j) {
      const int k = j == 0 ? 0 : j + 1;
      a.x[j] = px[j], a.y[j] = py[j], a.z[j] = top + 20;
      b.x[j] = px[k], b.y[j] = py[k], b.z[j] = top + 20;
    }
    a.areaId = b.areaId = 16;
    double added = 0;
    std::string why = navbuild::MergeFloor(merged, {a, b}, navbuild::Settings{}, added);
    if (!why.empty() || std::fabs(added - 4) > 0.01 || !Kept(before, Floor(merged), before.count(16) ? 4.1 : 0)) {
      std::printf("  merge: %s (%s, %.2f m2 added)\n", entry.path().filename().string().c_str(), why.c_str(), added);
      ++failed;
    }

    // A 2 m square round the tile's first corner.
    navtile::Tile cut = tile;
    navbuild::Area area;
    area.cutOut = true;
    const navtile::Vert &c = tile.verts[tile.polys[0].verts[0]];
    area.corners = {{c.x - 1, c.y - 1, c.up}, {c.x + 1, c.y - 1, c.up}, {c.x + 1, c.y + 1, c.up}, {c.x - 1, c.y + 1, c.up}};
    double removed = 0;
    why = navbuild::CutTile(cut, {area}, navbuild::Settings{}, removed);
    if (!why.empty() || !Kept(before, Floor(cut), removed + 0.01)) {
      std::printf("  cut: %s (%s, %.2f m2 removed)\n", entry.path().filename().string().c_str(), why.c_str(), removed);
      ++failed;
    }
  }
  std::printf("%d tiles, %d failed\n", tiles, failed);
  return tiles > 0 && failed == 0 ? 0 : 1;
}
