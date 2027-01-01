// Finds the floors and stairs of made-up shapes and checks them. With files of triangles, as meshshape_test writes them, it
// prints what each one has: meshsurface_test <x y z scale> <file>...
#include "mesh/Surfaces.hpp"

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>

using namespace meshshape;

namespace {

double s_turn = 0, s_x = 0, s_y = 0, s_z = 0;

void Corner(std::vector<double> &aOut, double x, double y, double z) {
  aOut.insert(aOut.end(), {s_x + x * std::cos(s_turn) - y * std::sin(s_turn), s_y + x * std::sin(s_turn) + y * std::cos(s_turn), s_z + z});
}

// A box with its sides out.
void Box(std::vector<double> &aOut, double x0, double y0, double z0, double x1, double y1, double z1) {
  const double c[8][3] = {{x0, y0, z0}, {x1, y0, z0}, {x1, y1, z0}, {x0, y1, z0}, {x0, y0, z1}, {x1, y0, z1}, {x1, y1, z1}, {x0, y1, z1}};
  const int quads[6][4] = {{3, 2, 1, 0}, {4, 5, 6, 7}, {0, 1, 5, 4}, {1, 2, 6, 5}, {2, 3, 7, 6}, {3, 0, 4, 7}};
  for (const auto &q : quads) {
    for (const int n : {0, 1, 2, 0, 2, 3}) {
      Corner(aOut, c[q[n]][0], c[q[n]][1], c[q[n]][2]);
    }
  }
}

int s_failed = 0;
void Expect(const char *aWhat, double aGot, double aWant, double aNear) {
  if (!(std::fabs(aGot - aWant) <= aNear)) {
    printf("fail %s: %.4f, not %.4f\n", aWhat, aGot, aWant);
    ++s_failed;
  }
}

// How high the top of a slab is at a place, in the shape's own space.
double TopAt(const Slab &s, double x, double y) {
  const double wx = s_x + x * std::cos(s_turn) - y * std::sin(s_turn), wy = s_y + x * std::sin(s_turn) + y * std::cos(s_turn);
  const Point up{s.right.y * s.forward.z - s.right.z * s.forward.y, s.right.z * s.forward.x - s.right.x * s.forward.z,
                 s.right.x * s.forward.y - s.right.y * s.forward.x};
  const Point top{s.middle.x + up.x * s.half[2], s.middle.y + up.y * s.half[2], s.middle.z + up.z * s.half[2]};
  return top.z - (up.x * (wx - top.x) + up.y * (wy - top.y)) / up.z - s_z;
}

void Print(const std::vector<Surface> &aSurfaces) {
  for (const Surface &s : aSurfaces) {
    double low = 1e30, high = -1e30;
    for (const Point &p : s.corners) {
      low = (std::min)(low, p.z), high = (std::max)(high, p.z);
    }
    printf("  %s %.2f m2, %zu corners, %zu holes, %zu boxes, %.2f to %.2f\n", s.stairs ? "stairs" : "floor", s.area, s.corners.size(), s.holes.size(),
           s.slabs.size(), low, high);
    if (std::getenv("SURFACE_POINTS")) {
      const auto list = [](char kind, const std::vector<Point> &points) {
        printf("%c", kind);
        for (const Point &p : points) {
          printf(" %.4f %.4f %.4f", p.x, p.y, p.z);
        }
        printf("\n");
      };
      list(s.stairs ? 'S' : 'F', s.corners);
      for (const auto &hole : s.holes) {
        list('H', hole);
      }
      for (const Slab &b : s.slabs) {
        std::vector<Point> top;
        const Point up{b.right.y * b.forward.z - b.right.z * b.forward.y, b.right.z * b.forward.x - b.right.x * b.forward.z, b.right.x * b.forward.y - b.right.y * b.forward.x};
        for (const auto &[r, f] : {std::pair{-1, -1}, {1, -1}, {1, 1}, {-1, 1}}) {
          const double x = r * b.half[0], y = f * b.half[1], z = b.half[2];
          top.push_back({b.middle.x + b.right.x * x + b.forward.x * y + up.x * z, b.middle.y + b.right.y * x + b.forward.y * y + up.y * z,
                         b.middle.z + b.right.z * x + b.forward.z * y + up.z * z});
        }
        list('B', top);
      }
    }
  }
}

// Whether a place is on one of the surfaces and in none of its holes, in the shape's own space.
bool On(const std::vector<Surface> &aSurfaces, double x, double y, double aLow = -1e30, double aHigh = 1e30) {
  const double wx = s_x + x * std::cos(s_turn) - y * std::sin(s_turn), wy = s_y + x * std::sin(s_turn) + y * std::cos(s_turn);
  const auto in = [&](const std::vector<Point> &points) {
    bool inside = false;
    for (size_t i = 0; i < points.size(); ++i) {
      const Point &a = points[i], &b = points[(i + 1) % points.size()];
      if ((a.y > wy) != (b.y > wy) && wx < (b.x - a.x) * (wy - a.y) / (b.y - a.y) + a.x) {
        inside = !inside;
      }
    }
    return inside;
  };
  for (const Surface &s : aSurfaces) {
    if (s.corners[0].z - s_z < aLow || s.corners[0].z - s_z > aHigh || !in(s.corners)) {
      continue;
    }
    bool open = true;
    for (const auto &hole : s.holes) {
      open = open && !in(hole);
    }
    if (open) {
      return true;
    }
  }
  return false;
}

void Flight(double aRise, double aDeep, int aSteps, bool aLanding) {
  std::vector<double> t;
  for (int i = 0; i < aSteps; ++i) {
    Box(t, 0, i * aDeep, 0, 2, (i + 1) * aDeep, (i + 1) * aRise);
  }
  const double end = aSteps * aDeep;
  if (aLanding) {
    Box(t, -1, end, 0, 3, end + 2, (aSteps + 1) * aRise);
  }
  const auto found = FindSurfaces(t);
  char name[96];
  snprintf(name, sizeof name, "%.2f high %.2f deep x%d%s turned %.1f", aRise, aDeep, aSteps, aLanding ? " landing" : "", s_turn);
  const size_t want = aLanding ? 2 : 1;
  if (found.size() != want || !found[0].stairs) {
    printf("fail %s: %zu surfaces\n", name, found.size());
    Print(found);
    ++s_failed;
    return;
  }
  Expect(name, found[0].area, 2 * end, 0.03);
  double low = 1e30, high = -1e30;
  for (const Point &p : found[0].corners) {
    low = (std::min)(low, p.z - s_z), high = (std::max)(high, p.z - s_z);
  }
  Expect(name, low, 0, 0.005);
  Expect(name, high, (aLanding ? aSteps + 1 : aSteps) * aRise, 0.005);
  for (int i = 0; i < aSteps; ++i) {
    Expect(name, TopAt(found[0].slabs[0], 1, (i + 0.5) * aDeep), (i + 1) * aRise, 0.01);
  }
  if (aLanding) {
    Expect("landing", found[1].area, 4.02 * 2.02, 0.03);
  }
}

} // namespace

int main(int argc, char **argv) {
  if (argc > 2) {
    const double scale = std::atof(argv[1]);
    for (int a = 2; a < argc; ++a) {
      std::ifstream in(argv[a], std::ios::binary);
      const std::vector<char> bytes((std::istreambuf_iterator<char>(in)), {});
      std::vector<double> t(bytes.size() / sizeof(float));
      for (size_t i = 0; i < t.size(); ++i) {
        float value;
        std::memcpy(&value, bytes.data() + i * sizeof(float), sizeof value);
        t[i] = value * scale;
      }
      const auto start = std::chrono::steady_clock::now();
      const auto found = FindSurfaces(t);
      const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
      printf("%s: %zu triangles, %.1f ms, %zu surfaces\n", argv[a], t.size() / 9, ms, found.size());
      Print(found);
    }
    return 0;
  }

  for (const double turn : {0.0, 0.4, 2.2}) {
    s_turn = turn;
    s_x = turn * -3000, s_y = turn * 1900, s_z = turn * 10;
    Flight(0.2, 0.3, 10, true);
    Flight(0.2, 0.3, 10, false);
    Flight(0.12, 0.5, 6, true);
    Flight(0.18, 0.28, 17, true);
    Flight(0.3, 0.4, 10, true);
    Flight(0.35, 0.26, 5, true);

    std::vector<double> t;
    Box(t, 0, 0, 0, 6, 4, 0.2);
    auto found = FindSurfaces(t);
    Expect("a slab is one floor", static_cast<double>(found.size()), 1, 0);
    if (found.size() == 1) {
      Expect("its size", found[0].area, 6.02 * 4.02, 0.01);
      Expect("its corners", static_cast<double>(found[0].corners.size()), 4, 0);
      Expect("its boxes", static_cast<double>(found[0].slabs.size()), 1, 0);
      Expect("its top", TopAt(found[0].slabs[0], 3, 2), 0.2, 1e-4);
      Expect("half its length", (std::max)(found[0].slabs[0].half[0], found[0].slabs[0].half[1]), 3, 0.002);
    }

    Box(t, 2, 1, 0, 3, 2, 3);
    found = FindSurfaces(t);
    int low = 0;
    for (const Surface &s : found) {
      low += std::fabs(s.corners[0].z - s_z - 0.2) < 0.05;
    }
    Expect("no floor inside a pillar", low, 1, 0);
    Expect("a pillar is a hole", found.empty() ? -1 : static_cast<double>(found.back().holes.size()), 1, 0);

    for (const double thick : {0.02, 0.05, 0.1, 0.15, 0.3, 1.0}) {
      t.clear();
      Box(t, 0, 0, -0.2, 10, 4, 0);
      Box(t, 6, 0, 0, 6 + thick, 4, 3);
      found = FindSurfaces(t);
      // A thick wall has a floor on top as well.
      std::erase_if(found, [](const Surface &s) { return s.corners[0].z - s_z > 1; });
      char name[64];
      snprintf(name, sizeof name, "a room each side of a %.2f m wall, turned %.1f", thick, turn);
      Expect(name, static_cast<double>(found.size()), 2, 0);
      if (found.size() == 2) {
        Expect(name, found[0].area, (3.7 - thick) * 4, 0.45);
        Expect(name, found[1].area, 5.7 * 4, 0.45);
      }
    }
    t.clear();
    Box(t, 0, 0, -0.2, 10, 4, 0);
    Box(t, 6, 0, 0, 6.1, 2.5, 3);
    Expect("a wall with a way past it", static_cast<double>(FindSurfaces(t).size()), 1, 0);

    // A person's width from what is solid.
    t.clear();
    Box(t, 0, 0, -0.2, 10, 4, 0);
    Box(t, 5, 0, 0, 5.1, 4, 1.1);
    Box(t, 2, 2, 0, 2.1, 2.1, 1.1);
    Box(t, 8, 1, 0, 9, 1.2, 0.3);
    found = FindSurfaces(t);
    for (const double far : {0.1, 0.2, 0.27}) {
      Expect("beside a railing", On(found, 5 - far, 2), 0, 0);
      Expect("beside a railing", On(found, 5.1 + far, 2), 0, 0);
      Expect("beside a post", On(found, 2 - far, 2.05), 0, 0);
      Expect("beside a post", On(found, 2.05, 2.1 + far), 0, 0);
    }
    Expect("clear of a railing", On(found, 4.6, 2), 1, 0);
    Expect("clear of a post", On(found, 1.6, 2.05), 1, 0);
    Expect("beside a kerb", On(found, 8.5, 1.3), 1, 0);
    Expect("at an open edge", On(found, 0.03, 3), 1, 0);
    bool clear = false;
    for (const Surface &s : found) {
      for (const bool each : s.holesClear) {
        clear = clear || each;
      }
    }
    Expect("a post's hole is clear of it", clear, 1, 0);
    t.clear();
    Box(t, 0, 0, -0.2, 10, 4, 0);
    Box(t, 5, 0, 0, 5.1, 4, 1.1);
    found = FindSurfaces(t);
    Expect("floors beside a railing", static_cast<double>(found.size()), 2, 0);
    for (const Surface &s : found) {
      Expect("collision goes up to a railing", s.slabs.size() == 1 ? s.slabs[0].half[0] * s.slabs[0].half[1] * 4 : 0, 19.6, 0.4);
    }

    // Ways through: wide enough for a person, narrower, and too narrow for anyone.
    for (const double wide : {1.0, 0.7, 0.5, 0.4, 0.2}) {
      for (const double thick : {0.1, 0.5}) {
        t.clear();
        Box(t, 0, 0, -0.2, 10, 4, 0);
        Box(t, 5, 0, 0, 5 + thick, 2 - wide / 2, 3);
        Box(t, 5, 2 + wide / 2, 0, 5 + thick, 4, 3);
        found = FindSurfaces(t);
        bool through = true;
        for (double x = 4; x <= 6.5; x += 0.05) {
          bool any = false;
          for (double y = 1.5; y <= 2.5; y += 0.025) {
            any = any || On(found, x, y, -0.1, 0.1);
          }
          through = through && any;
        }
        char name[64];
        snprintf(name, sizeof name, "a way %.1f m wide through a %.1f m wall, turned %.1f", wide, thick, turn);
        Expect(name, through, wide > 0.3, 0);
      }
    }

    // Stairs between two walls, from one room up to another.
    for (const double wide : {1.2, 0.7, 0.6}) {
      t.clear();
      Box(t, 0, -3, -0.2, 4, 0, 0);
      for (int i = 0; i < 8; ++i) {
        Box(t, 2 - wide / 2, i * 0.28, -0.2, 2 + wide / 2, (i + 1) * 0.28, (i + 1) * 0.18);
      }
      const double end = 8 * 0.28;
      Box(t, 0, end, -0.2, 4, end + 3, 9 * 0.18);
      Box(t, 0, 0, 0, 2 - wide / 2, end, 4);
      Box(t, 2 + wide / 2, 0, 0, 4, end, 4);
      found = FindSurfaces(t);
      bool through = true;
      for (double y = -1; y <= end + 1; y += 0.02) {
        bool any = false;
        for (double x = 1.75; x <= 2.25; x += 0.025) {
          any = any || On(found, x, y, -1, 2);
        }
        through = through && any;
      }
      char name[64];
      snprintf(name, sizeof name, "stairs %.1f m wide between walls, turned %.1f", wide, turn);
      Expect(name, through, 1, 0);
    }

    // Walls on all sides of a room, with a ceiling that has only its top, as the floor over it.
    t.clear();
    Box(t, 0, 0, -0.2, 10, 10, 0);
    Box(t, 3, 3, 0, 7, 3.1, 3);
    Box(t, 3, 6.9, 0, 7, 7, 3);
    Box(t, 3, 3.1, 0, 3.1, 6.9, 3);
    Box(t, 6.9, 3.1, 0, 7, 6.9, 3);
    for (const auto &[x, y] : {std::pair{3.0, 3.0}, {7.0, 3.0}, {7.0, 7.0}, {3.0, 3.0}, {7.0, 7.0}, {3.0, 7.0}}) {
      Corner(t, x, y, 3.1);
    }
    found = FindSurfaces(t);
    int level = 0;
    for (const Surface &s : found) {
      level += std::fabs(s.corners[0].z - s_z) < 0.05;
    }
    Expect("a closed room inside another", level, 2, 0);

    t.clear();
    Box(t, 0, 0, 0, 5, 2, 0.2);
    Box(t, 0, 2, 0, 2, 6, 0.2);
    found = FindSurfaces(t);
    Expect("an L is one floor", static_cast<double>(found.size()), 1, 0);
    if (found.size() == 1) {
      Expect("the L's corners", static_cast<double>(found[0].corners.size()), 6, 0);
      Expect("the L's boxes", static_cast<double>(found[0].slabs.size()), 2, 0);
    }

    t.clear();
    Box(t, 0, 0, 0, 5, 5, 0.2);
    Box(t, 0, 0, 2.5, 5, 5, 2.7);
    Expect("two storeys", static_cast<double>(FindSurfaces(t).size()), 2, 0);

    t.clear();
    Box(t, 0, 0, 0, 5, 5, 0.2);
    Box(t, 0, 0, 1.2, 5, 5, 1.4);
    Expect("no room under a low roof", static_cast<double>(FindSurfaces(t).size()), 1, 0);

    t.clear();
    Box(t, 0, 0, 0, 0.1, 4, 3);
    Expect("a thin wall has no floor", static_cast<double>(FindSurfaces(t).size()), 0, 0);

    t.clear();
    Box(t, 0, 0, 0, 5, 3, 0.2);
    Box(t, 0, 3, 0, 5, 6, 0.45);
    found = FindSurfaces(t);
    Expect("one step between two floors", static_cast<double>(found.size()), 3, 0);
  }
  {
    // Both sides of every triangle, as parts marked two-sided have.
    std::vector<double> open;
    for (int i = 0; i < 8; ++i) {
      Box(open, 0, i * 0.3, (i + 1) * 0.2 - 0.02, 2, i * 0.3 + 0.26, (i + 1) * 0.2);
    }
    const size_t had = open.size();
    for (size_t i = 0; i < had; i += 9) {
      for (const size_t corner : {0, 6, 3}) {
        for (size_t axis = 0; axis < 3; ++axis) {
          const double value = open[i + corner + axis];
          open.push_back(value);
        }
      }
    }
    const auto found = FindSurfaces(open);
    Expect("two-sided open steps", found.size() == 1 && found[0].stairs ? 1 : 0, 1, 0);
  }

  {
    // A closed box, a wall round a room with a way in, and a low kerb, on a floor of cells 0.1 m wide.
    s_turn = s_x = s_y = s_z = 0;
    std::vector<double> t, cells;
    Box(t, 1, 1, 0, 3, 3, 4);
    Box(t, 5, 1, 0, 5.1, 4, 3);
    Box(t, 5, 4, 0, 8, 4.1, 3);
    Box(t, 8, 1, 0, 8.1, 4, 3);
    Box(t, 5, 1, 0, 6, 1.1, 3);
    Box(t, 5, 1, 3, 8.1, 4.1, 3.1);
    Box(t, 1, 5, 0, 3, 5.3, 0.2);
    for (int i = 0; i < 100; ++i) {
      for (int j = 0; j < 70; ++j) {
        cells.insert(cells.end(), {i * 0.1, j * 0.1, 0.0});
      }
    }
    const auto blocked = FindBlocked(t, cells, 0.1, 0.1, 0.45, 1.5);
    const auto at = [&](double x, double y) { return blocked[std::lround(x * 10) * 70 + std::lround(y * 10)]; };
    Expect("inside a closed box", at(2, 2), 2, 0);
    Expect("beside it", at(3.5, 2), 0, 0);
    Expect("a thin wall", at(5, 2.5), 2, 0);
    Expect("inside a room", at(6.5, 2.5), 0, 0);
    Expect("its way in", at(7, 1), 0, 0);
    Expect("a kerb", at(2, 5.1), 1, 0);
  }

  // A spiral: twelve steps round a post.
  s_turn = s_x = s_y = s_z = 0;
  std::vector<double> t;
  for (int i = 0; i < 12; ++i) {
    const double a = i * 0.4, b = (i + 1) * 0.4, z = (i + 1) * 0.2;
    const double p[4][2] = {{0.4 * std::cos(a), 0.4 * std::sin(a)}, {1.8 * std::cos(a), 1.8 * std::sin(a)}, {1.8 * std::cos(b), 1.8 * std::sin(b)}, {0.4 * std::cos(b), 0.4 * std::sin(b)}};
    for (const int n : {0, 1, 2, 0, 2, 3}) {
      Corner(t, p[n][0], p[n][1], z);
    }
  }
  const auto spiral = FindSurfaces(t);
  int stairs = 0;
  for (const Surface &s : spiral) {
    stairs += s.stairs;
  }
  Expect("a spiral's steps", stairs, 12, 0);
  printf(s_failed ? "%d failed\n" : "all pass\n", s_failed);
  return s_failed ? 1 : 0;
}
