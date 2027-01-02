#include "Surfaces.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <map>
#include <unordered_map>
#include <unordered_set>

namespace meshshape {

namespace {

constexpr double kPi = 3.14159265358979323846;
// A person: how tall, how steep a floor they stand on, and how high a step they take.
constexpr double kTall = 1.8, kSteepest = 0.695, kClimb = 0.42;
// What is this low on the floor is stepped over.
constexpr double kLow = 0.4;
// Cells are this big, and bigger for a mesh whose level parts would have more than kMostCells of them.
constexpr double kStep = 0.05;
constexpr double kMostCells = 1.5e6;
// Cells this near a plane and facing this nearly the same way are one surface; the second pair is for uneven ground.
constexpr double kPlane = 0.02, kFacing = 0.985, kLoosePlane = 0.12, kLooseFacing = 0.85;
// A floor has room for a square of this side, and is no smaller than this.
constexpr double kRoom = 0.65, kLeastFloor = 0.5;
// A step is at least this wide and no deeper, and this much higher than the one before it.
constexpr double kStepWide = 0.45, kStepDeep = 0.75, kLeastRise = 0.04;
// What is this little above or below a floor, and too small to be one, is part of it.
constexpr double kBump = 0.1;
// A strip narrower than this, such as the rounded edge of a step, belongs to what it is beside.
constexpr double kStrip = 0.11;
// The middle of a person stays this far from what is solid, and this far where the way is narrow.
constexpr double kClear = 0.3, kSqueeze = 0.15;
// A piece of floor smaller than this gets no way made to it when it is cut off by that.
constexpr double kLeastPiece = 0.1;
constexpr double kGap = 0.15;
constexpr double kJoin = 0.035;
constexpr double kLeastHole = 0.06;
// Outlines are drawn this much bigger, so that those side by side meet.
constexpr double kOverlap = 0.01;
constexpr double kSlabThick = 0.1, kStairsThick = 0.2, kStairsSunk = 0.5;
constexpr int kMostSlabs = 10;
constexpr double kLeastSlab = 0.12;

struct P2 {
  double u = 0, v = 0;
};

struct Cell {
  int i = 0, j = 0;
  double z = 0;
  double nu = 0, nv = 0, nz = 1;
  int beside[4] = {-1, -1, -1, -1};
  int patch = -1;
};

constexpr int kSides[4][2] = {{1, 0}, {0, 1}, {-1, 0}, {0, -1}};

struct Triangle {
  P2 p[3];
  double z[3];
  double nu, nv, nz;
};

// z = a + b u + c v
struct Plane {
  double a = 0, b = 0, c = 0;
  double At(double u, double v) const { return a + b * u + c * v; }
};

struct Patch {
  std::vector<int> cells;
  Plane plane;
  double room = 0;
  bool loose = false;
  bool floor = false, tread = false, used = false;
};

double Cross(const P2 &a, const P2 &b, const P2 &c) { return (b.u - a.u) * (c.v - a.v) - (b.v - a.v) * (c.u - a.u); }

double AreaOf(const std::vector<P2> &aPoints) {
  double area = 0;
  for (size_t i = 0; i < aPoints.size(); ++i) {
    const P2 &a = aPoints[i], &b = aPoints[(i + 1) % aPoints.size()];
    area += a.u * b.v - a.v * b.u;
  }
  return area / 2;
}

// Cuts a polygon to the side of a line where (axis - at) * sign is not less than 0.
struct P3 {
  double c[3];
};
void Clip(std::vector<P3> &aPoly, std::vector<P3> &aSpare, int aAxis, double aAt, double aSign) {
  aSpare.clear();
  for (size_t i = 0; i < aPoly.size(); ++i) {
    const P3 &a = aPoly[i], &b = aPoly[(i + 1) % aPoly.size()];
    const double da = (a.c[aAxis] - aAt) * aSign, db = (b.c[aAxis] - aAt) * aSign;
    if (da >= 0) {
      aSpare.push_back(a);
    }
    if ((da >= 0) != (db >= 0)) {
      const double t = da / (da - db);
      aSpare.push_back({{a.c[0] + (b.c[0] - a.c[0]) * t, a.c[1] + (b.c[1] - a.c[1]) * t, a.c[2] + (b.c[2] - a.c[2]) * t}});
    }
  }
  aPoly.swap(aSpare);
}

bool HeightIn(const Triangle &t, double u, double v, double &aZ) {
  const P2 p{u, v};
  const double all = Cross(t.p[0], t.p[1], t.p[2]);
  if (std::fabs(all) < 1e-12) {
    return false;
  }
  const double a = Cross(t.p[1], t.p[2], p) / all, b = Cross(t.p[2], t.p[0], p) / all, c = 1 - a - b;
  if (a < -1e-6 || b < -1e-6 || c < -1e-6) {
    return false;
  }
  aZ = a * t.z[0] + b * t.z[1] + c * t.z[2];
  return true;
}

struct Solid {
  int64_t column;
  double low, high;
};

class Finder {
public:
  std::vector<Surface> Run(const std::vector<double> &aTriangles) {
    if (!Load(aTriangles)) {
      return {};
    }
    MakeCells();
    JoinCells();
    Grow(kPlane, kFacing, false);
    GiveStrips();
    JoinLevel();
    Sort();
    MakeFlights();
    MakeSmallSteps();
    // What is left is uneven, or made of narrow pieces nearly level with each other.
    GrowRest();
    SplitFloors();
    for (size_t i = 0; i < m_patches.size(); ++i) {
      if (m_patches[i].floor) {
        MakeFloor(static_cast<int>(i));
      }
    }
    std::sort(m_floors.begin(), m_floors.end(), [](const Surface &a, const Surface &b) { return a.area < b.area; });
    std::vector<Surface> all = std::move(m_stairs);
    all.insert(all.end(), std::make_move_iterator(m_floors.begin()), std::make_move_iterator(m_floors.end()));
    return all;
  }

private:
  std::vector<Triangle> m_triangles;
  double m_x = 0, m_y = 0, m_z = 0, m_cos = 1, m_sin = 0;
  double m_step = kStep, m_lowU = 0, m_lowV = 0;
  int m_wide = 0, m_deep = 0;
  std::vector<Cell> m_cells;
  std::unordered_map<int64_t, std::pair<int, int>> m_columns; // first cell and how many
  std::vector<Solid> m_solids; // by column
  std::vector<Patch> m_patches;
  std::vector<Surface> m_stairs, m_floors;
  // Triangles that can be stood on, by the squares of kBucket metres they touch.
  static constexpr double kBucket = 0.25;
  std::unordered_map<int64_t, std::vector<int>> m_buckets;

  static int64_t Key(int64_t i, int64_t j) { return (i << 32) ^ (j & 0xFFFFFFFF); }
  double U(int i) const { return m_lowU + (i + 0.5) * m_step; }
  double V(int j) const { return m_lowV + (j + 0.5) * m_step; }
  Point World(const P2 &p, double z) const {
    return {m_x + p.u * m_cos - p.v * m_sin, m_y + p.u * m_sin + p.v * m_cos, m_z + z};
  }
  Point Turned(double u, double v, double z) const { return {u * m_cos - v * m_sin, u * m_sin + v * m_cos, z}; }

  // The way most of the edges of its level parts run, in radians from 0 to a quarter turn. Outlines come out straight, and
  // collision fits, when the cells run the same way.
  static double Direction(const std::vector<double> &t) {
    std::map<std::array<int64_t, 6>, std::pair<int, std::array<double, 2>>> edges;
    const auto round = [](double value) { return static_cast<int64_t>(std::llround(value * 1000)); };
    for (size_t i = 0; i + 8 < t.size(); i += 9) {
      const double ux = t[i + 3] - t[i], uy = t[i + 4] - t[i + 1], uz = t[i + 5] - t[i + 2];
      const double vx = t[i + 6] - t[i], vy = t[i + 7] - t[i + 1], vz = t[i + 8] - t[i + 2];
      const double nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx;
      if (nz < kSteepest * std::sqrt(nx * nx + ny * ny + nz * nz) || nz <= 0) {
        continue;
      }
      for (int e = 0; e < 3; ++e) {
        const double *a = &t[i + e * 3], *b = &t[i + (e + 1) % 3 * 3];
        std::array<int64_t, 3> p{round(a[0]), round(a[1]), round(a[2])}, q{round(b[0]), round(b[1]), round(b[2])};
        if (q < p) {
          std::swap(p, q);
        }
        auto &edge = edges[{p[0], p[1], p[2], q[0], q[1], q[2]}];
        ++edge.first;
        edge.second = {b[0] - a[0], b[1] - a[1]};
      }
    }
    constexpr int kBins = 360;
    std::vector<double> bins(kBins, 0.0);
    const auto angle = [](const std::array<double, 2> &d) {
      const double a = std::fmod(std::atan2(d[1], d[0]) + 2 * kPi, kPi / 2);
      return a >= kPi / 2 ? 0.0 : a;
    };
    // An edge between two triangles of one floor says nothing of the way it runs.
    for (const auto &[key, edge] : edges) {
      if (edge.first == 1) {
        bins[static_cast<int>(angle(edge.second) / (kPi / 2) * kBins) % kBins] += std::hypot(edge.second[0], edge.second[1]);
      }
    }
    int best = 0;
    const auto about = [&](int b) { return bins[b] + bins[(b + 1) % kBins] + bins[(b + kBins - 1) % kBins]; };
    for (int b = 1; b < kBins; ++b) {
      if (about(b) > about(best) + 1e-9) {
        best = b;
      }
    }
    const double middle = (best + 0.5) / kBins * kPi / 2;
    double sum = 0, weight = 0;
    for (const auto &[key, edge] : edges) {
      double off = angle(edge.second) - middle;
      off -= std::round(off / (kPi / 2)) * kPi / 2;
      if (edge.first == 1 && std::fabs(off) < 1.5 * kPi / 2 / kBins) {
        const double length = std::hypot(edge.second[0], edge.second[1]);
        sum += off * length;
        weight += length;
      }
    }
    return weight > 0 ? middle + sum / weight : 0.0;
  }

  bool Load(const std::vector<double> &t) {
    if (t.size() < 9) {
      return false;
    }
    m_x = t[0], m_y = t[1], m_z = t[2];
    std::vector<double> near(t.size());
    for (size_t i = 0; i < t.size(); i += 3) {
      near[i] = t[i] - m_x, near[i + 1] = t[i + 1] - m_y, near[i + 2] = t[i + 2] - m_z;
    }
    const double turn = Direction(near);
    m_cos = std::cos(turn), m_sin = std::sin(turn);
    double highU = -1e30, highV = -1e30;
    m_lowU = m_lowV = 1e30;
    for (size_t i = 0; i + 8 < near.size(); i += 9) {
      Triangle out{};
      for (int c = 0; c < 3; ++c) {
        const double x = near[i + c * 3], y = near[i + c * 3 + 1];
        out.p[c] = {x * m_cos + y * m_sin, -x * m_sin + y * m_cos};
        out.z[c] = near[i + c * 3 + 2];
      }
      const double au = out.p[1].u - out.p[0].u, av = out.p[1].v - out.p[0].v, az = out.z[1] - out.z[0];
      const double bu = out.p[2].u - out.p[0].u, bv = out.p[2].v - out.p[0].v, bz = out.z[2] - out.z[0];
      out.nu = av * bz - az * bv, out.nv = az * bu - au * bz, out.nz = au * bv - av * bu;
      const double size = std::sqrt(out.nu * out.nu + out.nv * out.nv + out.nz * out.nz);
      if (!(size > 1e-10)) {
        continue;
      }
      out.nu /= size, out.nv /= size, out.nz /= size;
      for (const P2 &p : out.p) {
        m_lowU = (std::min)(m_lowU, p.u), m_lowV = (std::min)(m_lowV, p.v);
        highU = (std::max)(highU, p.u), highV = (std::max)(highV, p.v);
      }
      m_triangles.push_back(out);
    }
    if (m_triangles.empty()) {
      return false;
    }
    double level = 0;
    for (const Triangle &each : m_triangles) {
      level += std::fabs(each.nz) >= kSteepest ? std::fabs(Cross(each.p[0], each.p[1], each.p[2])) / 2 : 0;
    }
    m_step = (std::max)(kStep, std::sqrt(level / kMostCells));
    m_lowU -= m_step / 2, m_lowV -= m_step / 2;
    m_wide = static_cast<int>((highU - m_lowU) / m_step) + 2, m_deep = static_cast<int>((highV - m_lowV) / m_step) + 2;
    return true;
  }

  void MakeCells() {
    struct Level {
      int64_t column;
      double z;
      int triangle;
      bool stand;
    };
    std::vector<Level> levels;
    std::vector<Solid> &solids = m_solids;
    std::vector<P3> row, cell, spare;
    for (size_t index = 0; index < m_triangles.size(); ++index) {
      const Triangle &t = m_triangles[index];
      const auto [lowU, highU] = std::minmax({t.p[0].u, t.p[1].u, t.p[2].u});
      const auto [lowV, highV] = std::minmax({t.p[0].v, t.p[1].v, t.p[2].v});
      const int i0 = (std::max)(0, static_cast<int>((lowU - m_lowU) / m_step)), i1 = (std::min)(m_wide - 1, static_cast<int>((highU - m_lowU) / m_step));
      const int j0 = (std::max)(0, static_cast<int>((lowV - m_lowV) / m_step)), j1 = (std::min)(m_deep - 1, static_cast<int>((highV - m_lowV) / m_step));
      const bool stand = t.nz >= kSteepest;
      if (stand) {
        for (int a = static_cast<int>(std::floor(lowU / kBucket)); a <= static_cast<int>(std::floor(highU / kBucket)); ++a) {
          for (int b = static_cast<int>(std::floor(lowV / kBucket)); b <= static_cast<int>(std::floor(highV / kBucket)); ++b) {
            m_buckets[Key(a, b)].push_back(static_cast<int>(index));
          }
        }
      }
      if (std::fabs(t.nz) >= kSteepest) {
        for (int j = j0; j <= j1; ++j) {
          for (int i = i0; i <= i1; ++i) {
            double z;
            if (HeightIn(t, U(i), V(j), z)) {
              levels.push_back({Key(i, j), z, static_cast<int>(index), stand});
            }
          }
        }
        continue;
      }
      // Walls can be thinner than a cell, so every cell they touch has them.
      for (int j = j0; j <= j1; ++j) {
        row.clear();
        for (int c = 0; c < 3; ++c) {
          row.push_back({{t.p[c].u, t.p[c].v, t.z[c]}});
        }
        Clip(row, spare, 1, m_lowV + j * m_step, 1);
        Clip(row, spare, 1, m_lowV + (j + 1) * m_step, -1);
        if (row.empty()) {
          continue;
        }
        double from = 1e30, to = -1e30;
        for (const P3 &p : row) {
          from = (std::min)(from, p.c[0]), to = (std::max)(to, p.c[0]);
        }
        const int first = (std::max)(i0, static_cast<int>((from - m_lowU) / m_step)), last = (std::min)(i1, static_cast<int>((to - m_lowU) / m_step));
        for (int i = first; i <= last; ++i) {
          cell = row;
          Clip(cell, spare, 0, m_lowU + i * m_step, 1);
          Clip(cell, spare, 0, m_lowU + (i + 1) * m_step, -1);
          if (cell.empty()) {
            continue;
          }
          double low = 1e30, high = -1e30;
          for (const P3 &p : cell) {
            low = (std::min)(low, p.c[2]), high = (std::max)(high, p.c[2]);
          }
          solids.push_back({Key(i, j), low, high});
        }
      }
    }
    std::sort(levels.begin(), levels.end(), [](const Level &a, const Level &b) { return a.column != b.column ? a.column < b.column : a.z < b.z; });
    std::sort(solids.begin(), solids.end(), [](const Solid &a, const Solid &b) { return a.column < b.column; });

    size_t solid = 0;
    for (size_t first = 0; first < levels.size();) {
      size_t last = first;
      while (last < levels.size() && levels[last].column == levels[first].column) {
        ++last;
      }
      const int64_t column = levels[first].column;
      while (solid < solids.size() && solids[solid].column < column) {
        ++solid;
      }
      size_t solidEnd = solid;
      while (solidEnd < solids.size() && solids[solidEnd].column == column) {
        ++solidEnd;
      }
      const int start = static_cast<int>(m_cells.size());
      for (size_t n = first; n < last; ++n) {
        const Level &level = levels[n];
        if (!level.stand) {
          continue;
        }
        bool free = true;
        for (size_t over = n + 1; free && over < last; ++over) {
          const double room = levels[over].z - level.z;
          if (room < kPlane) {
            // Two sheets this close are one floor, and the upper one is stood on. One that faces down is the back of this one.
            free = !levels[over].stand;
            continue;
          }
          free = room >= kTall;
          break;
        }
        for (size_t s = solid; free && s < solidEnd; ++s) {
          free = solids[s].high <= level.z + kLow || solids[s].low >= level.z + kTall;
        }
        if (free) {
          Cell made;
          made.i = static_cast<int>(column >> 32), made.j = static_cast<int>(static_cast<int32_t>(column & 0xFFFFFFFF));
          made.z = level.z;
          const Triangle &t = m_triangles[level.triangle];
          made.nu = t.nu, made.nv = t.nv, made.nz = t.nz;
          m_cells.push_back(made);
        }
      }
      if (static_cast<int>(m_cells.size()) > start) {
        m_columns[column] = {start, static_cast<int>(m_cells.size()) - start};
      }
      first = last;
    }
  }

  void JoinCells() {
    for (Cell &cell : m_cells) {
      for (int side = 0; side < 4; ++side) {
        // A gap this narrow, as between steps of open stairs, is walked over.
        for (int far = 1; far <= (std::max)(1, static_cast<int>(kGap / m_step)) && cell.beside[side] < 0; ++far) {
          const auto found = m_columns.find(Key(cell.i + kSides[side][0] * far, cell.j + kSides[side][1] * far));
          if (found == m_columns.end()) {
            continue;
          }
          double nearest = (std::max)(kClimb, m_step * 1.1);
          for (int n = found->second.first; n < found->second.first + found->second.second; ++n) {
            const double off = std::fabs(m_cells[n].z - cell.z);
            if (off <= nearest) {
              nearest = off, cell.beside[side] = n;
            }
          }
        }
      }
    }
  }

  void Grow(double aPlane, double aFacing, bool aLoose) {
    std::vector<int> queue;
    for (size_t start = 0; start < m_cells.size(); ++start) {
      if (m_cells[start].patch >= 0) {
        continue;
      }
      const Cell seed = m_cells[start];
      Patch patch;
      patch.loose = aLoose;
      const int id = static_cast<int>(m_patches.size());
      queue.assign(1, static_cast<int>(start));
      m_cells[start].patch = id;
      for (size_t head = 0; head < queue.size(); ++head) {
        for (const int other : m_cells[queue[head]].beside) {
          if (other < 0 || m_cells[other].patch >= 0) {
            continue;
          }
          const Cell &next = m_cells[other];
          const double plane = seed.z - (seed.nu * (next.i - seed.i) + seed.nv * (next.j - seed.j)) * m_step / seed.nz;
          if (next.nu * seed.nu + next.nv * seed.nv + next.nz * seed.nz >= aFacing && std::fabs(next.z - plane) <= aPlane) {
            m_cells[other].patch = id;
            queue.push_back(other);
          }
        }
      }
      patch.cells = queue;
      Measure(patch);
      m_patches.push_back(std::move(patch));
    }
  }

  // The plane of a patch, and the side of the largest square there is room for.
  void Measure(Patch &aPatch) {
    double n = 0, u = 0, v = 0, z = 0;
    for (const int c : aPatch.cells) {
      n += 1, u += U(m_cells[c].i), v += V(m_cells[c].j), z += m_cells[c].z;
    }
    u /= n, v /= n, z /= n;
    double uu = 0, uv = 0, vv = 0, uz = 0, vz = 0;
    int i0 = 1 << 30, j0 = 1 << 30, i1 = -1, j1 = -1;
    for (const int c : aPatch.cells) {
      const Cell &cell = m_cells[c];
      const double du = U(cell.i) - u, dv = V(cell.j) - v, dz = cell.z - z;
      uu += du * du, uv += du * dv, vv += dv * dv, uz += du * dz, vz += dv * dz;
      i0 = (std::min)(i0, cell.i), j0 = (std::min)(j0, cell.j), i1 = (std::max)(i1, cell.i), j1 = (std::max)(j1, cell.j);
    }
    const double det = uu * vv - uv * uv;
    double b = 0, c = 0;
    if (det > 1e-9 * uu * vv && det > 1e-12) {
      b = (uz * vv - vz * uv) / det, c = (vz * uu - uz * uv) / det;
    }
    if (std::hypot(b, c) < 0.003) {
      b = c = 0;
    }
    aPatch.plane = {z - b * u - c * v, b, c};

    const int wide = i1 - i0 + 1;
    std::vector<int> above(static_cast<size_t>(wide) + 1, 0), now(static_cast<size_t>(wide) + 1, 0);
    std::vector<uint8_t> mask(static_cast<size_t>(wide) * (j1 - j0 + 1), 0);
    for (const int cell : aPatch.cells) {
      mask[static_cast<size_t>(m_cells[cell].j - j0) * wide + (m_cells[cell].i - i0)] = 1;
    }
    int most = 0;
    for (int j = 0; j <= j1 - j0; ++j) {
      for (int i = 1; i <= wide; ++i) {
        now[i] = mask[static_cast<size_t>(j) * wide + i - 1] ? 1 + (std::min)({now[i - 1], above[i], above[i - 1]}) : 0;
        most = (std::max)(most, now[i]);
      }
      above.swap(now);
      now[0] = 0;
    }
    aPatch.room = most * m_step;
  }

  double SizeOf(const Patch &aPatch) const { return aPatch.cells.size() * m_step * m_step; }

  // Where a patch meets others: how many sides of cells, their height over it, and the way to them.
  struct Border {
    int sides = 0;
    double rise = 0, u = 0, v = 0;
  };
  std::map<int, Border> BordersOf(int aPatch) const {
    std::map<int, Border> out;
    for (const int c : m_patches[aPatch].cells) {
      for (int side = 0; side < 4; ++side) {
        const int other = m_cells[c].beside[side];
        if (other >= 0 && m_cells[other].patch != aPatch) {
          Border &border = out[m_cells[other].patch];
          ++border.sides;
          border.rise += m_cells[other].z - m_cells[c].z;
          border.u += kSides[side][0], border.v += kSides[side][1];
        }
      }
    }
    for (auto &[id, border] : out) {
      border.rise /= border.sides;
    }
    return out;
  }

  void Give(int aFrom, int aTo) {
    for (const int c : m_patches[aFrom].cells) {
      m_cells[c].patch = aTo;
      m_patches[aTo].cells.push_back(c);
    }
    m_patches[aFrom].cells.clear();
  }

  // Gives the cells of narrow strips to the surface beside them that is nearest in height.
  void GiveStrips() {
    std::vector<int> loose;
    for (Patch &patch : m_patches) {
      if (patch.room < kStrip) {
        for (const int c : patch.cells) {
          m_cells[c].patch = -1;
          loose.push_back(c);
        }
        patch.cells.clear();
      }
    }
    for (int round = 0; round < 4 && !loose.empty(); ++round) {
      std::vector<std::pair<int, int>> found;
      std::vector<int> left;
      for (const int c : loose) {
        int best = -1;
        double nearest = kBump;
        for (const int other : m_cells[c].beside) {
          if (other < 0 || m_cells[other].patch < 0) {
            continue;
          }
          const double off = std::fabs(m_patches[m_cells[other].patch].plane.At(U(m_cells[c].i), V(m_cells[c].j)) - m_cells[c].z);
          if (off < nearest) {
            nearest = off, best = m_cells[other].patch;
          }
        }
        if (best >= 0) {
          found.push_back({c, best});
        } else {
          left.push_back(c);
        }
      }
      for (const auto &[c, patch] : found) {
        m_cells[c].patch = patch;
        m_patches[patch].cells.push_back(c);
      }
      loose.swap(left);
    }
    for (const int c : loose) {
      Patch patch;
      patch.cells = {c};
      patch.plane.a = m_cells[c].z;
      m_cells[c].patch = static_cast<int>(m_patches.size());
      m_patches.push_back(std::move(patch));
    }
  }

  // Pieces side by side on very nearly one plane are one surface, such as the boards of a step.
  void JoinLevel() {
    std::vector<int> order;
    for (size_t i = 0; i < m_patches.size(); ++i) {
      if (m_patches[i].room >= kStrip) {
        order.push_back(static_cast<int>(i));
      }
    }
    std::sort(order.begin(), order.end(), [&](int a, int b) { return m_patches[a].cells.size() < m_patches[b].cells.size(); });
    for (const int id : order) {
      const Patch &patch = m_patches[id];
      const P2 middle = MiddleOf(id);
      int best = -1, sides = static_cast<int>(0.1 / m_step);
      for (const auto &[other, border] : BordersOf(id)) {
        const Patch &next = m_patches[other];
        const bool larger = next.cells.size() > patch.cells.size() || (next.cells.size() == patch.cells.size() && other > id);
        if (larger && border.sides >= sides && std::fabs(border.rise) <= kJoin && std::hypot(next.plane.b - patch.plane.b, next.plane.c - patch.plane.c) < 0.1 &&
            std::fabs(next.plane.At(middle.u, middle.v) - patch.plane.At(middle.u, middle.v)) <= kJoin) {
          best = other, sides = border.sides;
        }
      }
      if (best >= 0) {
        Give(id, best);
        Measure(m_patches[best]);
      }
    }
  }

  std::vector<std::map<int, Border>> m_borders;

  void Sort() {
    for (Patch &patch : m_patches) {
      patch.floor = patch.room >= kRoom && SizeOf(patch) >= kLeastFloor;
    }
    // Small things on a floor, or let into it, are part of it.
    for (size_t i = 0; i < m_patches.size(); ++i) {
      if (m_patches[i].floor || m_patches[i].cells.empty()) {
        continue;
      }
      int best = -1, sides = 0;
      for (const auto &[id, border] : BordersOf(static_cast<int>(i))) {
        if (m_patches[id].floor && std::fabs(border.rise) <= kBump && border.sides > sides) {
          best = id, sides = border.sides;
        }
      }
      // A thin step of that height is still a step: it has something as high over it on its other side.
      if (best >= 0 && m_patches[i].room < 0.2) {
        Give(static_cast<int>(i), best);
      }
    }
    m_borders.resize(m_patches.size());
    for (size_t i = 0; i < m_patches.size(); ++i) {
      Patch &patch = m_patches[i];
      if (patch.cells.empty()) {
        continue;
      }
      m_borders[i] = BordersOf(static_cast<int>(i));
      const bool level = std::hypot(patch.plane.b, patch.plane.c) < 0.12;
      if (level && patch.room <= kStepDeep && patch.room >= 0.1 && SizeOf(patch) / patch.room >= kStepWide) {
        patch.tread = !m_borders[i].empty();
      }
    }
  }

  // The patch a step leads to, up or down.
  int Next(int aPatch, bool aUp) const {
    int best = -1, sides = static_cast<int>(kStepWide * 0.7 / m_step);
    for (const auto &[id, border] : m_borders[aPatch]) {
      const double rise = aUp ? border.rise : -border.rise;
      if (rise >= kLeastRise && rise <= kClimb && border.sides > sides && (m_patches[id].tread || m_patches[id].floor)) {
        best = id, sides = border.sides;
      }
    }
    return best;
  }

  void MakeFlights() {
    std::vector<int> order;
    for (size_t i = 0; i < m_patches.size(); ++i) {
      if (m_patches[i].tread) {
        order.push_back(static_cast<int>(i));
      }
    }
    const auto height = [&](int id) { return m_cells[m_patches[id].cells.front()].z; };
    std::sort(order.begin(), order.end(), [&](int a, int b) { return height(a) < height(b); });
    for (const int first : order) {
      if (m_patches[first].used) {
        continue;
      }
      std::vector<int> treads;
      int at = first, upper = -1;
      while (at >= 0) {
        if (!m_patches[at].tread || m_patches[at].used) {
          upper = at;
          break;
        }
        treads.push_back(at);
        m_patches[at].used = true;
        const int next = Next(at, true);
        // A wide step of the same flight runs on; one that leads on to another way up ends it.
        at = next;
      }
      const int lower = Next(first, false);
      // One level piece with nothing to step to on both sides is no stairs.
      if (treads.size() < 2 && (upper < 0 || lower < 0)) {
        for (const int id : treads) {
          m_patches[id].used = false;
        }
        continue;
      }
      if (MakeFlight(treads, lower, upper)) {
        for (const int id : treads) {
          m_patches[id].floor = false;
        }
      } else {
        for (const int id : treads) {
          m_patches[id].used = false;
        }
      }
    }
  }

  bool IsThere(const Plane &aPlane, double aNear, double u, double v) const {
    const auto found = m_buckets.find(Key(static_cast<int>(std::floor(u / kBucket)), static_cast<int>(std::floor(v / kBucket))));
    if (found == m_buckets.end()) {
      return false;
    }
    const double want = aPlane.At(u, v);
    for (const int index : found->second) {
      double z;
      if (HeightIn(m_triangles[index], u, v, z) && std::fabs(z - want) <= aNear) {
        return true;
      }
    }
    return false;
  }

  // Where a surface ends along a way, as metres from a point near its edge. False when it does not end there.
  bool EdgeAt(const Plane &aPlane, double aNear, double u, double v, double du, double dv, double aReach, double &aOut) const {
    double in = -aReach, out = aReach;
    if (!IsThere(aPlane, aNear, u + du * in, v + dv * in) || IsThere(aPlane, aNear, u + du * out, v + dv * out)) {
      return false;
    }
    for (int n = 0; n < 10; ++n) {
      const double middle = (in + out) / 2;
      (IsThere(aPlane, aNear, u + du * middle, v + dv * middle) ? in : out) = middle;
    }
    aOut = (in + out) / 2;
    return true;
  }

  // How far a patch reaches along a way and across it.
  struct Extent {
    double from = 1e30, to = -1e30, left = 1e30, right = -1e30;
  };
  Extent ExtentOf(int aPatch, double du, double dv) const {
    Extent out;
    const double half = (std::fabs(du) + std::fabs(dv)) * m_step / 2;
    // Along the way, only a few cells at an end are a corner and not the edge.
    std::vector<double> along, across;
    for (const int c : m_patches[aPatch].cells) {
      const double u = U(m_cells[c].i), v = V(m_cells[c].j);
      along.push_back(u * du + v * dv), across.push_back(-u * dv + v * du);
    }
    std::sort(along.begin(), along.end());
    std::sort(across.begin(), across.end());
    out.from = along.front() - half, out.to = along.back() + half;
    out.left = across.front() - half, out.right = across.back() + half;

    const double u0 = du, v0 = dv;
    const auto refine = [&](double &aEdge, double aFrom, double aTo, double eu, double ev, double su, double sv) {
      std::vector<double> found;
      for (int n = 1; n <= 7; ++n) {
        const double s = aFrom + (aTo - aFrom) * n / 8;
        const double sign = eu * u0 + ev * v0 != 0 ? (eu * u0 + ev * v0 > 0 ? 1 : -1) : (-eu * v0 + ev * u0 > 0 ? 1 : -1);
        double off;
        if (EdgeAt(m_patches[aPatch].plane, 0.03, eu * sign * aEdge + su * s, ev * sign * aEdge + sv * s, eu, ev, 2 * m_step, off)) {
          found.push_back(sign * off);
        }
      }
      if (found.size() >= 3) {
        std::sort(found.begin(), found.end());
        aEdge += found[found.size() / 2];
      }
    };
    const double from = out.from, to = out.to, left = out.left, right = out.right;
    refine(out.from, left, right, -du, -dv, -dv, du);
    refine(out.to, left, right, du, dv, -dv, du);
    refine(out.left, from, to, dv, -du, du, dv);
    refine(out.right, from, to, -dv, du, du, dv);
    return out;
  }

  double HeightOf(int aPatch, double u, double v) const { return m_patches[aPatch].plane.At(u, v); }

  P2 MiddleOf(int aPatch) const {
    P2 out;
    for (const int c : m_patches[aPatch].cells) {
      out.u += U(m_cells[c].i), out.v += V(m_cells[c].j);
    }
    out.u /= m_patches[aPatch].cells.size(), out.v /= m_patches[aPatch].cells.size();
    return out;
  }

  bool MakeFlight(const std::vector<int> &aTreads, int aLower, int aUpper) {
    // The way up, from the edges between one step and the next.
    std::vector<P2> ways;
    double sumU = 0, sumV = 0;
    const auto add = [&](int from, int to) {
      const auto found = m_borders[from].find(to);
      P2 way;
      if (found != m_borders[from].end()) {
        const double size = std::hypot(found->second.u, found->second.v);
        if (size > 0) {
          way = {found->second.u / size, found->second.v / size};
          sumU += found->second.u, sumV += found->second.v;
        }
      }
      ways.push_back(way);
    };
    if (aLower >= 0) {
      add(aLower, aTreads.front());
    }
    for (size_t i = 0; i + 1 < aTreads.size(); ++i) {
      add(aTreads[i], aTreads[i + 1]);
    }
    if (aUpper >= 0) {
      add(aTreads.back(), aUpper);
    }
    const double size = std::hypot(sumU, sumV);
    if (size <= 0) {
      return false;
    }
    double du = sumU / size, dv = sumV / size;
    if (std::fabs(du) > 0.9995) {
      du = du > 0 ? 1 : -1, dv = 0;
    } else if (std::fabs(dv) > 0.9995) {
      dv = dv > 0 ? 1 : -1, du = 0;
    }
    // Some of the steps can be worn or have something on them, so most have to agree and not all.
    const auto most = [](size_t count, size_t all) { return count * 5 >= all * 4; };
    size_t straight = 0;
    for (const P2 &way : ways) {
      straight += way.u * du + way.v * dv > 0.97;
    }

    std::vector<Extent> extents;
    std::vector<double> lefts, rights;
    for (const int id : aTreads) {
      extents.push_back(ExtentOf(id, du, dv));
      lefts.push_back(extents.back().left), rights.push_back(extents.back().right);
    }
    std::sort(lefts.begin(), lefts.end());
    std::sort(rights.begin(), rights.end());
    const double left = lefts[lefts.size() / 2], right = rights[(rights.size() - 1) / 2];
    size_t alike = 0;
    for (const Extent &extent : extents) {
      alike += std::fabs(extent.left - left) < 0.15 && std::fabs(extent.right - right) < 0.15;
    }
    if (!most(straight, ways.size()) || !most(alike, extents.size()) || right - left < kStepWide) {
      return MakeWinding(aTreads, aLower, aUpper);
    }

    // The line through the middle of the steps.
    const double n = static_cast<double>(aTreads.size());
    std::vector<double> t, z;
    double st = 0, sz = 0, stt = 0, stz = 0;
    for (size_t i = 0; i < aTreads.size(); ++i) {
      t.push_back((extents[i].from + extents[i].to) / 2);
      const P2 middle = MiddleOf(aTreads[i]);
      z.push_back(HeightOf(aTreads[i], middle.u, middle.v));
      st += t[i], sz += z[i], stt += t[i] * t[i], stz += t[i] * z[i];
    }
    const double middleAcross = (left + right) / 2;
    const auto at = [&](double along, double across) { return P2{along * du - across * dv, along * dv + across * du}; };
    const auto heightAt = [&](int id, double along) {
      const P2 p = at(along, middleAcross);
      return HeightOf(id, p.u, p.v);
    };
    double slope;
    if (aTreads.size() > 1) {
      slope = (stz - st * sz / n) / (stt - st * st / n);
    } else {
      slope = (heightAt(aUpper, extents[0].to) - heightAt(aLower, extents[0].from)) / (2 * (extents[0].to - extents[0].from));
    }
    if (!(slope > 0.05 && slope < 2.5)) {
      return false;
    }
    const double base = (sz - slope * st) / n;
    for (size_t i = 0; i < t.size(); ++i) {
      if (std::fabs(base + slope * t[i] - z[i]) > 0.07) {
        return MakeWinding(aTreads, aLower, aUpper);
      }
    }

    const double rise = aTreads.size() > 1 ? (z.back() - z.front()) / (n - 1) : (heightAt(aUpper, extents[0].to) - heightAt(aLower, extents[0].from)) / 2;
    const double low = aLower >= 0 ? heightAt(aLower, extents.front().from) : z.front() - rise;
    const double high = aUpper >= 0 ? heightAt(aUpper, extents.back().to) : z.back();
    const double from = extents.front().from, to = extents.back().to;

    Surface surface;
    surface.stairs = true;
    const auto corner = [&](double along, double across, double height) { surface.corners.push_back(World(at(along, across), height)); };
    corner(from, right, low), corner(from, left, low), corner(to, left, high), corner(to, right, high);
    // Across grows to the left of the way up, so the corners above run clockwise.
    std::reverse(surface.corners.begin(), surface.corners.end());
    surface.area = (to - from) * (right - left);

    // Collision has its top through the middle of each step, as the game's own has, and goes on into the ground.
    AddSlope(surface, at((low - base) / slope, middleAcross), low, at((high - base) / slope, middleAcross), high, (right - left) / 2, true);
    if (aUpper < 0) {
      // Nothing is above the top step, so it is stood on as a floor is.
      Slab top;
      top.middle = World(at(t.back(), middleAcross), z.back() - kSlabThick / 2);
      top.forward = Turned(du, dv, 0), top.right = Turned(dv, -du, 0);
      top.half[0] = (right - left) / 2, top.half[1] = (extents.back().to - extents.back().from) / 2, top.half[2] = kSlabThick / 2;
      top.stairs = true;
      surface.slabs.push_back(top);
    }
    m_stairs.push_back(std::move(surface));
    return true;
  }

  void AddSlope(Surface &aSurface, const P2 &aFrom, double aLow, const P2 &aTo, double aHigh, double aHalf, bool aSunk) {
    const double run = std::hypot(aTo.u - aFrom.u, aTo.v - aFrom.v), rise = aHigh - aLow, length = std::hypot(run, rise);
    if (length < 0.05 || run < 0.01) {
      return;
    }
    const double du = (aTo.u - aFrom.u) / run, dv = (aTo.v - aFrom.v) / run, across = run / length, up = rise / length;
    const double sunk = aSunk ? kStairsSunk : 0.02, along = (length - sunk) / 2, half = kStairsThick / 2;
    Slab slab;
    const double out = across * along + up * half;
    slab.middle = World({aFrom.u + du * out, aFrom.v + dv * out}, aLow + up * along - across * half);
    slab.forward = Turned(du * across, dv * across, up);
    slab.right = Turned(dv, -du, 0);
    slab.half[0] = aHalf, slab.half[1] = (length + sunk) / 2, slab.half[2] = half;
    slab.stairs = true;
    aSurface.slabs.push_back(slab);
  }

  // Stairs that turn, or have steps of different sizes: each step is a slope of its own, from half way down to the step
  // before it to half way up to the next.
  bool MakeWinding(const std::vector<int> &aTreads, int aLower, int aUpper) {
    for (size_t i = 0; i < aTreads.size(); ++i) {
      const int id = aTreads[i];
      const int before = i > 0 ? aTreads[i - 1] : aLower, after = i + 1 < aTreads.size() ? aTreads[i + 1] : aUpper;
      const P2 middle = MiddleOf(id);
      const double z = HeightOf(id, middle.u, middle.v);
      const auto level = [&](int other, double fallback) {
        if (other < 0) {
          return fallback;
        }
        const P2 m = MiddleOf(other);
        // A floor can slope, and its middle is far off.
        return m_patches[other].tread ? HeightOf(other, m.u, m.v) : HeightOf(other, middle.u, middle.v);
      };
      double up = level(after, 1e30), down = level(before, 1e30);
      if (up > 1e29 && down > 1e29) {
        continue;
      }
      const bool top = up > 1e29, bottom = down > 1e29;
      up = top ? z : up, down = bottom ? z - (up - z) : down;
      const double low = bottom || before == aLower ? down : (z + down) / 2, high = top ? z : after == aUpper ? up : (z + up) / 2;

      Surface surface;
      surface.stairs = true;
      std::vector<P2> outline;
      std::vector<std::vector<P2>> holes;
      Outline(id, m_patches[id].cells, outline, holes);
      if (outline.size() < 3) {
        continue;
      }
      // The way up over this step.
      double du = 0, dv = 0;
      for (const auto &[other, border] : m_borders[id]) {
        if (other == after) {
          du += border.u / border.sides, dv += border.v / border.sides;
        } else if (other == before) {
          du -= border.u / border.sides, dv -= border.v / border.sides;
        }
      }
      const double size = std::hypot(du, dv);
      if (size < 0.1) {
        continue;
      }
      du /= size, dv /= size;
      // Beside a step, corners nearer the one after it are high and those nearer the one before are low.
      for (const P2 &p : outline) {
        const double toAfter = after >= 0 ? Distance(after, p) : 1e30, toBefore = before >= 0 ? Distance(before, p) : 1e30;
        double height;
        if (toAfter > 3 * m_step && toBefore > 3 * m_step) {
          const double along = (p.u - middle.u) * du + (p.v - middle.v) * dv;
          height = along > 0 ? high : low;
        } else {
          height = toAfter <= toBefore ? high : low;
        }
        surface.corners.push_back(World(p, height));
      }
      surface.area = AreaOf(outline);
      const Extent extent = ExtentOf(id, du, dv);
      const double wide = extent.right - extent.left, depth = extent.to - extent.from, covered = SizeOf(m_patches[id]);
      const double slopeLow = (z + down) / 2, slopeHigh = top ? z : (z + up) / 2;
      if (covered >= 0.62 * wide * depth) {
        const double deep = covered / wide / 2;
        AddSlope(surface, {middle.u - du * deep, middle.v - dv * deep}, slopeLow, {middle.u + du * deep, middle.v + dv * deep}, slopeHigh, wide / 2, false);
      } else {
        // A step that goes round a corner: each arm slopes its own way.
        for (const auto &side : Cover(m_patches[id], 4)) {
          const bool alongU = side[2] - side[0] < side[3] - side[1]; // the way up is across the arm
          const P2 one = alongU ? P2{side[0], (side[1] + side[3]) / 2} : P2{(side[0] + side[2]) / 2, side[1]};
          const P2 other = alongU ? P2{side[2], one.v} : P2{one.u, side[3]};
          const int to = after >= 0 ? after : before;
          const bool otherIsUp = (Distance(to, other) < Distance(to, one)) == (after >= 0);
          AddSlope(surface, otherIsUp ? one : other, slopeLow, otherIsUp ? other : one, slopeHigh, (alongU ? side[3] - side[1] : side[2] - side[0]) / 2, false);
        }
      }
      m_stairs.push_back(std::move(surface));
    }
    return true;
  }

  double Distance(int aPatch, const P2 &p) const {
    double best = 1e30;
    for (const int c : m_patches[aPatch].cells) {
      best = (std::min)(best, std::hypot(U(m_cells[c].i) - p.u, V(m_cells[c].j) - p.v));
    }
    return best;
  }

  // A step between two floors gets a short slope in front of it.
  void MakeSmallSteps() {
    for (size_t low = 0; low < m_patches.size(); ++low) {
      if (!m_patches[low].floor) {
        continue;
      }
      for (const auto &[high, border] : m_borders[low]) {
        if (!m_patches[high].floor || border.rise < kLeastRise || border.rise > kClimb) {
          continue;
        }
        std::map<std::pair<int, int>, std::vector<int>> runs; // by the way to it and the row, the places along it
        for (const int c : m_patches[low].cells) {
          for (int side = 0; side < 4; ++side) {
            const int other = m_cells[c].beside[side];
            if (other >= 0 && m_cells[other].patch == high) {
              const bool alongU = kSides[side][0] == 0;
              runs[{side, alongU ? m_cells[c].j : m_cells[c].i}].push_back(alongU ? m_cells[c].i : m_cells[c].j);
            }
          }
        }
        for (auto &[key, places] : runs) {
          std::sort(places.begin(), places.end());
          size_t first = 0;
          for (size_t n = 1; n <= places.size(); ++n) {
            if (n < places.size() && places[n] == places[n - 1] + 1) {
              continue;
            }
            AddSmallStep(static_cast<int>(low), high, key.first, key.second, places[first], places[n - 1]);
            first = n;
          }
        }
      }
    }
  }

  void AddSmallStep(int aLow, int aHigh, int aSide, int aRow, int aFirst, int aLast) {
    if ((aLast - aFirst + 1) * m_step < kRoom) {
      return;
    }
    const double du = kSides[aSide][0], dv = kSides[aSide][1];
    const bool alongU = du == 0;
    const double from = alongU ? U(aFirst) - m_step / 2 : V(aFirst) - m_step / 2, to = alongU ? U(aLast) + m_step / 2 : V(aLast) + m_step / 2;
    double edge = (alongU ? V(aRow) : U(aRow)) + (du + dv) * m_step / 2;
    const double middle = (from + to) / 2, sign = du + dv;
    double off;
    // Where the higher floor starts.
    if (EdgeAt(m_patches[aHigh].plane, 0.03, alongU ? middle : edge, alongU ? edge : middle, -du, -dv, 2 * m_step, off)) {
      edge -= sign * off;
    }
    const auto at = [&](double across, double back) { return alongU ? P2{across, edge - sign * back} : P2{edge - sign * back, across}; };
    const P2 top = at(middle, 0);
    const double high = HeightOf(aHigh, top.u, top.v);
    const double run = (std::max)(0.3, (high - HeightOf(aLow, top.u, top.v)) * 1.6);
    const P2 foot = at(middle, run);
    const double low = HeightOf(aLow, foot.u, foot.v);
    Surface surface;
    surface.stairs = true;
    std::vector<P2> plan{at(from, run), at(to, run), at(to, 0), at(from, 0)};
    std::vector<double> heights{low, low, high, high};
    if (AreaOf(plan) < 0) {
      std::reverse(plan.begin(), plan.end());
      std::reverse(heights.begin(), heights.end());
    }
    for (int n = 0; n < 4; ++n) {
      surface.corners.push_back(World(plan[n], heights[n]));
    }
    surface.area = run * (to - from);
    AddSlope(surface, foot, low, top, high, (to - from) / 2, false);
    m_stairs.push_back(std::move(surface));
  }

  void GrowRest() {
    for (Patch &patch : m_patches) {
      if (!patch.floor && !patch.used) {
        for (const int c : patch.cells) {
          m_cells[c].patch = -1;
        }
        patch.cells.clear();
      }
    }
    const size_t first = m_patches.size();
    Grow(kLoosePlane, kLooseFacing, true);
    m_borders.resize(m_patches.size());
    for (size_t i = first; i < m_patches.size(); ++i) {
      m_patches[i].floor = m_patches[i].room >= kRoom && SizeOf(m_patches[i]) >= kLeastFloor;
    }
  }

  // Whether the walls round a cell all face away from it, as those of something closed do from inside it.
  bool InsideSolid(const Cell &aCell) const {
    const double u = U(aCell.i), v = V(aCell.j), z = aCell.z + kTall / 2;
    for (const auto &side : kSides) {
      double nearest = 1e30;
      bool away = false;
      for (const Triangle &t : m_triangles) {
        const double along = side[0] * t.nu + side[1] * t.nv;
        if (std::fabs(along) < 1e-6) {
          continue;
        }
        const double far = ((t.p[0].u - u) * t.nu + (t.p[0].v - v) * t.nv + (t.z[0] - z) * t.nz) / along;
        if (far < 0 || far > nearest + 1e-3) {
          continue;
        }
        const double at[3] = {u + side[0] * far, v + side[1] * far, z};
        bool in = true;
        for (int c = 0; in && c < 3; ++c) {
          const int d = (c + 1) % 3;
          const double eu = t.p[d].u - t.p[c].u, ev = t.p[d].v - t.p[c].v, ez = t.z[d] - t.z[c];
          const double pu = at[0] - t.p[c].u, pv = at[1] - t.p[c].v, pz = at[2] - t.z[c];
          in = (ev * pz - ez * pv) * t.nu + (ez * pu - eu * pz) * t.nv + (eu * pv - ev * pu) * t.nz >= -1e-9;
        }
        if (in) {
          // With both sides of a wall there, the one that faces the cell counts.
          away = along > 0 && (away || far < nearest - 1e-3);
          nearest = (std::min)(nearest, far);
        }
      }
      if (!away) {
        return false;
      }
    }
    return true;
  }

  // Cells are joined across the sides of a wall, so one patch can have the floors of several rooms. Each gets its own.
  void SplitFloors() {
    const size_t count = m_patches.size();
    for (size_t id = 0; id < count; ++id) {
      if (!m_patches[id].floor) {
        continue;
      }
      std::unordered_map<int64_t, std::vector<int>> left;
      for (const int c : m_patches[id].cells) {
        left[Key(m_cells[c].i, m_cells[c].j)].push_back(c);
      }
      std::vector<std::vector<int>> parts;
      for (const int start : m_patches[id].cells) {
        const auto first = left.find(Key(m_cells[start].i, m_cells[start].j));
        if (first == left.end()) {
          continue;
        }
        std::vector<int> part = std::move(first->second);
        left.erase(first);
        for (size_t head = 0; head < part.size(); ++head) {
          for (const auto &side : kSides) {
            const auto beside = left.find(Key(m_cells[part[head]].i + side[0], m_cells[part[head]].j + side[1]));
            if (beside != left.end()) {
              part.insert(part.end(), beside->second.begin(), beside->second.end());
              left.erase(beside);
            }
          }
        }
        parts.push_back(std::move(part));
      }
      if (parts.size() < 2) {
        continue;
      }
      std::stable_sort(parts.begin(), parts.end(), [](const auto &a, const auto &b) { return a.size() > b.size(); });
      m_patches[id].cells = std::move(parts[0]);
      for (size_t n = 1; n < parts.size(); ++n) {
        Patch patch;
        patch.loose = m_patches[id].loose;
        patch.cells = std::move(parts[n]);
        if (SizeOf(patch) < kLeastFloor) {
          break;
        }
        Measure(patch);
        double u = 0, v = 0;
        for (const int c : patch.cells) {
          u += U(m_cells[c].i) / patch.cells.size(), v += V(m_cells[c].j) / patch.cells.size();
        }
        const auto off = [&](int c) { return std::hypot(U(m_cells[c].i) - u, V(m_cells[c].j) - v); };
        const int middle = *std::min_element(patch.cells.begin(), patch.cells.end(), [&](int a, int b) { return off(a) < off(b); });
        patch.floor = patch.room >= kRoom && !InsideSolid(m_cells[middle]);
        for (const int c : patch.cells) {
          m_cells[c].patch = static_cast<int>(m_patches.size());
        }
        m_patches.push_back(std::move(patch));
      }
    }
  }

  // Whether something a person walks into is in a column, seen from a floor at a height. The steps of stairs are not.
  bool IsSolid(int i, int j, double aZ) const {
    const int64_t column = Key(i, j);
    bool solid = false;
    for (auto s = std::lower_bound(m_solids.begin(), m_solids.end(), column, [](const Solid &a, int64_t b) { return a.column < b; });
         !solid && s != m_solids.end() && s->column == column; ++s) {
      solid = s->high > aZ + kClimb + 0.03 && s->low < aZ + kTall;
    }
    const auto found = solid ? m_columns.find(column) : m_columns.end();
    if (found != m_columns.end()) {
      for (int n = found->second.first; n < found->second.first + found->second.second; ++n) {
        if (m_cells[n].patch >= 0 && m_patches[m_cells[n].patch].used && std::fabs(m_cells[n].z - aZ) < kTall) {
          return false;
        }
      }
    }
    return solid;
  }

  // The pieces of a floor where the middle of a person can be, the largest first. A piece that is cut off from the others, or
  // from what is beside the floor, is joined to them by a narrower way when there is one.
  std::vector<std::vector<int>> ClearOf(int aPatch) const {
    const std::vector<int> &cells = m_patches[aPatch].cells;
    std::unordered_map<int64_t, int> places; // the cell of each column, as its number in the patch
    places.reserve(cells.size());
    for (size_t n = 0; n < cells.size(); ++n) {
      places[Key(m_cells[cells[n]].i, m_cells[cells[n]].j)] = static_cast<int>(n);
    }
    const auto beside = [&](int n, int di, int dj) {
      const auto found = places.find(Key(m_cells[cells[n]].i + di, m_cells[cells[n]].j + dj));
      return found == places.end() ? -1 : found->second;
    };
    std::vector<std::pair<int, int>> disc;
    const int reach = (std::max)(1, static_cast<int>(std::lround(kClear / m_step)));
    const double squeeze = kSqueeze / m_step;
    for (int i = -reach; i <= reach; ++i) {
      for (int j = -reach; j <= reach; ++j) {
        if (i * i + j * j <= reach * reach) {
          disc.push_back({i, j});
        }
      }
    }
    std::unordered_set<int64_t> looked;
    std::vector<uint8_t> room(cells.size(), 2); // 0 beside something solid, 1 with room to squeeze past, 2 clear of it
    for (size_t n = 0; n < cells.size(); ++n) {
      const Cell &cell = m_cells[cells[n]];
      bool edge = false;
      for (const auto &side : kSides) {
        edge = edge || beside(static_cast<int>(n), side[0], side[1]) < 0;
      }
      if (!edge) {
        continue;
      }
      for (const auto &[di, dj] : disc) {
        const int i = cell.i + di, j = cell.j + dj;
        if (places.count(Key(i, j)) || !looked.insert(Key(i, j)).second || !IsSolid(i, j, cell.z)) {
          continue;
        }
        for (const auto &[ei, ej] : disc) {
          const auto found = places.find(Key(i + ei, j + ej));
          if (found != places.end()) {
            uint8_t &at = room[found->second];
            at = (std::min)(at, static_cast<uint8_t>(ei * ei + ej * ej <= squeeze * squeeze ? 0 : 1));
          }
        }
      }
    }

    std::vector<int> piece(cells.size(), -1);
    std::vector<std::vector<int>> pieces;
    const auto split = [&](double aLeast) {
      std::fill(piece.begin(), piece.end(), -1);
      pieces.clear();
      for (size_t start = 0; start < cells.size(); ++start) {
        if (room[start] != 2 || piece[start] != -1) {
          continue;
        }
        std::vector<int> part{static_cast<int>(start)};
        piece[start] = static_cast<int>(pieces.size());
        for (size_t head = 0; head < part.size(); ++head) {
          for (const auto &side : kSides) {
            const int other = beside(part[head], side[0], side[1]);
            if (other >= 0 && room[other] == 2 && piece[other] == -1) {
              piece[other] = piece[start];
              part.push_back(other);
            }
          }
        }
        if (part.size() * m_step * m_step < aLeast) {
          for (const int n : part) {
            piece[n] = -2;
          }
          continue;
        }
        pieces.push_back(std::move(part));
      }
      for (size_t n = 0; n < cells.size(); ++n) {
        room[n] = piece[n] == -2 ? 1 : room[n];
      }
    };
    split(kLeastPiece);
    if (pieces.empty()) {
      return {cells};
    }

    // Makes a way from some cells to the nearest one that is wanted.
    const auto join = [&](const std::vector<int> &aFrom, const auto &aWanted) {
      std::unordered_map<int, int> from;
      std::vector<int> queue = aFrom;
      for (const int n : queue) {
        from[n] = -1;
      }
      for (size_t head = 0; head < queue.size(); ++head) {
        const int n = queue[head];
        if (aWanted(n)) {
          for (int at = n; at >= 0; at = from[at]) {
            for (int di = -2; di <= 2; ++di) {
              for (int dj = -2; dj <= 2; ++dj) {
                const int other = beside(at, di, dj);
                if (other >= 0 && room[other] == 1) {
                  room[other] = 3;
                }
              }
            }
          }
          return n;
        }
        for (const auto &side : kSides) {
          const int other = beside(n, side[0], side[1]);
          if (other >= 0 && room[other] != 0 && from.emplace(other, n).second) {
            queue.push_back(other);
          }
        }
      }
      return -1;
    };
    const size_t largest = std::max_element(pieces.begin(), pieces.end(), [](const auto &a, const auto &b) { return a.size() < b.size(); }) - pieces.begin();
    std::vector<uint8_t> joined(pieces.size(), 0);
    joined[largest] = 1;
    std::vector<int> all = pieces[largest];
    for (;;) {
      const int reached = join(all, [&](int n) { return piece[n] >= 0 && !joined[piece[n]]; });
      if (reached < 0) {
        break;
      }
      joined[piece[reached]] = 1;
      all.insert(all.end(), pieces[piece[reached]].begin(), pieces[piece[reached]].end());
    }
    for (const auto &[id, border] : BordersOf(aPatch)) {
      if ((!m_patches[id].floor && !m_patches[id].used) || border.sides * m_step < kStepWide * 0.7) {
        continue;
      }
      const int other = id;
      const auto meets = [&](int n) {
        const Cell &cell = m_cells[cells[n]];
        return std::any_of(std::begin(cell.beside), std::end(cell.beside), [&](int c) { return c >= 0 && m_cells[c].patch == other; });
      };
      bool has = false;
      for (size_t n = 0; !has && n < cells.size(); ++n) {
        has = room[n] >= 2 && meets(static_cast<int>(n));
      }
      if (!has) {
        join(all, meets);
      }
    }
    for (uint8_t &at : room) {
      at = at == 3 ? 2 : at;
    }
    split(0);
    std::stable_sort(pieces.begin(), pieces.end(), [](const auto &a, const auto &b) { return a.size() > b.size(); });
    std::vector<std::vector<int>> out;
    for (const auto &part : pieces) {
      if (!out.empty() && part.size() * m_step * m_step < kLeastFloor) {
        break;
      }
      out.emplace_back();
      for (const int n : part) {
        out.back().push_back(cells[n]);
      }
    }
    return out;
  }

  // The outlines of cells of a patch on plan: the outer one counter-clockwise, and its holes. Says of each hole whether more of
  // the patch is in it.
  void Outline(int aPatch, const std::vector<int> &aCells, std::vector<P2> &aOuter, std::vector<std::vector<P2>> &aHoles, std::vector<bool> *aClear = nullptr) {
    std::unordered_set<int64_t> whole;
    if (aClear) {
      for (const int c : m_patches[aPatch].cells) {
        whole.insert(Key(m_cells[c].i, m_cells[c].j));
      }
    }
    std::unordered_map<int64_t, int> own;
    for (const int c : aCells) {
      own[Key(m_cells[c].i, m_cells[c].j)] = c;
    }
    // Sides of cells with nothing beyond, from corner to corner, the patch on the left.
    std::multimap<std::pair<int, int>, std::pair<int, int>> sides;
    for (const int c : aCells) {
      const int i = m_cells[c].i, j = m_cells[c].j;
      if (!own.count(Key(i + 1, j))) {
        sides.insert({{i + 1, j}, {i + 1, j + 1}});
      }
      if (!own.count(Key(i, j + 1))) {
        sides.insert({{i + 1, j + 1}, {i, j + 1}});
      }
      if (!own.count(Key(i - 1, j))) {
        sides.insert({{i, j + 1}, {i, j}});
      }
      if (!own.count(Key(i, j - 1))) {
        sides.insert({{i, j}, {i + 1, j}});
      }
    }
    double most = 0;
    while (!sides.empty()) {
      const auto start = sides.begin()->first;
      std::vector<P2> loop;
      auto at = start;
      std::pair<int, int> way{0, 0};
      size_t clear = 0;
      do {
        auto [begin, end] = sides.equal_range(at);
        if (begin == end) {
          break;
        }
        auto pick = begin;
        // Where two corners of the patch touch, turning left keeps to the same one.
        for (auto it = begin; it != end; ++it) {
          const int tu = it->second.first - at.first, tv = it->second.second - at.second;
          if (way.first * tv - way.second * tu > 0) {
            pick = it;
          }
        }
        loop.push_back({static_cast<double>(at.first), static_cast<double>(at.second)});
        way = {pick->second.first - at.first, pick->second.second - at.second};
        // The cell beyond a side is on its right.
        clear += whole.count(Key(at.first + (way.first < 0 || way.second > 0 ? (way.first < 0 ? -1 : 0) : (way.second < 0 ? -1 : 0)),
                                 at.second + (way.first > 0 || way.second < 0 ? -1 : 0)));
        at = pick->second;
        sides.erase(pick);
      } while (at != start);
      const double area = AreaOf(loop) * m_step * m_step;
      if (area > most) {
        most = area;
        aOuter = Straight(loop, aPatch, kOverlap);
      } else if (area < -kLeastHole) {
        aHoles.push_back(Straight(loop, aPatch, 0));
        if (aClear) {
          aClear->push_back(clear * 2 > loop.size());
        }
      }
    }
  }

  static void Thin(const std::vector<P2> &aLoop, size_t aFrom, size_t aTo, double aNear, std::vector<size_t> &aKept) {
    const size_t n = aLoop.size();
    const P2 a = aLoop[aFrom % n], b = aLoop[aTo % n];
    const double du = b.u - a.u, dv = b.v - a.v, length = std::hypot(du, dv);
    double worst = aNear;
    size_t at = 0;
    for (size_t i = aFrom + 1; i < aTo; ++i) {
      const P2 &p = aLoop[i % n];
      const double off = length > 0 ? std::fabs((p.u - a.u) * dv - (p.v - a.v) * du) / length : std::hypot(p.u - a.u, p.v - a.v);
      if (off > worst) {
        worst = off, at = i;
      }
    }
    if (at != 0) {
      Thin(aLoop, aFrom, at, aNear, aKept);
      aKept.push_back(at % n);
      Thin(aLoop, at, aTo, aNear, aKept);
    }
  }

  // Straight sides for a stepped outline, each laid along the real edge of the mesh when it ends there.
  std::vector<P2> Straight(const std::vector<P2> &aLoop, int aPatch, double aGrow) {
    const size_t n = aLoop.size();
    // Two corners that are surely corners: the lowest, and the one furthest from it.
    size_t first = 0, second = 0;
    for (size_t i = 1; i < n; ++i) {
      if (aLoop[i].u + aLoop[i].v < aLoop[first].u + aLoop[first].v) {
        first = i;
      }
    }
    double furthest = -1;
    for (size_t i = 0; i < n; ++i) {
      const double far = std::hypot(aLoop[i].u - aLoop[first].u, aLoop[i].v - aLoop[first].v);
      if (far > furthest) {
        furthest = far, second = i;
      }
    }
    if (second < first) {
      second += n;
    }
    std::vector<size_t> kept{first};
    Thin(aLoop, first, second, 1.05, kept);
    kept.push_back(second % n);
    Thin(aLoop, second, first + n, 1.05, kept);

    std::vector<P2> points;
    for (const size_t index : kept) {
      points.push_back({m_lowU + aLoop[index].u * m_step, m_lowV + aLoop[index].v * m_step});
    }
    if (points.size() < 3) {
      return points;
    }

    struct Line {
      P2 at;
      double du, dv;
    };
    const Patch &patch = m_patches[aPatch];
    const double near = patch.loose ? 0.2 : 0.03;
    std::vector<Line> lines;
    for (size_t i = 0; i < points.size(); ++i) {
      const P2 a = points[i], b = points[(i + 1) % points.size()];
      const double length = std::hypot(b.u - a.u, b.v - a.v), du = (b.u - a.u) / length, dv = (b.v - a.v) / length;
      Line line{a, du, dv};
      double off = 0;
      std::vector<std::pair<double, double>> found;
      const int tries = length > 4 * m_step ? 9 : 5;
      for (int k = 1; k <= tries; ++k) {
        const double s = length * k / (tries + 1);
        // Outside is on the right.
        if (EdgeAt(patch.plane, near, a.u + du * s, a.v + dv * s, dv, -du, 1.6 * m_step, off)) {
          found.push_back({s, off});
        }
      }
      if (found.size() * 2 > static_cast<size_t>(tries)) {
        std::vector<double> offs;
        for (const auto &[s, o] : found) {
          offs.push_back(o);
        }
        std::sort(offs.begin(), offs.end());
        const double usual = offs[offs.size() / 2];
        double count = 0, ss = 0, so = 0, sss = 0, sso = 0;
        for (const auto &[s, o] : found) {
          if (length > 10 * m_step || std::fabs(o - usual) < 0.5 * m_step) {
            count += 1, ss += s, so += o, sss += s * s, sso += s * o;
          }
        }
        const double spread = sss - ss * ss / count;
        const double tilt = count > 2 && spread > 1e-9 ? (sso - ss * so / count) / spread : 0;
        const double base = (so - tilt * ss) / count;
        line.at = {a.u + dv * base, a.v - du * base};
        const double eu = du + dv * tilt, ev = dv - du * tilt, size = std::hypot(eu, ev);
        line.du = eu / size, line.dv = ev / size;
        // The cells run along most edges, so what is this nearly along them is.
        if (std::fabs(line.du) < 0.004) {
          const double s = length / 2;
          line.at.u += line.du * s, line.at.v += line.dv * s;
          line.du = 0, line.dv = line.dv > 0 ? 1 : -1;
        } else if (std::fabs(line.dv) < 0.004) {
          const double s = length / 2;
          line.at.u += line.du * s, line.at.v += line.dv * s;
          line.dv = 0, line.du = line.du > 0 ? 1 : -1;
        }
      }
      line.at.u += line.dv * aGrow, line.at.v -= line.du * aGrow;
      lines.push_back(line);
    }

    std::vector<P2> out;
    for (size_t i = 0; i < lines.size(); ++i) {
      const Line &a = lines[(i + lines.size() - 1) % lines.size()], &b = lines[i];
      const double turn = a.du * b.dv - a.dv * b.du;
      P2 corner = points[i];
      if (std::fabs(turn) > 0.08) {
        const double t = ((b.at.u - a.at.u) * b.dv - (b.at.v - a.at.v) * b.du) / turn;
        const P2 meet{a.at.u + a.du * t, a.at.v + a.dv * t};
        if (std::hypot(meet.u - corner.u, meet.v - corner.v) < 3 * m_step) {
          corner = meet;
        }
      }
      if (out.empty() || std::hypot(corner.u - out.back().u, corner.v - out.back().v) > 1e-3) {
        out.push_back(corner);
      }
    }
    return out;
  }

  void MakeFloor(int aPatch) {
    Patch &patch = m_patches[aPatch];
    Measure(patch);
    bool first = true;
    for (const std::vector<int> &cells : ClearOf(aPatch)) {
      AddFloor(aPatch, cells, first);
      first = false;
    }
  }

  void AddFloor(int aPatch, const std::vector<int> &aCells, bool aSlabs) {
    const Patch &patch = m_patches[aPatch];
    std::vector<P2> outer;
    std::vector<std::vector<P2>> holes;
    std::vector<bool> clear;
    Outline(aPatch, aCells, outer, holes, &clear);
    const double area = AreaOf(outer);
    if (outer.size() < 3 || area < kLeastPiece / 2) {
      return;
    }
    Surface surface;
    surface.area = area;
    for (const P2 &p : outer) {
      surface.corners.push_back(World(p, patch.plane.At(p.u, p.v)));
    }
    for (size_t n = 0; n < holes.size(); ++n) {
      const std::vector<P2> &hole = holes[n];
      if (hole.size() < 3) {
        continue;
      }
      std::vector<Point> points;
      for (auto it = hole.rbegin(); it != hole.rend(); ++it) {
        points.push_back(World(*it, patch.plane.At(it->u, it->v)));
      }
      surface.holes.push_back(std::move(points));
      surface.holesClear.push_back(clear[n]);
    }
    if (aSlabs) {
      AddSlabs(surface, patch);
    }
    m_floors.push_back(std::move(surface));
  }

  // Rectangles that cover a patch, the largest first, as from and to along u and along v.
  std::vector<std::array<double, 4>> Cover(const Patch &aPatch, int aMost) const {
    std::vector<std::array<double, 4>> out;
    int i0 = 1 << 30, j0 = 1 << 30, i1 = -1, j1 = -1;
    for (const int c : aPatch.cells) {
      i0 = (std::min)(i0, m_cells[c].i), j0 = (std::min)(j0, m_cells[c].j), i1 = (std::max)(i1, m_cells[c].i), j1 = (std::max)(j1, m_cells[c].j);
    }
    const int wide = i1 - i0 + 1, deep = j1 - j0 + 1;
    std::vector<uint8_t> left(static_cast<size_t>(wide) * deep, 0);
    for (const int c : aPatch.cells) {
      left[static_cast<size_t>(m_cells[c].j - j0) * wide + (m_cells[c].i - i0)] = 1;
    }
    const std::vector<uint8_t> whole = left;
    for (int made = 0; made < aMost; ++made) {
      // The rectangle with the most cells not covered yet, from the heights of the columns over each row.
      std::vector<int> tall(wide + 1, 0);
      int best = 0, bi = 0, bj = 0, bw = 0, bh = 0;
      for (int j = 0; j < deep; ++j) {
        std::vector<int> stack;
        for (int i = 0; i <= wide; ++i) {
          const int h = i < wide && left[static_cast<size_t>(j) * wide + i] ? tall[i] + 1 : 0;
          tall[i] = h;
          while (!stack.empty() && tall[stack.back()] >= h) {
            const int height = tall[stack.back()];
            stack.pop_back();
            const int from = stack.empty() ? 0 : stack.back() + 1;
            if (height * (i - from) > best) {
              best = height * (i - from), bi = from, bj = j - height + 1, bw = i - from, bh = height;
            }
          }
          stack.push_back(i);
        }
        tall[wide] = 0;
      }
      if (best * m_step * m_step < kLeastSlab) {
        break;
      }
      for (int j = bj; j < bj + bh; ++j) {
        for (int i = bi; i < bi + bw; ++i) {
          left[static_cast<size_t>(j) * wide + i] = 0;
        }
      }
      // Boxes may lie over each other, so one grows as far as the floor goes.
      const auto full = [&](int aI, int aJ, int aW, int aH) {
        if (aI < 0 || aJ < 0 || aI + aW > wide || aJ + aH > deep) {
          return false;
        }
        for (int j = aJ; j < aJ + aH; ++j) {
          for (int i = aI; i < aI + aW; ++i) {
            if (!whole[static_cast<size_t>(j) * wide + i]) {
              return false;
            }
          }
        }
        return true;
      };
      while (full(bi - 1, bj, 1, bh)) {
        --bi, ++bw;
      }
      while (full(bi + bw, bj, 1, bh)) {
        ++bw;
      }
      while (full(bi, bj - 1, bw, 1)) {
        --bj, ++bh;
      }
      while (full(bi, bj + bh, bw, 1)) {
        ++bh;
      }

      double side[4] = {m_lowU + (i0 + bi) * m_step, m_lowV + (j0 + bj) * m_step, m_lowU + (i0 + bi + bw) * m_step, m_lowV + (j0 + bj + bh) * m_step};
      const double near = aPatch.loose ? 0.2 : 0.03;
      const double cells[4] = {side[0], side[1], side[2], side[3]};
      for (int s = 0; s < 4; ++s) {
        const bool upright = s % 2 == 0;
        const double sign = s < 2 ? -1 : 1, from = upright ? cells[1] : cells[0], to = upright ? cells[3] : cells[2];
        std::vector<double> offs;
        for (int k = 1; k <= 5; ++k) {
          const double place = from + (to - from) * k / 6;
          double off;
          if (EdgeAt(aPatch.plane, near, upright ? cells[s] : place, upright ? place : cells[s], upright ? sign : 0, upright ? 0 : sign, 1.6 * m_step, off)) {
            offs.push_back(off);
          }
        }
        if (offs.size() >= 3) {
          std::sort(offs.begin(), offs.end());
          side[s] += sign * offs[offs.size() / 2];
        }
      }
      out.push_back({side[0], side[1], side[2], side[3]});
    }
    return out;
  }

  // Covers a floor with boxes.
  void AddSlabs(Surface &aSurface, const Patch &aPatch) {
    for (const auto &side : Cover(aPatch, kMostSlabs)) {
      const Plane &p = aPatch.plane;
      const double up = 1 / std::sqrt(1 + p.b * p.b + p.c * p.c);
      const double alongV = std::sqrt(1 + p.c * p.c), u = (side[0] + side[2]) / 2, v = (side[1] + side[3]) / 2;
      const double normal[3] = {-p.b * up, -p.c * up, up}, forward[3] = {0, 1 / alongV, p.c / alongV};
      const double right[3] = {forward[1] * normal[2] - forward[2] * normal[1], forward[2] * normal[0] - forward[0] * normal[2],
                               forward[0] * normal[1] - forward[1] * normal[0]};
      Slab slab;
      slab.middle = World({u - normal[0] * kSlabThick / 2, v - normal[1] * kSlabThick / 2}, p.At(u, v) - normal[2] * kSlabThick / 2);
      slab.right = Turned(right[0], right[1], right[2]), slab.forward = Turned(forward[0], forward[1], forward[2]);
      slab.half[0] = (side[2] - side[0]) / 2 / (std::max)(0.2, right[0]), slab.half[1] = (side[3] - side[1]) / 2 * alongV, slab.half[2] = kSlabThick / 2;
      aSurface.slabs.push_back(slab);
    }
  }
};

} // namespace

std::vector<Surface> FindSurfaces(const std::vector<double> &aTriangles) { return Finder().Run(aTriangles); }

std::vector<float> FindBlocked(const std::vector<double> &aTriangles, const std::vector<double> &aCells, double aStep, double aLow, double aTall,
                               double aTop) {
  const size_t count = aCells.size() / 3;
  std::vector<float> out(count, 0.0F);
  if (count == 0) {
    return out;
  }
  double lowX = 1e30, lowY = 1e30, highX = -1e30, highY = -1e30, lowZ = 1e30, highZ = -1e30;
  for (size_t n = 0; n < count; ++n) {
    lowX = (std::min)(lowX, aCells[n * 3]), highX = (std::max)(highX, aCells[n * 3]);
    lowY = (std::min)(lowY, aCells[n * 3 + 1]), highY = (std::max)(highY, aCells[n * 3 + 1]);
    lowZ = (std::min)(lowZ, aCells[n * 3 + 2]), highZ = (std::max)(highZ, aCells[n * 3 + 2]);
  }
  const int wide = static_cast<int>(std::lround((highX - lowX) / aStep)) + 1, deep = static_cast<int>(std::lround((highY - lowY) / aStep)) + 1;
  const double edgeX = lowX - aStep / 2, edgeY = lowY - aStep / 2;
  const auto key = [](int i, int j) { return (static_cast<int64_t>(i) << 32) | static_cast<uint32_t>(j); };
  std::unordered_map<int64_t, std::vector<int>> columns;
  std::vector<std::pair<int, int>> places(count);
  for (size_t n = 0; n < count; ++n) {
    places[n] = {static_cast<int>(std::lround((aCells[n * 3] - lowX) / aStep)), static_cast<int>(std::lround((aCells[n * 3 + 1] - lowY) / aStep))};
    columns[key(places[n].first, places[n].second)].push_back(static_cast<int>(n));
  }
  // The first thing over each cell, and whether it faces up, as the top of something closed does from inside it.
  std::vector<double> over(count, 1e30);
  std::vector<uint8_t> up(count, 0);

  std::vector<P3> row, cell, spare;
  for (size_t at = 0; at + 8 < aTriangles.size(); at += 9) {
    Triangle t{};
    for (int c = 0; c < 3; ++c) {
      t.p[c] = {aTriangles[at + c * 3], aTriangles[at + c * 3 + 1]}, t.z[c] = aTriangles[at + c * 3 + 2];
    }
    const auto [u0, u1] = std::minmax({t.p[0].u, t.p[1].u, t.p[2].u});
    const auto [v0, v1] = std::minmax({t.p[0].v, t.p[1].v, t.p[2].v});
    const auto [z0, z1] = std::minmax({t.z[0], t.z[1], t.z[2]});
    if (u1 < edgeX || v1 < edgeY || u0 > highX + aStep / 2 || v0 > highY + aStep / 2 || z1 < lowZ + aLow) {
      continue;
    }
    const bool facesUp = Cross(t.p[0], t.p[1], t.p[2]) > 0;
    const int j0 = (std::max)(0, static_cast<int>((v0 - edgeY) / aStep)), j1 = (std::min)(deep - 1, static_cast<int>((v1 - edgeY) / aStep));
    for (int j = j0; j <= j1; ++j) {
      row.clear();
      for (int c = 0; c < 3; ++c) {
        row.push_back({{t.p[c].u, t.p[c].v, t.z[c]}});
      }
      Clip(row, spare, 1, edgeY + j * aStep, 1);
      Clip(row, spare, 1, edgeY + (j + 1) * aStep, -1);
      if (row.empty()) {
        continue;
      }
      double from = 1e30, to = -1e30;
      for (const P3 &p : row) {
        from = (std::min)(from, p.c[0]), to = (std::max)(to, p.c[0]);
      }
      const int i0 = (std::max)(0, static_cast<int>((from - edgeX) / aStep)), i1 = (std::min)(wide - 1, static_cast<int>((to - edgeX) / aStep));
      for (int i = i0; i <= i1; ++i) {
        const auto column = columns.find(key(i, j));
        if (column == columns.end()) {
          continue;
        }
        cell = row;
        Clip(cell, spare, 0, edgeX + i * aStep, 1);
        Clip(cell, spare, 0, edgeX + (i + 1) * aStep, -1);
        if (cell.empty()) {
          continue;
        }
        double low = 1e30, high = -1e30;
        for (const P3 &p : cell) {
          low = (std::min)(low, p.c[2]), high = (std::max)(high, p.c[2]);
        }
        double z = 0;
        const bool middle = HeightIn(t, lowX + i * aStep, lowY + j * aStep, z);
        for (const int n : column->second) {
          const double floor = aCells[n * 3 + 2];
          if (low < floor + aTop && high > floor + aTall) {
            out[n] = 2.0F;
          } else if (low < floor + aTop && high > floor + aLow) {
            out[n] = (std::max)(out[n], 1.0F);
          }
          if (middle && z > floor + aTall) {
            if (z < over[n] - 1e-3) {
              over[n] = z, up[n] = facesUp;
            } else if (z < over[n] + 1e-3 && !facesUp) {
              up[n] = 0;
            }
          }
        }
      }
    }
  }

  // Cells that may be inside something are when what is solid closes them in on every side.
  std::vector<uint8_t> seen(count, 0);
  std::vector<int> queue;
  for (size_t start = 0; start < count; ++start) {
    if (seen[start] || out[start] == 2.0F || !up[start]) {
      continue;
    }
    bool closed = true;
    queue.assign(1, static_cast<int>(start));
    seen[start] = 1;
    for (size_t head = 0; head < queue.size(); ++head) {
      const int n = queue[head];
      for (const auto &side : kSides) {
        const auto column = columns.find(key(places[n].first + side[0], places[n].second + side[1]));
        int beside = -1;
        if (column != columns.end()) {
          for (const int other : column->second) {
            if (std::fabs(aCells[other * 3 + 2] - aCells[n * 3 + 2]) < kClimb) {
              beside = other;
            }
          }
        }
        if (beside < 0 || (out[beside] != 2.0F && !up[beside])) {
          closed = false;
        } else if (out[beside] != 2.0F && !seen[beside]) {
          seen[beside] = 1;
          queue.push_back(beside);
        }
      }
    }
    if (closed) {
      for (const int n : queue) {
        out[n] = 2.0F;
      }
    }
  }
  return out;
}

} // namespace meshshape
