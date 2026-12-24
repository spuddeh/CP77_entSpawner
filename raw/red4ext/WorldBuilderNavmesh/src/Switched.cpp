// Whether the game can switch something on in a gap of the navmesh.
#include "Switched.hpp"

#include "Engine.hpp"
#include "GameFile.hpp"
#include "MeshShape.hpp"
#include "world/Sector.hpp"

#include <RED4ext/RED4ext.hpp>

#include <RED4ext/Scripting/Natives/Generated/world/StreamingBlock.hpp>
#include <RED4ext/Scripting/Natives/Generated/world/StreamingSectorDescriptor.hpp>
#include <RED4ext/Scripting/Natives/Generated/world/StreamingWorld.hpp>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <future>
#include <memory>
#include <mutex>
#include <unordered_map>
#include <utility>

namespace Switched {

namespace {

using Clock = std::chrono::steady_clock;

// Something is in a gap when some of it is this far over the floor. What lies flatter is on the floor, and what is higher is overhead.
constexpr double kLow = 0.05, kTop = 1.8;
// An entity's place can be this far under the floor it stands on.
constexpr double kUnder = 0.3;
constexpr double kCell = 0.1;
constexpr double kMostCells = 20000;
// A sector is there for whoever stands in its box. This is for a gap at its edge.
constexpr double kBeside = 5;

struct Box {
  double low[3] = {1e30, 1e30, 1e30}, high[3] = {-1e30, -1e30, -1e30};

  void Add(double aX, double aY, double aZ) {
    const double p[3] = {aX, aY, aZ};
    for (int i = 0; i < 3; ++i) {
      low[i] = (std::min)(low[i], p[i]), high[i] = (std::max)(high[i], p[i]);
    }
  }

  bool Meets(const Box &aOther) const {
    for (int i = 0; i < 3; ++i) {
      if (low[i] > aOther.high[i] || high[i] < aOther.low[i]) {
        return false;
      }
    }
    return true;
  }
};

struct SectorInfo {
  uint64_t path = 0;
  bool quest = false;
  std::vector<std::pair<uint32_t, std::string>> names; // of its ranges
};

struct Floor {
  size_t gap = 0;
  MeshShape::Cells cells;
  Box box; // what is over it
};

struct Candidate {
  MeshShape::Placed mesh;
  std::string name;
};

struct Found {
  std::vector<Candidate> meshes; // their shape is still to be looked at
  std::vector<std::string> names;
  std::string note;
};

struct Job {
  std::vector<Floor> floors;
  std::future<Found> reading;
  Found found;
  std::string error;
  int shapes = 0;
  Clock::time_point start;
};

std::unordered_map<int, Job> s_jobs;
int s_lastJob = 0;

// What was read, kept for the session. Only the thread that reads touches it.
std::mutex s_reading;
std::unordered_map<uint64_t, std::shared_ptr<const sectorfile::Sector>> s_sectors;
std::unordered_map<uint64_t, std::unique_ptr<Box>> s_boxes; // null for a mesh with none
std::unordered_map<uint64_t, bool> s_seen;

// The sectors with things that come and go: all that belong to quests, as those say nothing of where they are, and those round here.
bool Sectors(const Box &aNear, std::vector<SectorInfo> &aOut, std::string &aError) {
  auto *world = static_cast<RED4ext::world::StreamingWorld *>(Engine::StreamingWorld());
  if (!world) {
    aError = "no streaming world";
    return false;
  }
  size_t missing = 0;
  for (auto &ref : world->blockRefs) {
    if (!ref.token || !ref.token->IsLoaded() || !ref.token->Get()) {
      ++missing;
      continue;
    }
    for (const auto &sector : ref.token->Get()->descriptors) {
      const bool quest = sector.category == RED4ext::world::StreamingSectorCategory::Quest;
      if (!quest) {
        if (sector.variants.size() == 0) {
          continue;
        }
        const auto &low = sector.streamingBox.Min, &high = sector.streamingBox.Max;
        Box box;
        box.Add(low.X - kBeside, low.Y - kBeside, low.Z - kBeside);
        box.Add(high.X + kBeside, high.Y + kBeside, high.Z + kBeside);
        if (!box.Meets(aNear)) {
          continue;
        }
      }
      SectorInfo info;
      info.path = sector.data.path.hash;
      info.quest = quest;
      for (const auto &variant : sector.variants) {
        const char *name = variant.name.ToString();
        info.names.push_back({variant.rangeIndex, name ? name : ""});
      }
      aOut.push_back(std::move(info));
    }
  }
  if (missing > 0) {
    aError = std::to_string(missing) + " of " + std::to_string(world->blockRefs.size()) + " blocks are not loaded";
  }
  return missing == 0;
}

bool Inside(const Outline &aOutline, double aX, double aY) {
  bool inside = false;
  for (size_t i = 0, j = aOutline.size() - 1; i < aOutline.size(); j = i++) {
    const Point &a = aOutline[i], &b = aOutline[j];
    if ((a.y > aY) != (b.y > aY) && aX < (b.x - a.x) * (aY - a.y) / (b.y - a.y) + a.x) {
      inside = !inside;
    }
  }
  return inside;
}

// The flat plane nearest an outline's corners, as its height at their middle and how it climbs along x and y.
struct Plane {
  double x = 0, y = 0, z = 0, alongX = 0, alongY = 0;

  explicit Plane(const Outline &aOutline) {
    const double count = static_cast<double>(aOutline.size());
    for (const Point &p : aOutline) {
      x += p.x / count, y += p.y / count, z += p.z / count;
    }
    double xx = 0, xy = 0, yy = 0, xz = 0, yz = 0;
    for (const Point &p : aOutline) {
      const double dx = p.x - x, dy = p.y - y, dz = p.z - z;
      xx += dx * dx, xy += dx * dy, yy += dy * dy, xz += dx * dz, yz += dy * dz;
    }
    const double size = xx * yy - xy * xy;
    if (size > 1e-6) {
      alongX = (xz * yy - yz * xy) / size, alongY = (yz * xx - xz * xy) / size;
    }
  }

  double At(double aX, double aY) const { return z + alongX * (aX - x) + alongY * (aY - y); }
};

std::vector<Floor> FloorsOf(const std::vector<Gap> &aGaps) {
  std::vector<Floor> floors;
  for (size_t n = 0; n < aGaps.size(); ++n) {
    for (const Outline &outline : aGaps[n].floors) {
      if (outline.size() < 3) {
        continue;
      }
      const Plane plane(outline);
      Box flat;
      for (const Point &p : outline) {
        flat.Add(p.x, p.y, 0);
      }
      Floor floor;
      floor.gap = n;
      const double wide = flat.high[0] - flat.low[0], deep = flat.high[1] - flat.low[1];
      const double step = (std::max)(kCell, std::sqrt(wide * deep / kMostCells));
      floor.cells.step = step;
      for (double y = flat.low[1] + step / 2; y < flat.high[1]; y += step) {
        for (double x = flat.low[0] + step / 2; x < flat.high[0]; x += step) {
          const auto within = [&](const Outline &cut) { return Inside(cut, x, y); };
          if (!Inside(outline, x, y) || std::any_of(aGaps[n].cuts.begin(), aGaps[n].cuts.end(), within)) {
            continue;
          }
          const double z = plane.At(x, y);
          floor.cells.places.insert(floor.cells.places.end(), {x, y, z});
          floor.box.Add(x - step / 2, y - step / 2, z + kLow);
          floor.box.Add(x + step / 2, y + step / 2, z + kTop);
        }
      }
      if (!floor.cells.places.empty()) {
        floors.push_back(std::move(floor));
      }
    }
  }
  return floors;
}

struct Context {
  const GameFile *file;
};

bool ReadBlock(void *aContext, size_t aIndex, std::vector<uint8_t> &aOut, std::string &aError) {
  return static_cast<Context *>(aContext)->file->Block(aIndex, aOut, aError);
}

void Axes(const sectorfile::Item &aItem, MeshShape::Placed &aOut) {
  const double i = aItem.turn[0], j = aItem.turn[1], k = aItem.turn[2], r = aItem.turn[3];
  const double x[3] = {1 - 2 * (j * j + k * k), 2 * (i * j + k * r), 2 * (i * k - j * r)};
  const double y[3] = {2 * (i * j - k * r), 1 - 2 * (i * i + k * k), 2 * (j * k + i * r)};
  const double z[3] = {2 * (i * k + j * r), 2 * (j * k - i * r), 1 - 2 * (i * i + j * j)};
  for (int n = 0; n < 3; ++n) {
    aOut.at[n] = aItem.at[n];
    aOut.x[n] = x[n] * aItem.size[0], aOut.y[n] = y[n] * aItem.size[1], aOut.z[n] = z[n] * aItem.size[2];
  }
}

Box BoxOf(const MeshShape::Placed &aMesh, const Box &aOwn) {
  Box box;
  for (int corner = 0; corner < 8; ++corner) {
    double p[3];
    const double a = (corner & 1 ? aOwn.high : aOwn.low)[0], b = (corner & 2 ? aOwn.high : aOwn.low)[1], c = (corner & 4 ? aOwn.high : aOwn.low)[2];
    for (int n = 0; n < 3; ++n) {
      p[n] = aMesh.at[n] + aMesh.x[n] * a + aMesh.y[n] * b + aMesh.z[n] * c;
    }
    box.Add(p[0], p[1], p[2]);
  }
  return box;
}

bool Stands(const Floor &aFloor, const float aAt[3]) {
  const double reach = aFloor.cells.step / 2 + 1e-6;
  const auto &places = aFloor.cells.places;
  for (size_t i = 0; i + 2 < places.size(); i += 3) {
    if (std::fabs(places[i] - aAt[0]) <= reach && std::fabs(places[i + 1] - aAt[1]) <= reach) {
      return aAt[2] > places[i + 2] - kUnder && aAt[2] < places[i + 2] + kTop;
    }
  }
  return false;
}

// Away from the game's own thread: finds what can be in the gaps, all but the shapes of meshes.
Found Look(const std::vector<SectorInfo> &aSectors, const std::vector<Floor> &aFloors, size_t aGaps) {
  const std::lock_guard hold(s_reading);
  const auto start = Clock::now();
  Found found;
  found.names.resize(aGaps);
  size_t disk = 0, unpacked = 0, read = 0, failed = 0, things = 0;
  std::string error;

  for (const SectorInfo &info : aSectors) {
    auto &sector = s_sectors[info.path];
    if (!sector) {
      GameFile file;
      Context context{&file};
      auto made = std::make_shared<sectorfile::Sector>();
      std::string why;
      if (!file.Open(info.path, why) ||
          !sectorfile::Read(file.Main().data(), file.Main().size(), info.quest, &ReadBlock, &context, *made, why)) {
        ++failed;
        error = std::to_string(info.path) + ": " + why;
      }
      made->items.shrink_to_fit();
      ++read, disk += file.DiskSize(), unpacked += file.Main().size();
      sector = std::move(made);
    }
    for (const sectorfile::Item &item : sector->items) {
      ++things;
      const auto name = [&]() -> std::string {
        for (const auto &[range, text] : info.names) {
          if (range == item.range && !text.empty()) {
            return text;
          }
        }
        return info.quest ? "a quest" : "a variant";
      };
      if (item.entity) {
        for (const Floor &floor : aFloors) {
          if (!found.names[floor.gap].empty() || !Stands(floor, item.at)) {
            continue;
          }
          const auto [seen, isNew] = s_seen.try_emplace(item.file, false);
          if (isNew) {
            GameFile file;
            std::string why;
            seen->second = file.Open(item.file, why) && sectorfile::IsSeen(file.Main().data(), file.Main().size());
          }
          if (seen->second) {
            found.names[floor.gap] = name();
          }
        }
        continue;
      }
      auto &own = s_boxes[item.file];
      if (!own) {
        own = std::make_unique<Box>();
        GameFile file;
        std::string why;
        float low[3] = {}, high[3] = {};
        if (file.Open(item.file, why) && sectorfile::MeshBox(file.Main().data(), file.Main().size(), low, high)) {
          own->Add(low[0], low[1], low[2]);
          own->Add(high[0], high[1], high[2]);
        }
      }
      // A mesh's place can be hundreds of metres from the mesh, so only its box says where it is.
      if (own->low[0] > own->high[0]) {
        continue;
      }
      Candidate candidate;
      Axes(item, candidate.mesh);
      const Box box = BoxOf(candidate.mesh, *own);
      for (size_t n = 0; n < aFloors.size(); ++n) {
        if (box.Meets(aFloors[n].box)) {
          candidate.mesh.over.push_back(n);
        }
      }
      if (!candidate.mesh.over.empty()) {
        candidate.mesh.path = std::to_string(item.file);
        candidate.mesh.number = static_cast<int>(found.meshes.size());
        candidate.name = name();
        found.meshes.push_back(std::move(candidate));
      }
    }
  }
  char note[256];
  snprintf(note, sizeof(note), "sectors %zu, read %zu in %.0f ms, %.1f MB on disk, %.1f MB unpacked, failed %zu, things %zu, shapes %zu", aSectors.size(), read,
           std::chrono::duration<double, std::milli>(Clock::now() - start).count(), disk / 1048576.0, unpacked / 1048576.0, failed, things,
           found.meshes.size());
  found.note = note;
  if (failed > 0) {
    found.note += ", last failure " + error;
  }
  return found;
}

} // namespace

int Start(std::vector<Gap> aGaps) {
  Job job;
  job.start = Clock::now();
  job.floors = FloorsOf(aGaps);
  Box near_;
  for (const Floor &floor : job.floors) {
    near_.Add(floor.box.low[0], floor.box.low[1], floor.box.low[2]);
    near_.Add(floor.box.high[0], floor.box.high[1], floor.box.high[2]);
  }
  std::vector<SectorInfo> sectors;
  if (job.floors.empty()) {
    job.found.names.resize(aGaps.size());
  } else if (Sectors(near_, sectors, job.error)) {
    job.reading = std::async(std::launch::async, [sectors = std::move(sectors), floors = job.floors, count = aGaps.size()] {
      return Look(sectors, floors, count);
    });
  }
  s_jobs[++s_lastJob] = std::move(job);
  return s_lastJob;
}

std::vector<std::string> Answer(int aNumber) {
  const auto at = s_jobs.find(aNumber);
  if (at == s_jobs.end()) {
    return {"-1", "no such number"};
  }
  Job &job = at->second;
  if (!job.error.empty()) {
    const std::string error = job.error;
    s_jobs.erase(at);
    return {"-1", error};
  }
  if (job.reading.valid()) {
    if (job.reading.wait_for(std::chrono::seconds(0)) != std::future_status::ready) {
      return {"0"};
    }
    job.found = job.reading.get();
    std::vector<MeshShape::Placed> meshes;
    for (const Candidate &candidate : job.found.meshes) {
      meshes.push_back(candidate.mesh);
    }
    if (!meshes.empty()) {
      std::vector<MeshShape::Cells> cells;
      for (const Floor &floor : job.floors) {
        cells.push_back(floor.cells);
      }
      job.shapes = MeshShape::StartOver(meshes, std::move(cells), kLow, kTop);
    }
  }
  auto &names = job.found.names;
  if (job.shapes != 0) {
    const std::vector<float> values = MeshShape::Answer(job.shapes);
    if (values.empty() || values[0] == 0.0F) {
      return {"0"};
    }
    const auto in = [&](size_t mesh, size_t floor) {
      std::string &name = names[job.floors[floor].gap];
      if (name.empty()) {
        name = job.found.meshes[mesh].name;
      }
    };
    const size_t unread = values.size() > 1 ? static_cast<size_t>(values[1]) : 0;
    // One whose shape is not known is taken as its box.
    for (size_t i = 0; i < unread; ++i) {
      const size_t mesh = static_cast<size_t>(values[2 + i]) - 1;
      for (const size_t floor : job.found.meshes[mesh].mesh.over) {
        in(mesh, floor);
      }
    }
    for (size_t i = 2 + unread; i + 1 < values.size(); i += 2) {
      in(static_cast<size_t>(values[i]), static_cast<size_t>(values[i + 1]));
    }
    job.found.note += ", unread " + std::to_string(unread);
  }
  char took[64];
  snprintf(took, sizeof(took), ", %.0f ms in all", std::chrono::duration<double, std::milli>(Clock::now() - job.start).count());
  std::vector<std::string> out{"1", job.found.note + took};
  out.insert(out.end(), names.begin(), names.end());
  s_jobs.erase(at);
  return out;
}

} // namespace Switched
