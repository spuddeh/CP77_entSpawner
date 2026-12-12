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
  std::printf("%s\n", s_failed == 0 ? "all cases pass" : "SOME CASES FAILED");
  return s_failed == 0 ? 0 : 1;
}
