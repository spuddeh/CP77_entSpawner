// The triangles of a mesh the game has loaded.
#include "MeshShape.hpp"

#include "GameFile.hpp"

#include "mesh/Shape.hpp"
#include "mesh/Surfaces.hpp"

#include <RED4ext/RED4ext.hpp>

#include <RED4ext/Scripting/Natives/Generated/CMesh.hpp>
#include <RED4ext/Scripting/Natives/Generated/rend/Chunk.hpp>
#include <RED4ext/Scripting/Natives/Generated/rend/RenderMeshBlob.hpp>

#include <windows.h>

#include <algorithm>
#include <chrono>
#include <functional>
#include <future>
#include <memory>
#include <unordered_map>
#include <utility>

namespace MeshShape {

namespace {

// The block of a mesh's file that is as big as its points and indices.
bool ReadPoints(const char *aPath, uint32_t aSize, std::vector<uint8_t> &aOut, std::string &aError) {
  GameFile file;
  if (!file.Open(GameFile::PathOf(aPath), aError)) {
    return false;
  }
  const auto &blocks = file.Blocks();
  for (size_t i = 0; i < blocks.size(); ++i) {
    if (blocks[i].size == aSize) {
      return file.Block(i, aOut, aError);
    }
  }
  aError = "no block of " + std::to_string(aSize) + " in " + std::to_string(blocks.size());
  return false;
}

} // namespace

namespace {

using Token = RED4ext::SharedPtr<RED4ext::ResourceToken<RED4ext::CMesh>>;

// A mesh that has to be loaded first is loading when this answers kLoading. The token keeps it at that.
constexpr const char *kLoading = "fail loading";
std::string Read(const char *aPath, std::vector<float> &aOut, Token &aToken);

} // namespace

std::string Read(const char *aPath, std::vector<float> &aOut) {
  Token token;
  return Read(aPath, aOut, token);
}

namespace {

std::string Read(const char *aPath, std::vector<float> &aOut, Token &aToken) {
  using Usage = RED4ext::GpuWrapApi::VertexPacking::ePackingUsage;
  using Type = RED4ext::GpuWrapApi::VertexPacking::ePackingType;

  // One that is loaded comes back at once. The token it was loaded by can be gone, as what is spawned holds only the mesh.
  if (!aToken) {
    aToken = RED4ext::ResourceLoader::Get()->LoadAsync<RED4ext::CMesh>(GameFile::PathOf(aPath));
  }
  if (!aToken || aToken->IsFailed()) {
    return "fail no such mesh";
  }
  if (!aToken->IsLoaded()) {
    return kLoading;
  }
  auto &mesh = aToken->Get();
  auto *rtti = RED4ext::CRTTISystem::Get();
  if (!mesh || !mesh->GetType()->IsA(rtti->GetClass("CMesh"))) {
    return "fail not a mesh";
  }
  auto &resource = mesh->renderResourceBlob;
  if (!resource || !resource->GetType()->IsA(rtti->GetClass("rendRenderMeshBlob"))) {
    return "fail no render data";
  }
  auto *blob = static_cast<RED4ext::rend::RenderMeshBlob *>(resource.GetPtr());
  const auto &header = blob->header;

  meshshape::Buffer buffer;
  buffer.data = static_cast<const uint8_t *>(blob->renderBuffer.buffer.data);
  buffer.size = blob->renderBuffer.buffer.size;
  buffer.indexStart = header.indexBufferOffset;
  const float scale[3] = {header.quantizationScale.X, header.quantizationScale.Y, header.quantizationScale.Z};
  const float offset[3] = {header.quantizationOffset.X, header.quantizationOffset.Y, header.quantizationOffset.Z};
  for (int i = 0; i < 3; ++i) {
    buffer.scale[i] = scale[i];
    buffer.offset[i] = offset[i];
  }
  std::string error;
  std::vector<uint8_t> points;
  if (!buffer.data || buffer.size == 0) {
    // The game lets go of the points once the mesh is loaded, and keeps the rest of the header.
    if (!ReadPoints(aPath, header.indexBufferOffset + header.indexBufferSize, points, error)) {
      return "fail " + error;
    }
    buffer.data = points.data();
    buffer.size = points.size();
  }
  for (const auto &chunk : header.renderChunkInfos) {
    // Bit 0 is the closest level of detail.
    if ((chunk.lodMask & 1) == 0) {
      continue;
    }
    const auto &vertices = chunk.chunkVertices;
    const RED4ext::GpuWrapApi::VertexPacking::PackingElement *position = nullptr;
    for (uint32_t i = 0; i < vertices.vertexLayout.elements.Size(); ++i) {
      const auto &element = vertices.vertexLayout.elements[i];
      if (element.usage == Usage::PS_Position && element.usageIndex == 0) {
        position = &element;
        break;
      }
    }
    if (!position || position->type != Type::PT_Short4N || position->streamIndex >= vertices.byteOffsets.Size() ||
        position->streamIndex >= vertices.vertexLayout.slotStrides.Size()) {
      error = "points of another kind";
      continue;
    }
    meshshape::Part part;
    part.positionOffset = vertices.byteOffsets[position->streamIndex];
    part.stride = vertices.vertexLayout.slotStrides[position->streamIndex];
    part.vertices = chunk.numVertices;
    part.indexOffset = chunk.chunkIndices.teOffset;
    part.indices = chunk.numIndices;
    meshshape::Read(buffer, part, aOut, error);
  }
  if (aOut.empty()) {
    return "fail " + (error.empty() ? std::string("no parts") : error);
  }
  return "ok " + std::to_string(aOut.size() / 9) + (error.empty() ? "" : ", a part left out: " + error);
}

constexpr size_t kMostKept = size_t{64} << 20;
// A mesh that could not be read, such as one still loading, is tried again after this long.
constexpr ULONGLONG kRetryMs = 2000;

struct Kept {
  // Null until it is read. Work under way holds on to it when it is no longer kept.
  std::shared_ptr<const meshshape::Shape> shape;
  uint64_t used = 0;
  ULONGLONG failedAt = 0;
  Token token;
};

std::unordered_map<std::string, Kept> s_kept;
size_t s_bytes = 0;
uint64_t s_uses = 0;

size_t BytesOf(const Kept &aKept) { return aKept.shape ? aKept.shape->triangles.capacity() * sizeof(float) : 0; }

void MakeRoom(const std::string &aFor) {
  while (s_bytes > kMostKept) {
    auto oldest = s_kept.end();
    for (auto it = s_kept.begin(); it != s_kept.end(); ++it) {
      if (it->first != aFor && BytesOf(it->second) > 0 && (oldest == s_kept.end() || it->second.used < oldest->second.used)) {
        oldest = it;
      }
    }
    if (oldest == s_kept.end()) {
      return;
    }
    s_bytes -= BytesOf(oldest->second);
    s_kept.erase(oldest);
  }
}

// The shape of a mesh, read when it is not kept. Null when there is none, and aLoading says whether there will be.
std::shared_ptr<const meshshape::Shape> ShapeOf(const std::string &aPath, bool &aLoading) {
  aLoading = false;
  Kept &kept = s_kept[aPath];
  kept.used = ++s_uses;
  if (!kept.shape) {
    const ULONGLONG now = GetTickCount64();
    if (kept.failedAt != 0 && now - kept.failedAt < kRetryMs) {
      return nullptr;
    }
    std::vector<float> triangles;
    if (Read(aPath.c_str(), triangles, kept.token) == kLoading) {
      aLoading = true;
      return nullptr;
    }
    kept.token = nullptr;
    if (triangles.empty()) {
      kept.failedAt = now;
      return nullptr;
    }
    triangles.shrink_to_fit();
    kept.shape = std::make_shared<const meshshape::Shape>(meshshape::Make(std::move(triangles)));
    kept.failedAt = 0;
    s_bytes += BytesOf(kept);
    MakeRoom(aPath);
  }
  return kept.shape;
}

// Meshes are read for this long at a time, and one still loading is waited for this long.
constexpr double kReadMs = 6.0;
constexpr ULONGLONG kLoadMs = 6000;
// Work is done on no more than this many triangles: the meshes given first.
constexpr size_t kMostTriangles = 2000000;

using Piece = std::pair<Placed, std::shared_ptr<const meshshape::Shape>>;
// Is given what was read, and where its numbers are from.
using Work = std::function<std::vector<float>(const std::vector<Piece> &aPieces, const double aOrigin[3])>;

struct Job {
  std::vector<Placed> meshes;
  size_t next = 0, triangles = 0;
  ULONGLONG giveUpAt = 0;
  std::vector<Piece> pieces;
  std::vector<float> unread; // which of the meshes, counted from 1
  Work work;
  std::future<std::vector<float>> answer;
};

std::unordered_map<int, Job> s_jobs;
int s_lastJob = 0;

int Start(const std::vector<Placed> &aMeshes, Work aWork) {
  Job job;
  job.meshes = aMeshes;
  job.giveUpAt = GetTickCount64() + kLoadMs;
  job.work = std::move(aWork);
  s_jobs[++s_lastJob] = std::move(job);
  return s_lastJob;
}

// Triangles in the world, from an origin, with their front counter-clockwise.
std::vector<double> WorldTriangles(const std::vector<Piece> &aPieces, const double aOrigin[3]) {
  std::vector<double> out;
  size_t count = 0;
  for (const auto &[mesh, shape] : aPieces) {
    count += shape->triangles.size();
  }
  out.reserve(count);
  for (const auto &[mesh, shape] : aPieces) {
    const double *x = mesh.x, *y = mesh.y, *z = mesh.z;
    const double size = x[0] * (y[1] * z[2] - y[2] * z[1]) - x[1] * (y[0] * z[2] - y[2] * z[0]) + x[2] * (y[0] * z[1] - y[1] * z[0]);
    // In the game's files it is clockwise, unless the mesh is mirrored.
    const size_t order[3] = {0, size > 0 ? 6U : 3U, size > 0 ? 3U : 6U};
    const std::vector<float> &from = shape->triangles;
    for (size_t i = 0; i + 8 < from.size(); i += 9) {
      for (const size_t corner : order) {
        const float *p = &from[i + corner];
        for (int axis = 0; axis < 3; ++axis) {
          out.push_back(mesh.at[axis] - aOrigin[axis] + x[axis] * p[0] + y[axis] * p[1] + z[axis] * p[2]);
        }
      }
    }
  }
  return out;
}

std::vector<float> Told(const std::vector<meshshape::Surface> &aSurfaces) {
  std::vector<float> out;
  const auto add = [&](double value) { out.push_back(static_cast<float>(value)); };
  const auto point = [&](const meshshape::Point &p) { add(p.x), add(p.y), add(p.z); };
  for (const meshshape::Surface &surface : aSurfaces) {
    add(surface.stairs), add(surface.area), add(static_cast<double>(surface.corners.size()));
    for (const meshshape::Point &p : surface.corners) {
      point(p);
    }
    add(static_cast<double>(surface.holes.size()));
    for (size_t n = 0; n < surface.holes.size(); ++n) {
      add(surface.holesClear[n]), add(static_cast<double>(surface.holes[n].size()));
      for (const meshshape::Point &p : surface.holes[n]) {
        point(p);
      }
    }
    add(static_cast<double>(surface.slabs.size()));
    for (const meshshape::Slab &slab : surface.slabs) {
      point(slab.middle), point(slab.right), point(slab.forward);
      add(slab.half[0]), add(slab.half[1]), add(slab.half[2]), add(slab.stairs);
    }
  }
  return out;
}

} // namespace

int StartSurfaces(const std::vector<Placed> &aMeshes) {
  return Start(aMeshes, [](const std::vector<Piece> &aPieces, const double aOrigin[3]) { return Told(meshshape::FindSurfaces(WorldTriangles(aPieces, aOrigin))); });
}

int StartBlocked(const std::vector<Placed> &aMeshes, std::vector<double> aCells, double aStep, double aLow, double aTall, double aTop) {
  return Start(aMeshes, [cells = std::move(aCells), aStep, aLow, aTall, aTop](const std::vector<Piece> &aPieces, const double aOrigin[3]) {
    std::vector<double> moved = cells;
    for (size_t i = 0; i < moved.size(); ++i) {
      moved[i] -= aOrigin[i % 3];
    }
    return meshshape::FindBlocked(WorldTriangles(aPieces, aOrigin), moved, aStep, aLow, aTall, aTop);
  });
}

int StartOver(const std::vector<Placed> &aMeshes, std::vector<Cells> aCells, double aLow, double aTop) {
  // Asked for all at once, as they are waited for one after another.
  for (const Placed &mesh : aMeshes) {
    Kept &kept = s_kept[mesh.path];
    if (!kept.shape && !kept.token && kept.failedAt == 0) {
      kept.token = RED4ext::ResourceLoader::Get()->LoadAsync<RED4ext::CMesh>(GameFile::PathOf(mesh.path.c_str()));
    }
  }
  return Start(aMeshes, [cells = std::move(aCells), aLow, aTop](const std::vector<Piece> &aPieces, const double aOrigin[3]) {
    std::vector<float> out;
    for (const Piece &piece : aPieces) {
      const std::vector<double> triangles = WorldTriangles({piece}, aOrigin);
      for (size_t n = 0; n < cells.size(); ++n) {
        if (std::find(piece.first.over.begin(), piece.first.over.end(), n) == piece.first.over.end()) {
          continue;
        }
        std::vector<double> moved = cells[n].places;
        for (size_t i = 0; i < moved.size(); ++i) {
          moved[i] -= aOrigin[i % 3];
        }
        const auto over = meshshape::FindBlocked(triangles, moved, cells[n].step, aLow, aLow, aTop);
        if (std::find(over.begin(), over.end(), 2.0F) != over.end()) {
          out.push_back(static_cast<float>(piece.first.number));
          out.push_back(static_cast<float>(n));
        }
      }
    }
    return out;
  });
}

std::vector<float> Answer(int aNumber) {
  const auto found = s_jobs.find(aNumber);
  if (found == s_jobs.end()) {
    return {-1.0F};
  }
  Job &job = found->second;
  if (!job.answer.valid()) {
    const auto start = std::chrono::steady_clock::now();
    while (job.next < job.meshes.size()) {
      if (std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count() > kReadMs) {
        return {0.0F};
      }
      const Placed &mesh = job.meshes[job.next];
      bool loading = false;
      auto shape = ShapeOf(mesh.path, loading);
      if (!shape && loading && GetTickCount64() < job.giveUpAt) {
        return {0.0F};
      }
      ++job.next;
      if (!shape || job.triangles + shape->triangles.size() / 9 > kMostTriangles) {
        job.unread.push_back(static_cast<float>(job.next));
        continue;
      }
      job.triangles += shape->triangles.size() / 9;
      job.pieces.push_back({mesh, std::move(shape)});
    }
    job.answer = std::async(std::launch::async, [pieces = std::move(job.pieces), work = std::move(job.work), first = job.meshes.empty() ? Placed{} : job.meshes[0]] {
      return work(pieces, first.at);
    });
  }
  if (job.answer.wait_for(std::chrono::seconds(0)) != std::future_status::ready) {
    return {0.0F};
  }
  std::vector<float> out{1.0F, static_cast<float>(job.unread.size())};
  out.insert(out.end(), job.unread.begin(), job.unread.end());
  const std::vector<float> values = job.answer.get();
  out.insert(out.end(), values.begin(), values.end());
  s_jobs.erase(found);
  return out;
}

float Cast(const char *aPath, const float aOrigin[3], const float aDirection[3]) {
  bool loading = false;
  const auto shape = ShapeOf(aPath, loading);
  return shape ? meshshape::Cast(*shape, aOrigin, aDirection) : -2.0F;
}

std::string Status() {
  size_t unread = 0;
  for (const auto &[path, kept] : s_kept) {
    unread += kept.shape ? 0 : 1;
  }
  return "shapes " + std::to_string(s_kept.size() - unread) + ", " + std::to_string(s_bytes >> 20) + " MB, unread " + std::to_string(unread);
}

} // namespace MeshShape
