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

// The separate pieces the tile's floor is in, by its neighbours.
int Pieces(const navtile::Tile &aTile) {
  std::vector<int> piece(aTile.polys.size(), -1);
  int count = 0, scraps = 0;
  for (size_t i = 0; i < aTile.polys.size(); ++i) {
    if (aTile.polys[i].Type() == 1 || piece[i] >= 0) {
      continue;
    }
    std::vector<size_t> open{i};
    piece[i] = count;
    double area = 0;
    while (!open.empty()) {
      const size_t at = open.back();
      open.pop_back();
      const navtile::Vert &a = aTile.verts[aTile.polys[at].verts[0]], &b = aTile.verts[aTile.polys[at].verts[1]], &c = aTile.verts[aTile.polys[at].verts[2]];
      area += std::fabs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2;
      for (const uint16_t nei : aTile.polys[at].neis) {
        if (nei != 0 && !(nei & navtile::kExtLink) && piece[nei - 1U] < 0) {
          piece[nei - 1U] = count;
          open.push_back(nei - 1U);
        }
      }
    }
    ++count;
    // A hair of floor is not a piece of it.
    scraps += area < 1e-3 ? 1 : 0;
  }
  return count - scraps;
}

// Pairs of edges with nothing across them that run the other way along each other: a crack in the
// floor that nobody can cross.
int Cracks(const navtile::Tile &aTile) {
  struct Open {
    navtile::Vert a, b;
  };
  std::vector<Open> open;
  for (const navtile::Poly &p : aTile.polys) {
    for (int j = 0; p.Type() != 1 && j < p.vertCount; ++j) {
      if (p.neis[j] == 0) {
        open.push_back({aTile.verts[p.verts[j]], aTile.verts[p.verts[(j + 1) % p.vertCount]]});
      }
    }
  }
  int count = 0;
  for (const Open &e : open) {
    const double ex = e.b.x - e.a.x, ey = e.b.y - e.a.y, length = std::hypot(ex, ey);
    if (length < 0.1) {
      continue;
    }
    for (const Open &f : open) {
      const double fx = f.b.x - f.a.x, fy = f.b.y - f.a.y;
      // Opposite ways, with the middle of one on the other at its height.
      const double mx = (f.a.x + f.b.x) / 2 - e.a.x, my = (f.a.y + f.b.y) / 2 - e.a.y, along = (mx * ex + my * ey) / (length * length);
      if (&e != &f && ex * fx + ey * fy < -0.99 * length * std::hypot(fx, fy) && std::hypot(fx, fy) > 0.1 && along > 0 && along < 1 &&
          std::fabs(mx * ey - my * ex) / length < 0.02 &&
          std::fabs((f.a.up + f.b.up) / 2 - (e.a.up + (e.b.up - e.a.up) * along)) < 0.3) {
        ++count;
        break;
      }
    }
  }
  return count;
}

double Total(const std::map<int, double> &aFloor) {
  double sum = 0;
  for (const auto &[kind, area] : aFloor) {
    sum += area;
  }
  return sum;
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
  int tiles = 0, failed = 0, paintedTiles = 0;
  int crackBefore = 0, crackAfter = 0, crackRough = 0, cutOnly = 0, thinCut = 0, filledTiles = 0, fillBefore = 0, fillAfter = 0, fillRough = 0, thinBefore = 0, thinAfter = 0, thinRough = 0;
  double paintedArea = 0;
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

    // A hole of seven corners round the tile's middle corner, filled again with floor of eleven that is
    // half a metre wider: as much floor as before, in no more pieces, with tidying and without.
    {
      const navtile::Vert &m = tile.verts[tile.polys[tile.polys.size() / 2].verts[0]];
      const auto ring = [&](int aCount, double aRadius) {
        std::vector<navtile::GamePoint> out;
        for (int k = 0; k < aCount; ++k) {
          const double angle = 0.4 + 6.283185307 * k / aCount;
          out.push_back({static_cast<float>(m.x + aRadius * std::cos(angle)), static_cast<float>(m.y + aRadius * std::sin(angle)), m.up});
        }
        return out;
      };
      navbuild::Area hole;
      hole.cutOut = true;
      hole.shrinkEdges = false;
      hole.corners = ring(7, 1.8);
      navbuild::Area floor;
      floor.shrinkEdges = false;
      floor.areaId = static_cast<uint8_t>(tile.polys[tile.polys.size() / 2].areaAndType & 0x3F);
      floor.corners = ring(11, 2.3);
      std::vector<std::string> none;
      const auto fill = navbuild::FloorsByCell({floor}, navbuild::Settings{}, none);
      const auto mine = fill.find({tile.header.x, tile.header.y});
      const auto thin = [](const navtile::Tile &aTile) {
        int count = 0;
        for (const navtile::Poly &p : aTile.polys) {
          if (p.Type() == 1) {
            continue;
          }
          const navtile::Vert &a = aTile.verts[p.verts[0]], &b = aTile.verts[p.verts[1]], &c = aTile.verts[p.verts[2]];
          const double area = std::fabs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x));
          const double longest = std::max({std::hypot(b.x - a.x, b.y - a.y), std::hypot(c.x - b.x, c.y - b.y), std::hypot(a.x - c.x, a.y - c.y)});
          count += area / (longest * longest) < 0.05 ? 1 : 0;
        }
        return count;
      };
      navtile::Tile results[2] = {tile, tile};
      bool good = mine != fill.end();
      for (int pass = 0; pass < 2 && good; ++pass) {
        navbuild::Settings settings;
        settings.tidy = pass == 0;
        double out = 0, filled = 0;
        std::string fault = navbuild::CutTile(results[pass], {hole}, settings, out);
        good = fault.empty();
        if (good && pass == 0) {
          cutOnly += static_cast<int>(results[0].polys.size());
          thinCut += thin(results[0]);
        }
        if (good) {
          fault = navbuild::MergeFloor(results[pass], mine->second, settings, filled);
          if (!fault.empty() || filled < out - 0.05) {
            std::printf("  fill: %s (%s, %.2f m2 out, %.2f in)\n", entry.path().filename().string().c_str(), fault.c_str(), out, filled);
            ++failed;
            good = false;
          }
        }
      }
      if (good) {
        const double rough = Total(Floor(results[1])), neat = Total(Floor(results[0]));
        if (std::fabs(rough - neat) > 0.15 || Pieces(results[0]) > Pieces(results[1])) {
          std::printf("  tidy: %s (%.2f m2 to %.2f, pieces %d to %d)\n", entry.path().filename().string().c_str(), rough, neat, Pieces(results[1]), Pieces(results[0]));
          ++failed;
        }
        const int cracks[3] = {Cracks(tile), Cracks(results[0]), Cracks(results[1])};
        crackBefore += cracks[0], crackAfter += cracks[1], crackRough += cracks[2];
        if (cracks[1] > cracks[0]) {
          std::printf("  cracks: %s (%d, then %d, %d without tidying)\n", entry.path().filename().string().c_str(), cracks[0], cracks[1], cracks[2]);
        }
        ++filledTiles;
        fillBefore += static_cast<int>(tile.polys.size()), fillAfter += static_cast<int>(results[0].polys.size()), fillRough += static_cast<int>(results[1].polys.size());
        thinBefore += thin(tile), thinAfter += thin(results[0]), thinRough += thin(results[1]);
      }
    }

    // A 6 m square there painted as area 2: the same floor, in as many pieces as a repaint of
    // nothing leaves it in, with the painted part changed.
    std::vector<std::string> ignored;
    const auto paint = navbuild::FloorsByCell({[&] {
      navbuild::Area square;
      square.areaId = 2;
      square.shrinkEdges = false;
      square.corners = {{c.x - 3, c.y - 3, c.up}, {c.x + 3, c.y - 3, c.up}, {c.x + 3, c.y + 3, c.up}, {c.x - 3, c.y + 3, c.up}};
      return square;
    }()}, navbuild::Settings{}, ignored);
    const auto here = paint.find({tile.header.x, tile.header.y});
    if (here != paint.end()) {
      navtile::Tile painted = tile;
      double changed = 0;
      why = navbuild::PaintTile(painted, here->second, navbuild::Settings{}, changed);
      const auto after = Floor(painted);
      const double two0 = (before.count(2) ? before.at(2) : 0) + (before.count(130) ? before.at(130) : 0);
      const double two1 = (after.count(2) ? after.at(2) : 0) + (after.count(130) ? after.at(130) : 0);
      // Less the patch the merge test added.
      const int pieces0 = Pieces(merged) - 1, pieces1 = Pieces(painted);
      if (!why.empty() ? changed > 0 : std::fabs(Total(after) - Total(before)) > std::max(0.1, Total(before) * 0.005) ||
                                           std::fabs(two1 - two0 - changed) > 0.05 || pieces1 > pieces0) {
        std::printf("  paint: %s (%s, %.2f m2 changed, area 2 %.2f -> %.2f, all %.2f -> %.2f, pieces %d -> %d)\n",
                    entry.path().filename().string().c_str(), why.c_str(), changed, two0, two1, Total(before), Total(after), pieces0, pieces1);
        ++failed;
      } else if (why.empty()) {
        ++paintedTiles;
        paintedArea += changed;
      }
    }
  }
  std::printf("hole cut and filled in %d tiles: polygons before %d, after %d, without tidying %d; thin ones %d, %d, %d; after the cut alone %d, thin %d\n", filledTiles, fillBefore, fillAfter, fillRough, thinBefore, thinAfter, thinRough, cutOnly, thinCut);
  std::printf("cracks %d, then %d, without tidying %d\n", crackBefore, crackAfter, crackRough);
  std::printf("painted %.1f m2 in %d tiles\n", paintedArea, paintedTiles);
  std::printf("%d tiles, %d failed\n", tiles, failed);
  return tiles > 0 && failed == 0 ? 0 : 1;
}
