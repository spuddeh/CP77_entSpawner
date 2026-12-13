// The triangles of a mesh the game has loaded.
#include "MeshShape.hpp"

#include "mesh/File.hpp"
#include "mesh/Shape.hpp"
#include "mesh/Surfaces.hpp"

#include <RED4ext/RED4ext.hpp>
#include <RED4ext/ResourceDepot.hpp>

#include <RED4ext/Scripting/Natives/Generated/CMesh.hpp>
#include <RED4ext/Scripting/Natives/Generated/rend/Chunk.hpp>
#include <RED4ext/Scripting/Natives/Generated/rend/RenderMeshBlob.hpp>

#include <windows.h>

#include <algorithm>
#include <malloc.h>
#include <chrono>
#include <cstdlib>
#include <functional>
#include <future>
#include <memory>
#include <string_view>
#include <unordered_map>
#include <utility>

namespace MeshShape {

namespace {

// Game 2.5 only: the hash and the layouts below are read from that exe.
//
// SharedPtr<serialization::IAsyncSource> res::IResourceDepot::CreateResourceAsyncSource(res::ResourcePath)
// It finds a file as the game does, in the game's archives and in those of mods.
constexpr uint32_t kCreateSource = 3048356716;

struct ReadSizes {
  uint32_t unk00;
  uint8_t unk04[4];
  uint32_t size;     // 08, unpacked
  uint32_t diskSize; // 0C
  uint32_t bufferOffset;
  uint32_t bufferSize;
  uint32_t unk18;
};
static_assert(sizeof(ReadSizes) == 0x1C);

struct Span {
  uint8_t *begin;
  uint8_t *end;
};

// serialization::IAsyncSource. A place in it counts the file's main part unpacked, and the blocks behind it as they are stored.
struct Source {
  using AllocatorType = RED4ext::Memory::ResourceAllocator;

  virtual ~Source() = default;                                             // 00
  virtual void sub_08() = 0;                                               // 08
  virtual void sub_10() = 0;                                               // 10
  virtual uint32_t GetSizeOnDisk() const = 0;                              // 18, of the main part
  virtual void sub_20() = 0;                                               // 20
  virtual ReadSizes GetReadSizes(uint32_t aOffset, uint32_t aSize) const = 0; // 28
  virtual void sub_30() = 0;                                               // 30
  virtual void sub_38() = 0;                                               // 38
  virtual void sub_40() = 0;                                               // 40
  virtual void sub_48() = 0;                                               // 48
  // Waits for the bytes when it is given no event. They come as they are stored, and in whole pages.
  virtual bool ReadInline(uint32_t aOffset, uint32_t aSize, const Span &aSpan, uint8_t aPriority, uint8_t aRequestSource,
                          void *aEvent) const = 0; // 50
};

using CreateSource_t = RED4ext::SharedPtr<Source> *(*)(RED4ext::ResourceDepot *, RED4ext::SharedPtr<Source> *, RED4ext::ResourcePath);
using Decompress_t = int64_t (*)(const void *, int64_t, void *, int64_t, int, int, int, void *, int64_t, void *, void *, void *, int64_t, int);
// How much memory unpacking to a size takes, for any kind of stream.
using MemoryNeeded_t = int64_t (*)(int, int64_t);

constexpr uint32_t kPage = 4096;
// No mesh comes near this.
constexpr uint32_t kMostRead = 256U << 20;

struct FreePages {
  void operator()(uint8_t *aPages) const { _aligned_free(aPages); }
};
using Pages = std::unique_ptr<uint8_t, FreePages>;

int64_t UnpackWithGame(const uint8_t *aIn, int64_t aInSize, uint8_t *aOut, int64_t aOutSize) {
  static const HMODULE library = GetModuleHandleW(L"oo2ext_7_win64.dll");
  static const auto decompress = library ? reinterpret_cast<Decompress_t>(GetProcAddress(library, "OodleLZ_Decompress")) : nullptr;
  static const auto memoryNeeded =
      library ? reinterpret_cast<MemoryNeeded_t>(GetProcAddress(library, "OodleLZDecoder_MemorySizeNeeded")) : nullptr;
  if (!decompress || !memoryNeeded) {
    return 0;
  }
  // The game ends itself when the library asks for memory, so it is given all it needs.
  std::vector<uint8_t> memory(static_cast<size_t>((std::max)(memoryNeeded(-1, aOutSize), int64_t{0})));
  if (memory.empty()) {
    return 0;
  }
  // Checks the stream as it goes, and never writes past the end.
  return decompress(aIn, aInSize, aOut, aOutSize, 1, 0, 0, nullptr, 0, nullptr, nullptr, memory.data(), static_cast<int64_t>(memory.size()), 3);
}

bool ReadStored(const Source &aSource, uint32_t aOffset, uint32_t aSize, Pages &aOut, std::string &aError) {
  if (aSize == 0 || aSize > kMostRead) {
    aError = "no bytes to read";
    return false;
  }
  const uint32_t whole = (aSize + kPage - 1) & ~(kPage - 1);
  aOut.reset(static_cast<uint8_t *>(_aligned_malloc(whole, kPage)));
  if (!aOut) {
    aError = "no memory";
    return false;
  }
  if (!aSource.ReadInline(aOffset, aSize, {aOut.get(), aOut.get() + whole}, 0, 6, nullptr)) {
    aError = "the file was not read";
    return false;
  }
  return true;
}

// A path, or the number one stands for, in decimal.
RED4ext::ResourcePath PathOf(const char *aPath) {
  const std::string_view text = aPath;
  if (!text.empty() && text.find_first_not_of("0123456789") == std::string_view::npos) {
    return RED4ext::ResourcePath(std::strtoull(aPath, nullptr, 10));
  }
  return RED4ext::ResourcePath(aPath);
}

// The block of a mesh's file that is as big as its points and indices.
bool ReadPoints(const char *aPath, uint32_t aSize, std::vector<uint8_t> &aOut, std::string &aError) {
  static const auto create = reinterpret_cast<CreateSource_t>(RED4ext::UniversalRelocBase::Resolve(kCreateSource));
  auto *depot = RED4ext::ResourceDepot::Get();
  if (!create || !depot) {
    aError = "no depot";
    return false;
  }
  RED4ext::SharedPtr<Source> source;
  create(depot, &source, PathOf(aPath));
  if (!source) {
    aError = "no such file";
    return false;
  }

  Pages stored;
  std::vector<uint8_t> main;
  const uint32_t diskSize = source->GetSizeOnDisk();
  const ReadSizes sizes = source->GetReadSizes(0, diskSize);
  if (!ReadStored(*source, 0, diskSize, stored, aError) ||
      !meshfile::Unpack(stored.get(), diskSize, (std::max)(sizes.size, diskSize), &UnpackWithGame, main, aError)) {
    aError = "main part, " + std::to_string(diskSize) + " of " + std::to_string(sizes.size) + ": " + aError;
    return false;
  }
  std::vector<meshfile::Block> blocks;
  if (!meshfile::Blocks(main.data(), main.size(), blocks, aError)) {
    return false;
  }
  for (const auto &block : blocks) {
    if (block.size != aSize) {
      continue;
    }
    if (!ReadStored(*source, block.offset, block.diskSize, stored, aError) ||
        !meshfile::Unpack(stored.get(), block.diskSize, block.size, &UnpackWithGame, aOut, aError)) {
      aError = "points: " + aError;
      return false;
    }
    return true;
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
    aToken = RED4ext::ResourceLoader::Get()->LoadAsync<RED4ext::CMesh>(PathOf(aPath));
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
using Work = std::function<std::vector<float>(const std::vector<double> &aTriangles, const double aOrigin[3])>;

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
    for (const auto &hole : surface.holes) {
      add(static_cast<double>(hole.size()));
      for (const meshshape::Point &p : hole) {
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
  return Start(aMeshes, [](const std::vector<double> &aTriangles, const double *) { return Told(meshshape::FindSurfaces(aTriangles)); });
}

int StartBlocked(const std::vector<Placed> &aMeshes, std::vector<double> aCells, double aStep, double aLow, double aTall, double aTop) {
  return Start(aMeshes, [cells = std::move(aCells), aStep, aLow, aTall, aTop](const std::vector<double> &aTriangles, const double aOrigin[3]) {
    std::vector<double> moved = cells;
    for (size_t i = 0; i < moved.size(); ++i) {
      moved[i] -= aOrigin[i % 3];
    }
    return meshshape::FindBlocked(aTriangles, moved, aStep, aLow, aTall, aTop);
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
      return work(WorldTriangles(pieces, first.at), first.at);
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
