// Builds tiles from made-up floors, cut-outs and links and checks what comes out: the walkable
// area, that no two polygons meet without being joined, and that cell borders match on both sides.
#include "../src/tile/Builder.hpp"

#include <cmath>
#include <cstdio>
#include <map>
#include <string>
#include <vector>

namespace {

using navbuild::Area;
using navbuild::Link;
using navtile::GamePoint;

int s_failed = 0;

struct Flat {
  double x[3], y[3], z[3];
};

std::vector<Flat> Triangles(const navbuild::Result &aResult) {
  std::vector<Flat> out;
  for (const navtile::Tile &tile : aResult.tiles) {
    for (const navtile::Poly &p : tile.polys) {
      if (p.Type() == 1) {
        continue;
      }
      Flat f{};
      for (int j = 0; j < 3; ++j) {
        const navtile::Vert &v = tile.verts[p.verts[j]];
        f.x[j] = v.x, f.y[j] = v.y, f.z[j] = v.up;
      }
      out.push_back(f);
    }
  }
  return out;
}

double AreaOf(const Flat &aT) {
  return std::fabs((aT.x[1] - aT.x[0]) * (aT.y[2] - aT.y[0]) - (aT.y[1] - aT.y[0]) * (aT.x[2] - aT.x[0])) / 2;
}

bool Inside(const Flat &aT, double aX, double aY, double aZ) {
  double d[3];
  for (int j = 0; j < 3; ++j) {
    const int k = (j + 1) % 3;
    d[j] = (aT.x[k] - aT.x[j]) * (aY - aT.y[j]) - (aT.y[k] - aT.y[j]) * (aX - aT.x[j]);
  }
  const bool in = (d[0] <= 0 && d[1] <= 0 && d[2] <= 0) || (d[0] >= 0 && d[1] >= 0 && d[2] >= 0);
  return in && std::fabs((aT.z[0] + aT.z[1] + aT.z[2]) / 3 - aZ) < 0.9;
}

// Edges with nothing across them that do have floor on both sides: seams NPCs could not cross.
int Seams(const navbuild::Result &aResult) {
  const std::vector<Flat> all = Triangles(aResult);
  int seams = 0;
  for (const navtile::Tile &tile : aResult.tiles) {
    for (const navtile::Poly &p : tile.polys) {
      if (p.Type() == 1) {
        continue;
      }
      for (int j = 0; j < 3; ++j) {
        if (p.neis[j] != 0) {
          continue;
        }
        const navtile::Vert &a = tile.verts[p.verts[j]], &b = tile.verts[p.verts[(j + 1) % 3]];
        const double mx = (a.x + b.x) / 2.0, my = (a.y + b.y) / 2.0, mz = (a.up + b.up) / 2.0;
        const double ex = b.x - a.x, ey = b.y - a.y, len = std::hypot(ex, ey);
        // A point 2 cm to each side of the edge's middle.
        int sides = 0;
        for (const double s : {0.02, -0.02}) {
          const double px = mx - ey / len * s, py = my + ex / len * s;
          for (const Flat &t : all) {
            if (Inside(t, px, py, mz)) {
              ++sides;
              break;
            }
          }
        }
        seams += sides == 2 ? 1 : 0;
      }
    }
  }
  return seams;
}

// Total length of the portal edges on one side of every tile, keyed by the line they lie on.
std::map<std::pair<int, long long>, double> Portals(const navbuild::Result &aResult, bool aLowSide) {
  std::map<std::pair<int, long long>, double> out;
  for (const navtile::Tile &tile : aResult.tiles) {
    for (const navtile::Poly &p : tile.polys) {
      for (int j = 0; j < 3 && p.Type() != 1; ++j) {
        if (!(p.neis[j] & navtile::kExtLink)) {
          continue;
        }
        const int side = p.neis[j] & 0xF;
        const navtile::Vert &a = tile.verts[p.verts[j]], &b = tile.verts[p.verts[(j + 1) % 3]];
        const bool low = side == 4 || side == 6;
        if (low != aLowSide) {
          continue;
        }
        const bool alongY = side == 0 || side == 4; // the edge lies on a line of constant x
        out[{alongY ? 0 : 1, std::llround((alongY ? a.x : a.y) * 1000.0)}] += std::hypot(b.x - a.x, b.y - a.y);
      }
    }
  }
  return out;
}

void Check(const char *aName, const navbuild::Result &aResult, double aArea, int aTiles, int aLinks, size_t aIssues) {
  double area = 0;
  for (const Flat &t : Triangles(aResult)) {
    area += AreaOf(t);
  }
  const int seams = Seams(aResult);
  const auto high = Portals(aResult, false), low = Portals(aResult, true);
  bool portalsMatch = high.size() == low.size();
  for (const auto &[line, length] : high) {
    const auto it = low.find(line);
    portalsMatch = portalsMatch && it != low.end() && std::fabs(it->second - length) < 0.01;
  }
  const bool ok = std::fabs(area - aArea) < 0.05 && static_cast<int>(aResult.tiles.size()) == aTiles && seams == 0 && portalsMatch &&
                  aResult.links == aLinks && aResult.issues.size() == aIssues;
  std::printf("%s %-34s area %.2f (want %.2f)  tiles %zu (want %d)  polygons %d  links %d (want %d)  seams %d  borders %s  issues %zu (want %zu)\n",
              ok ? "ok  " : "FAIL", aName, area, aArea, aResult.tiles.size(), aTiles, aResult.polygons, aResult.links, aLinks, seams,
              portalsMatch ? "match" : "DIFFER", aResult.issues.size(), aIssues);
  for (const std::string &issue : aResult.issues) {
    std::printf("       issue: %s\n", issue.c_str());
  }
  s_failed += ok ? 0 : 1;
}

// The floor of some tiles that drones fly along, and the rest, in square metres.
struct Split {
  double air = 0, ground = 0;
};

Split ByUse(const std::vector<navtile::Tile> &aTiles) {
  Split out;
  for (const navtile::Tile &tile : aTiles) {
    for (const navtile::Poly &p : tile.polys) {
      if (p.Type() == 1) {
        continue;
      }
      Flat f{};
      for (int j = 0; j < 3; ++j) {
        const navtile::Vert &v = tile.verts[p.verts[j]];
        f.x[j] = v.x, f.y[j] = v.y, f.z[j] = v.up;
      }
      (p.Area() == 16 ? out.air : out.ground) += AreaOf(f);
    }
  }
  return out;
}

void CheckUse(const char *aName, const std::vector<navtile::Tile> &aTiles, double aAir, double aGround) {
  const Split got = ByUse(aTiles);
  const bool ok = std::fabs(got.air - aAir) < 0.05 && std::fabs(got.ground - aGround) < 0.05;
  std::printf("%s %-34s drones %.2f (want %.2f)  ground %.2f (want %.2f)\n", ok ? "ok  " : "FAIL", aName, got.air, aAir, got.ground, aGround);
  s_failed += ok ? 0 : 1;
}

// Whether one place can be walked to from another over a tile's shared edges.
bool Reach(const navtile::Tile &aTile, const GamePoint &aFrom, const GamePoint &aTo) {
  const auto at = [&](const GamePoint &aP) {
    int best = -1;
    double bestOff = 0.5;
    for (size_t i = 0; i < aTile.polys.size(); ++i) {
      const navtile::Poly &p = aTile.polys[i];
      if (p.Type() == 1) {
        continue;
      }
      const navtile::Vert *v[3] = {&aTile.verts[p.verts[0]], &aTile.verts[p.verts[1]], &aTile.verts[p.verts[2]]};
      double w[3], sum = 0;
      for (int j = 0; j < 3; ++j) {
        const navtile::Vert *a = v[(j + 1) % 3], *b = v[(j + 2) % 3];
        w[j] = (static_cast<double>(b->x) - a->x) * (static_cast<double>(aP.y) - a->y) - (static_cast<double>(b->y) - a->y) * (static_cast<double>(aP.x) - a->x);
        sum += w[j];
      }
      if (sum == 0 || w[0] / sum < 0 || w[1] / sum < 0 || w[2] / sum < 0) {
        continue;
      }
      const double off = std::fabs((w[0] * v[0]->up + w[1] * v[1]->up + w[2] * v[2]->up) / sum - aP.z);
      if (off < bestOff) {
        best = static_cast<int>(i), bestOff = off;
      }
    }
    return best;
  };
  const int from = at(aFrom), to = at(aTo);
  if (from < 0 || to < 0) {
    return false;
  }
  std::vector<int> open{from};
  std::vector<bool> seen(aTile.polys.size(), false);
  seen[static_cast<size_t>(from)] = true;
  while (!open.empty()) {
    const int now = open.back();
    open.pop_back();
    if (now == to) {
      return true;
    }
    for (const uint16_t next : aTile.polys[static_cast<size_t>(now)].neis) {
      if (next != 0 && (next & 0x8000) == 0 && !seen[static_cast<size_t>(next - 1)]) {
        seen[static_cast<size_t>(next - 1)] = true;
        open.push_back(next - 1);
      }
    }
  }
  return false;
}

Area Rect(const char *aName, float aX0, float aY0, float aX1, float aY1, float aZ, bool aShrink = false, bool aCut = false) {
  Area a;
  a.name = aName;
  a.corners = {{aX0, aY0, aZ}, {aX1, aY0, aZ}, {aX1, aY1, aZ}, {aX0, aY1, aZ}};
  a.shrinkEdges = aShrink;
  a.cutOut = aCut;
  return a;
}

} // namespace

int main() {
  const navbuild::Settings settings;
  // Cell 0, 0 spans 0 to 32.4 on both axes.
  Check("square", navbuild::Build({Rect("floor", 5, 5, 15, 15, 10)}, {}, settings), 100, 1, 0, 0);
  Check("square, shrunk", navbuild::Build({Rect("floor", 5, 5, 15, 15, 10, true)}, {}, settings), 9.4 * 9.4, 1, 0, 0);
  Check("square, corners clockwise",
        navbuild::Build({[] {
                          Area a = Rect("floor", 5, 5, 15, 15, 10);
                          std::swap(a.corners[1], a.corners[3]);
                          return a;
                        }()},
                        {}, settings),
        100, 1, 0, 0);
  Check("across a cell border", navbuild::Build({Rect("floor", 27.4F, 5, 37.4F, 15, 10)}, {}, settings), 100, 2, 0, 0);
  Check("across a cell corner", navbuild::Build({Rect("floor", 27.4F, 27.4F, 37.4F, 37.4F, 10)}, {}, settings), 100, 4, 0, 0);
  Check("negative cells", navbuild::Build({Rect("floor", -37.4F, -15, -27.4F, -5, 10)}, {}, settings), 100, 2, 0, 0);
  // The cut-out grows by the agent's radius on every side: 2 m becomes 2.6 m.
  Check("cut-out in the middle",
        navbuild::Build({Rect("floor", 5, 5, 15, 15, 10), Rect("pillar", 9, 9, 11, 11, 10, true, true)}, {}, settings), 100 - 2.6 * 2.6, 1,
        0, 0);
  Check("cut-out on another storey",
        navbuild::Build({Rect("floor", 5, 5, 15, 15, 10), Rect("pillar", 9, 9, 11, 11, 14, true, true)}, {}, settings), 100, 1, 0, 0);
  Check("cut-out across the edge",
        navbuild::Build({Rect("floor", 5, 5, 15, 15, 10), Rect("bite", 13, 8, 18, 12, 10, true, true)}, {}, settings), 100 - 2.3 * 4.6, 1,
        0, 0);
  Check("two floors overlapping", navbuild::Build({Rect("a", 5, 5, 15, 15, 10), Rect("b", 10, 10, 20, 20, 10)}, {}, settings), 175, 1, 0, 0);
  Check("two floors side by side", navbuild::Build({Rect("a", 5, 5, 15, 15, 10), Rect("b", 15, 7, 25, 12, 10)}, {}, settings), 150, 1, 0, 0);
  Check("two storeys", navbuild::Build({Rect("down", 5, 5, 15, 15, 10), Rect("up", 5, 5, 15, 15, 14)}, {}, settings), 200, 1, 0, 0);
  {
    Area l;
    l.name = "L";
    l.shrinkEdges = false;
    l.corners = {{5, 5, 10}, {15, 5, 10}, {15, 10, 10}, {10, 10, 10}, {10, 15, 10}, {5, 15, 10}};
    Check("L shape", navbuild::Build({l}, {}, settings), 75, 1, 0, 0);
  }
  {
    Area ramp;
    ramp.name = "ramp";
    ramp.shrinkEdges = false;
    ramp.corners = {{5, 5, 10}, {15, 5, 10}, {15, 15, 13}, {5, 15, 13}};
    const navbuild::Result r = navbuild::Build({ramp, Rect("landing", 5, 15, 15, 20, 13)}, {}, settings);
    Check("ramp into a landing", r, 150, 1, 0, 0);
  }
  Check("cut-out kept as drawn",
        navbuild::Build({Rect("floor", 5, 5, 15, 15, 10), Rect("pillar", 9, 9, 11, 11, 10, false, true)}, {}, settings), 100 - 2 * 2, 1, 0, 0);
  {
    // A kerb: the pavement is 30 cm above the road, a step an agent climbs.
    const navbuild::Result r = navbuild::Build({Rect("road", 5, 5, 15, 10, 10), Rect("pavement", 5, 10, 15, 15, 10.3F)}, {}, settings);
    Check("road and pavement over a kerb", r, 100, 1, 0, 0);
    int open = 0;
    for (const navtile::Tile &tile : r.tiles) {
      for (const navtile::Poly &p : tile.polys) {
        for (int j = 0; j < 3; ++j) {
          open += p.neis[j] == 0 ? 1 : 0;
        }
      }
    }
    // Joined, the only edges with no neighbour are on the outline: 4 sides, the long ones split at the kerb.
    std::printf("%s kerb joins the two floors: %d open edges (want 6)\n", open == 6 ? "ok  " : "FAIL", open);
    s_failed += open == 6 ? 0 : 1;
  }
  {
    // The landing sits 8 cm above the ramp's top edge, as two measured floors do.
    Area ramp;
    ramp.name = "ramp";
    ramp.shrinkEdges = false;
    ramp.corners = {{5, 5, 10}, {15, 5, 10}, {15, 15, 13}, {5, 15, 13}};
    const navbuild::Result r = navbuild::Build({ramp, Rect("landing", 5, 15, 15, 20, 13.08F)}, {}, settings);
    Check("ramp into a landing 8 cm off", r, 150, 1, 0, 0);
  }
  {
    Link on{"door", {10, 10, 10}, {10, 2, 10}, true, 0.5F, 10, 42};
    Link turned{"turned", {10, 2, 10}, {10, 10, 10}, true, 0.5F, 3, 43};
    Link oneWayOff{"drop", {10, 2, 10}, {10, 10, 10}, false, 0.5F, 12, 44};
    Link nowhere{"lost", {100, 100, 10}, {110, 100, 10}, true, 0.5F, 3, 45};
    Check("links", navbuild::Build({Rect("floor", 5, 5, 15, 15, 10)}, {on, turned, oneWayOff, nowhere}, settings), 100, 1, 2, 2);
  }
  {
    Area twisted;
    twisted.name = "twisted";
    twisted.shrinkEdges = false;
    twisted.corners = {{5, 5, 10}, {15, 5, 10}, {15, 15, 10}, {5, 15, 12}};
    Check("corners not on one plane", navbuild::Build({twisted}, {}, settings), 100, 1, 0, 1);
  }
  Check("too narrow to shrink", navbuild::Build({Rect("ledge", 5, 5, 15, 5.4F, 10, true)}, {}, settings), 4, 1, 0, 1);
  {
    Area bow;
    bow.name = "bow tie";
    bow.corners = {{5, 5, 10}, {15, 15, 10}, {15, 5, 10}, {5, 15, 10}};
    Check("outline crossing itself", navbuild::Build({bow}, {}, settings), 0, 0, 0, 1);
  }
  {
    // Platforms and stairs over the game's ground. Raised is worked out from the tile, as the plugin does.
    const auto over = [&](const char *aName, std::vector<Area> aDrawn, double aGround, double aNew, const GamePoint &aFrom, const GamePoint &aTo, bool aJoined,
                          std::vector<Area> aUnder = {}) {
      if (aUnder.empty()) {
        aUnder = {Rect("ground", 0, 0, 32.4F, 32.4F, 6.3F)};
      }
      std::vector<navtile::Tile> tiles = navbuild::Build(aUnder, {}, settings).tiles;
      const size_t before = tiles[0].polys.size();
      for (Area &a : aDrawn) {
        a.raised = navbuild::IsRaised(a, [&](const GamePoint &p) {
          std::vector<double> heights;
          for (const navtile::Tile &tile : tiles) {
            for (const double height : navbuild::HeightsAt(tile, p)) {
              heights.push_back(height);
            }
          }
          return heights;
        });
      }
      std::vector<std::string> issues;
      double added = 0;
      const auto byCell = navbuild::FloorsByCell(aDrawn, settings, issues);
      std::string why;
      for (navtile::Tile &tile : tiles) {
        const auto here = byCell.find({tile.header.x, tile.header.y});
        double some = 0;
        if (here != byCell.end()) {
          why = navbuild::MergeFloor(tile, here->second, settings, some);
        }
        added += some;
      }
      const double all = ByUse(tiles).ground;
      bool joined = false;
      for (const navtile::Tile &tile : tiles) {
        joined = joined || Reach(tile, aFrom, aTo);
      }
      const bool ok = std::fabs(added - aNew) < 0.1 && std::fabs(all - aGround - aNew) < 0.15 && joined == aJoined && tiles[0].polys.size() < before + 60;
      std::printf("%s %-34s new %.2f (want %.2f)  old left %.2f (want %.2f)  way up %s  polygons %zu to %zu %s\n", ok ? "ok  " : "FAIL", aName, added, aNew,
                  all - added, aGround, joined ? "yes" : "no", before, tiles[0].polys.size(), why.c_str());
      s_failed += ok ? 0 : 1;
    };
    const double whole = 32.4 * 32.4;
    const auto ramp = [](float aX0, float aX1, float aY0, float aY1, float aLow, float aHigh) {
      Area a;
      a.name = "stairs";
      a.shrinkEdges = false;
      a.areaId = 15;
      a.corners = {{aX0, aY0, aLow}, {aX1, aY0, aLow}, {aX1, aY1, aHigh}, {aX0, aY1, aHigh}};
      return a;
    };
    const GamePoint out{20, 5, 6.3F};
    over("platform 0.87 m up alone", {Rect("platform", 10, 12, 13, 15, 7.17F)}, whole - 9, 9, out, {11.5F, 13.5F, 7.17F}, false);
    // Where the ramp is under 5 cm up the ground stays and the two join there: the first 0.4 m of its 2 m.
    const double low = 2 * (0.05 + 0.16) / (1.03 / 2);
    over("platform with stairs to it", {ramp(10, 12, 10, 12, 6.14F, 7.17F), Rect("platform", 10, 12, 13, 15, 7.17F)}, whole - 9 - (4 - low), 9 + 4 - low, out,
         {11.5F, 13.5F, 7.17F}, true);
    over("the same, drawn the other way", {Rect("platform", 10, 12, 13, 15, 7.17F), ramp(10, 12, 10, 12, 6.14F, 7.17F)}, whole - 9 - (4 - low), 9 + 4 - low,
         out, {11.5F, 13.5F, 7.17F}, true);
    // Tall stairs: a person fits under the part more than 1.8 m up, so the ground there stays.
    over("stairs to a floor 4 m up", {ramp(10, 12, 10, 18, 6.3F, 10.3F), Rect("up", 10, 18, 13, 21, 10.3F)}, whole - 2 * (1.8 - 0.05) / 0.5, 9 + 16 - 2 * 0.05 / 0.5,
         out, {11.5F, 19.5F, 10.3F}, true);
    over("floor drawn on the ground", {Rect("flat", 10, 12, 13, 15, 6.14F)}, whole, 0, out, {11.5F, 13.5F, 6.3F}, true);
    {
      // A flat floor with its corners on the ground, over a dip half a metre deep: it is the ground, not over it.
      std::vector<Area> dip = {Rect("a", 0, 0, 32.4F, 12, 6.3F), ramp(0, 32.4F, 12, 13, 6.3F, 5.8F), Rect("c", 0, 13, 32.4F, 14, 5.8F), ramp(0, 32.4F, 14, 15, 5.8F, 6.3F),
                               Rect("e", 0, 15, 32.4F, 32.4F, 6.3F)};
      over("flat floor over a dip", {Rect("flat", 10, 11, 13, 16, 6.3F)}, whole, 0, out, {11.5F, 13.5F, 5.8F}, true, dip);
    }
    {
      // As placed in World Builder, turned and far from the middle of the world.
      const auto shape = [](uint8_t aSurface, std::vector<GamePoint> aCorners) {
        Area a;
        a.name = "turned";
        a.shrinkEdges = false;
        a.areaId = aSurface;
        a.corners = std::move(aCorners);
        return a;
      };
      // The platform lies over the line between two cells.
      const float x0 = -214 * 32.4F, y0 = 130 * 32.4F;
      over("turned platform and stairs",
           {shape(15, {{-6929.24F, 4218.88F, 6.14F}, {-6930.29F, 4220.17F, 6.14F}, {-6931.61F, 4219.11F, 7.17F}, {-6930.56F, 4217.81F, 7.17F}}),
            shape(3, {{-6932.41F, 4215.58F, 7.17F}, {-6930.09F, 4217.48F, 7.17F}, {-6931.99F, 4219.81F, 7.17F}, {-6934.31F, 4217.91F, 7.17F}})},
           2 * whole - 11.01, 11.01, {-6927, 4222, 6.3F}, {-6932.2F, 4217.7F, 7.17F}, true,
           {Rect("ground", x0, y0, x0 + 32.4F, y0 + 32.4F, 6.3F), Rect("ground beside", x0 - 32.4F, y0, x0, y0 + 32.4F, 6.3F)});
    }
    // Drawn floors treat each other the same way: the platform stays up, and the ground under it goes.
    for (const bool first : {true, false}) {
      const Area ground = Rect("g", 5, 5, 15, 15, 10), platform = Rect("p", 8, 8, 10, 10, 10.9F);
      const navbuild::Result r = navbuild::Build(first ? std::vector<Area>{platform, ground} : std::vector<Area>{ground, platform}, {}, settings);
      double up = 0, down = 0;
      for (const Flat &t : Triangles(r)) {
        (t.z[0] + t.z[1] + t.z[2] > 3 * 10.45 ? up : down) += AreaOf(t);
      }
      const bool ok = std::fabs(up - 4) < 0.05 && std::fabs(down - 96) < 0.05;
      std::printf("%s drawn platform over drawn ground, %s: up %.2f (want 4) ground %.2f (want 96)\n", ok ? "ok  " : "FAIL", first ? "first" : "last", up, down);
      s_failed += ok ? 0 : 1;
    }
  }
  {
    // A drone floor half a metre over ground people walk: each keeps all of its own.
    Area ground = Rect("ground", 5, 5, 15, 15, 10), drones = Rect("drones", 8, 8, 20, 12, 10.5F);
    drones.areaId = 16;
    CheckUse("low drone floor drawn last", navbuild::Build({ground, drones}, {}, settings).tiles, 48, 100);
    CheckUse("low drone floor drawn first", navbuild::Build({drones, ground}, {}, settings).tiles, 48, 100);

    std::vector<navtile::Tile> tiles = navbuild::Build({ground}, {}, settings).tiles;
    std::vector<std::string> issues;
    double square = 0;
    navbuild::MergeFloor(tiles[0], navbuild::FloorsByCell({drones}, settings, issues).begin()->second, settings, square);
    CheckUse("low drone floor over a game tile", tiles, 48, 100);
    ground.areaId = 5;
    const std::string why = navbuild::PaintTile(tiles[0], navbuild::PaintsByCell({ground}, settings).begin()->second, settings, square);
    CheckUse("ground under it given a surface", tiles, 48, 100);
    const bool all = why.empty() && std::fabs(square - 100) < 0.05;
    std::printf("%s only the ground changed: %.2f m2 (want 100) %s\n", all ? "ok  " : "FAIL", square, why.c_str());
    s_failed += all ? 0 : 1;
  }
  {
    // A cut-out round a wall goes over steps in the ground. It still takes all of the floor in it, so nothing is said of it.
    Area cut = Rect("cut", 8, 8, 12, 12, 10);
    cut.cutOut = true;
    cut.corners[2].z += 1.2F;
    const navbuild::Result r = navbuild::Build({Rect("ground", 5, 5, 15, 15, 10), cut}, {}, settings);
    double area = 0;
    for (const Flat &t : Triangles(r)) {
      area += AreaOf(t);
    }
    const bool ok = std::fabs(area - 84) < 0.05 && r.issues.empty();
    std::printf("%s cut-out that is not flat: area %.2f (want 84) issues %zu (want 0)\n", ok ? "ok  " : "FAIL", area, r.issues.size());
    s_failed += ok ? 0 : 1;
  }
  std::printf("%s\n", s_failed == 0 ? "all cases pass" : "SOME CASES FAILED");
  return s_failed == 0 ? 0 : 1;
}
