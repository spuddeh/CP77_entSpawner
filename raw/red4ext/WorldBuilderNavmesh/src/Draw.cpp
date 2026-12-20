// Draws lines, filled shapes and labels in the world with the game's own renderer.
//
// The engine can draw debug shapes, but its gameplay frame never runs the step that does,
// CRenderNode_RenderDebugFragments. That step claims the buffers it needs when it is run, so it can be
// run inside another step: kind 0 (shapes) before the upscaler, which then smooths them with the rest of
// the scene, and kind 1 (text) inside UpdateGlyphCacheTexture. Drawn after the upscaler, what is hidden
// behind a plant flickers, because the depth it is tested against moves a little every frame.
//
// Every step runs twice a frame, first to claim its buffers and then to draw. The engine answers the
// second run's requests with the first run's, in order, so a frame has to do the same in both: one
// request more or fewer crashes the game.
//
// A frame is put together on several threads, and other mods may draw this way too. So the step is given
// copies of what it reads, and a list of shapes of its own, nothing that is shared is changed, and it is run
// past any hook on it.
#include "Draw.hpp"

#include <RED4ext/Scripting/Natives/Generated/Color.hpp>
#include <RED4ext/Scripting/Natives/Vector4.hpp>

#include <Windows.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <deque>
#include <fstream>
#include <map>
#include <mutex>
#include <span>
#include <string>
#include <tuple>
#include <unordered_map>
#include <vector>

namespace Draw {
namespace {

const RED4ext::v1::Sdk *s_sdk = nullptr;
RED4ext::v1::PluginHandle s_handle = nullptr;

// Engine functions, by RED4ext address hash.
constexpr uint32_t kFragmentsExecute = 2431525523; // CRenderNode_RenderDebugFragments::Execute
constexpr uint32_t kCollectExecute = 1862147922;   // CRenderNode_CollectDebug::Execute
constexpr uint32_t kUpscaleExecute = 4233240033;   // CRenderNode_ApplyDLSS::Execute, the first of the upscalers
constexpr uint32_t kSubpixelOffset = 2472677450;   // CRenderCamera::SetSubpixelOffset
constexpr uint32_t kCalculateMatrices = 1097666260; // CRenderCamera::CalculateMatrices
constexpr uint32_t kGlyphExecute = 110896081;      // CRenderNode_UpdateGlyphCacheTexture::Execute
constexpr uint32_t kCreateDrawer = 3379896304;     // makes a drawer, which holds shapes to draw
constexpr uint32_t kSettingsDtor = 1724256169;     // how a drawer's shape looks
constexpr uint32_t kBuilderCtor = 4016837104; // rend::FragmentBuilder
constexpr uint32_t kBuilderDtor = 3134196510;
constexpr uint32_t kAddFlatText = 3423147619;
constexpr uint32_t kFlush = 4163898632; // rend::FragmentBuilder::Flush
constexpr uint32_t kRegisterStage = 3460832650; // CRenderStageRegistry::RegisterStageId
constexpr uint32_t kClearBucket = 1426529377;   // RenderStageCollectorBucket::Clear(RenderStageChunkPageAllocator*)
constexpr uint32_t kDropReference = 2816742918; // red::internal::AtomicSharedStorage::InternalRelease
constexpr uint32_t kRenderer = 1931610229;      // GRender

using Execute_t = void (*)(void *aNode, void *aContext, void *aJobs);
using CreateDrawer_t = void *(*)(void *aInterface, const void *aMask, uint32_t aWidth, uint32_t aHeight);
using Settings_t = void *(*)(void *aSettings);
using BuilderCtor_t = void *(*)(void *aBuilder, void *aDrawer, uint8_t aPlane, int8_t aPriority);
using BuilderDtor_t = void (*)(void *aBuilder);
struct TextView {
  const char *text;
  uint32_t length;
};
using AddFlatText_t = void (*)(void *aBuilder, int32_t aX, int32_t aY, const TextView *aText, float aScale);
using Flush_t = void (*)(void *aBuilder);

using RegisterStage_t = uint32_t *(*)(void *aRegistry, uint32_t *aOut, const TextView *aName, uint32_t aUnused);
using ClearBucket_t = void (*)(void *aBucket, void *aPages);

// Hooked: each calls the engine's own.
Execute_t s_upscale = nullptr, s_glyph = nullptr;
using SubpixelOffset_t = void (*)(void *aCamera, float aX, float aY, uint32_t aWidth, uint32_t aHeight, uint32_t aPhase);
SubpixelOffset_t s_subpixelOffset = nullptr;
void (*s_calculateMatrices)(void *aCamera) = nullptr;
// Not hooked, and called past any hook other mods have on them.
Execute_t s_fragments = nullptr, s_collect = nullptr;
RegisterStage_t s_registerStage = nullptr;
ClearBucket_t s_clearBucket = nullptr;
bool (*s_dropReference)(void *aSlot) = nullptr; // true for the last one
void **s_renderer = nullptr;
CreateDrawer_t s_createDrawer = nullptr;
Settings_t s_settingsDtor = nullptr;
BuilderCtor_t s_builderCtor = nullptr;
BuilderDtor_t s_builderDtor = nullptr;
AddFlatText_t s_addFlatText = nullptr;
Flush_t s_flush = nullptr;

// SRenderNodeImplContext: the camera's data, and whether this run draws (bit 1) or claims buffers.
constexpr size_t kContextCamera = 0x18, kContextFlags = 0x30, kContextFlow = 0x08, kContextView = 0x34, kContextGroup = 0x38;
constexpr uint8_t kDraws = 2;
// Camera data: the drawer CollectDebug reads, and what collects shapes for the frame.
constexpr size_t kCameraDrawer = 0x24D0, kCameraCollector = 0x2C40, kCollector = 0x40;
// RenderStageCollector: a stage's buckets, and the size of one. GRender: its register of stages.
constexpr size_t kBuckets = 10, kBucketSize = 0x1C0, kStageRegistry = 0x120;
// The collector: its size, the memory it takes pages from, its camera and which of two lists it wants.
constexpr size_t kCollectorSize = 0xDF300, kCollectorPages = kCollector + 0x49F08, kCollectorCamera = 0x18, kCollectorList = 0xDF2C0;
// rend::FragmentBuilder: its size, its color, where text is in the world, and the flags its shapes are made with.
constexpr size_t kBuilderSize = 0x40550, kBuilderColor = 0x4E4, kBuilderTextPlace = 0x518, kBuilderFlags = 0x40534;
constexpr uint16_t kTextPlaced = 0x0400;
constexpr size_t kSettingsSize = 0x80, kSettingsStencil = 0x10, kSettingsFlags = 0x11, kSettingsColor = 0x18;
constexpr size_t kSettingsMatrix = 0x20, kSettingsList = 0x60;
// A drawer's newest shape, which starts with a pointer to how it looks.
constexpr size_t kDrawerNewest = 0x120;
// A drawer's virtual functions.
constexpr size_t kDrawerDelete = 0, kDrawerSubmit = 2;

// A step of the render graph as RenderDebugFragments and CollectDebug read it.
struct Node {
  uint8_t unused[0x18]{};
  int32_t kind = 0;
  int32_t feature = 0;
};

// The debug step's kinds.
constexpr int32_t kShapes = 0, kText = 1;
// How bright a color is in the scene, which the game goes on to darken: of filled shapes, and of lines.
constexpr float kFillGain = 1.2F, kLineGain = 6.0F;
// How much more solid a filled shape is in the scene, to look as solid as it is asked to be.
constexpr float kFillSolid = 1.7F;
// Thick lines have a black edge this many times as wide, so that they show on bright ground.
constexpr float kEdge = 1.8F;
// The context's size, and where it keeps what is bound.
constexpr size_t kContextSize = 0x48, kContextBound = 0x3A;
// The camera data's size, and the second of its sets of features: 70, 72, 73, 74, 76 and 78 are the upscalers.
constexpr size_t kCameraSize = 0x2C50, kCameraFeatures = 0x25B8, kCameraPosition = 0xE0;
// The frame's CRenderCamera in the camera data, and its offset for the frame: x, y, width, height and phase.
constexpr size_t kCameraView = 0xE0, kViewOffset = 0x370, kViewOffsetSize = 20;
constexpr float kFixedPoint = 1.0F / 131072.0F;
constexpr uint64_t kUpscaled = 1ULL << 6 | 1ULL << 8 | 1ULL << 9 | 1ULL << 10 | 1ULL << 12 | 1ULL << 14;

struct Vertex {
  float x, y, z;
  uint16_t color[4]; // linear half floats, which may be over 1
  uint32_t uv = 0;
};
static_assert(sizeof(Vertex) == 24);

// A drawer's shape, as the engine reads it.
struct Geometry {
  uint8_t mode = 0; // 0 lines, 2 triangles
  uint8_t flags = 0;
  uint8_t pad[6]{};
  const Vertex *vertices = nullptr;
  uint32_t vertexCount = 0;
  uint32_t pad2 = 0;
  const uint16_t *indices = nullptr;
  uint32_t indexCount = 0;
  uint32_t pad3 = 0;
  void *font = nullptr;
  void *glyphs = nullptr;
  uint32_t fontSize = 12;
  uint32_t glyphCount = 0;
  uint32_t fontStyle = 0x80000000;
  uint32_t pad4 = 0;
  void *mesh = nullptr;
};
static_assert(sizeof(Geometry) == 0x50);

// The engine's own buffers for one shape hold this many corners.
constexpr size_t kMostVertices = 8184;

enum class Shape { Lines, Triangles, Text };

// What is drawn over what: filled shapes, then hairlines, then thick lines, then their cores. Each is drawn this share of
// its distance nearer the camera, which hides bumps of the ground over it and keeps them apart.
enum class Layer { Fill, Hairline, Bar, Core };
constexpr float kPull[] = {0.015F, 0.023F, 0.027F, 0.029F};

struct Item {
  uint64_t channel;
  Shape shape;
  std::vector<RED4ext::Vector4> points;
  RED4ext::Color color;
  bool throughWalls = false;
  float size = 0; // width in metres, or the text's scale
  std::string text;
};

// What there is to draw. Written by scripts, read when a frame is drawn.
std::mutex s_lock;
std::vector<Item> s_items;
std::unordered_map<uint64_t, float> s_xray;
bool s_changed = false;
std::atomic<bool> s_wanted{false}, s_hasText{false};

// Read and written only while a frame is drawn.
std::mutex s_frameLock;
void *s_drawer = nullptr;
// Where the engine keeps the place of each shape of that drawer.
struct Placed {
  float *matrix;
  Layer layer;
};
std::vector<Placed> s_placed;
std::vector<Item> s_texts;
struct Retired {
  void *drawer;
  uint64_t frame;
};
std::deque<Retired> s_retired;
uint64_t s_frame = 0;
alignas(16) uint8_t s_builder[kBuilderSize];

// While this thread runs the debug step for shapes.
thread_local bool t_keepOffset = false;
// The offset the frame's camera has, while this thread runs that step.
thread_local const uint8_t *t_frameOffset = nullptr;
// A drawer is kept this many frames after its last, for the graphics card to finish with it.
constexpr uint64_t kKeepFrames = 8;

uint16_t Half(float aValue) {
  uint32_t bits;
  std::memcpy(&bits, &aValue, sizeof(bits));
  const int exponent = static_cast<int>((bits >> 23) & 0xFF) - 127 + 15;
  if (exponent <= 0) {
    return 0;
  }
  if (exponent >= 31) {
    return 0x7BFF;
  }
  return static_cast<uint16_t>((exponent << 10) | ((bits >> 13) & 0x3FF));
}

uint16_t Linear(uint8_t aValue, float aGain) {
  const float value = static_cast<float>(aValue) / 255.0F;
  return Half(aGain * (value > 0.04045F ? std::pow((value + 0.055F) / 1.055F, 2.4F) : value / 12.92F));
}

void Release(void *aDrawer) {
  if (aDrawer) {
    using Delete_t = void *(*)(void *, uint32_t);
    reinterpret_cast<Delete_t *>(*reinterpret_cast<void **>(aDrawer))[kDrawerDelete](aDrawer, 1);
  }
}

void *NewDrawer() {
  static const uint8_t mask[0x100]{};
  return s_createDrawer(*s_renderer, mask, 16, 16);
}

// RenderSettings as its constructor leaves it, which 2.51 has only inside other functions.
void MakeSettings(uint8_t *aSettings) {
  std::memset(aSettings, 0, kSettingsSize);
  aSettings[kSettingsStencil] = 0xFF;
  std::memset(aSettings + kSettingsColor, 0xFF, 4);
  for (size_t n = 0; n < 4; ++n) {
    const float one = 1;
    std::memcpy(aSettings + kSettingsMatrix + 20 * n, &one, sizeof(one));
  }
  static RED4ext::Memory::DefaultAllocator allocator;
  new (aSettings + kSettingsList) RED4ext::DynArray<void *>(&allocator);
}

// Shapes that are drawn the same way, gathered until there are enough for one draw.
class Batch {
public:
  Batch(void *aDrawer, Layer aLayer, bool aThroughWalls, bool aClear, std::vector<Placed> &aPlaced)
      : m_drawer(aDrawer), m_layer(aLayer), m_throughWalls(aThroughWalls), m_clear(aClear), m_placed(aPlaced) {}

  // Makes room for this many corners.
  uint16_t Room(size_t aCount) {
    if (m_vertices.size() + aCount > kMostVertices) {
      Flush();
    }
    return static_cast<uint16_t>(m_vertices.size());
  }

  void Add(const float *aPoint, const uint16_t *aColor) {
    Vertex vertex{aPoint[0], aPoint[1], aPoint[2], {aColor[0], aColor[1], aColor[2], aColor[3]}};
    m_vertices.push_back(vertex);
  }

  void Index(std::initializer_list<int> aIndices, uint16_t aBase) {
    for (const int index : aIndices) {
      m_indices.push_back(static_cast<uint16_t>(aBase + index));
    }
  }

  void Flush() {
    if (m_indices.empty()) {
      return;
    }
    alignas(16) uint8_t settings[kSettingsSize];
    MakeSettings(settings);
    settings[kSettingsFlags] = static_cast<uint8_t>((m_throughWalls ? 1 : 0) | (m_clear ? 2 : 0));
    Geometry geometry;
    geometry.mode = m_layer == Layer::Hairline || m_layer == Layer::Core ? 0 : 2;
    geometry.vertices = m_vertices.data();
    geometry.vertexCount = static_cast<uint32_t>(m_vertices.size());
    geometry.indices = m_indices.data();
    geometry.indexCount = static_cast<uint32_t>(m_indices.size());
    using Submit_t = void (*)(void *, const void *, const void *);
    reinterpret_cast<Submit_t *>(*reinterpret_cast<void **>(m_drawer))[kDrawerSubmit](m_drawer, settings, &geometry);
    s_settingsDtor(settings);
    auto *newest = *reinterpret_cast<uint8_t ***>(static_cast<uint8_t *>(m_drawer) + kDrawerNewest);
    m_placed.push_back({reinterpret_cast<float *>(*newest + kSettingsMatrix), m_layer});
    m_vertices.clear();
    m_indices.clear();
  }

private:
  void *m_drawer;
  Layer m_layer;
  bool m_throughWalls, m_clear;
  std::vector<Placed> &m_placed;
  std::vector<Vertex> m_vertices;
  std::vector<uint16_t> m_indices;
};

// A line aWidth metres thick from its middle to its edges: a bar with three sides.
// With aEdge only its inside shows, which is what is round a thinner bar within it.
void AddBar(Batch &aBatch, const RED4ext::Vector4 &aFrom, const RED4ext::Vector4 &aTo, float aWidth, const uint16_t *aColor, bool aEdge) {
  float d[3] = {aTo.X - aFrom.X, aTo.Y - aFrom.Y, aTo.Z - aFrom.Z};
  const float length = std::sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]);
  if (length < 1e-4F) {
    return;
  }
  for (float &value : d) {
    value /= length;
  }
  // Two directions square to it and to each other.
  const bool upright = std::fabs(d[2]) > 0.9F;
  float u[3] = {upright ? 0.0F : d[1], upright ? d[2] : -d[0], upright ? -d[1] : 0.0F};
  const float size = std::sqrt(u[0] * u[0] + u[1] * u[1] + u[2] * u[2]);
  for (float &value : u) {
    value /= size;
  }
  const float v[3] = {d[1] * u[2] - d[2] * u[1], d[2] * u[0] - d[0] * u[2], d[0] * u[1] - d[1] * u[0]};
  const uint16_t base = aBatch.Room(6);
  for (const RED4ext::Vector4 *end : {&aFrom, &aTo}) {
    for (int side = 0; side < 3; ++side) {
      const float angle = 2.0943951F * static_cast<float>(side);
      const float a = std::cos(angle) * aWidth, b = std::sin(angle) * aWidth;
      const float point[3] = {end->X + u[0] * a + v[0] * b, end->Y + u[1] * a + v[1] * b, end->Z + u[2] * a + v[2] * b};
      aBatch.Add(point, aColor);
    }
  }
  for (int side = 0; side < 3; ++side) {
    const int next = (side + 1) % 3;
    if (aEdge) {
      aBatch.Index({side, next, side + 3, next, next + 3, side + 3}, base);
    } else {
      aBatch.Index({side, side + 3, next, next, side + 3, next + 3}, base);
    }
  }
}

// Every shape, in a drawer of its own. Null when there is none.
void *Build(const std::vector<Item> &aItems, const std::unordered_map<uint64_t, float> &aXray, std::vector<Placed> &aPlaced) {
  aPlaced.clear();
  void *drawer = nullptr;
  std::map<int, Batch> batches;
  const auto add = [&](const Item &aItem, bool aThroughWalls, float aStrength) {
    if (!drawer) {
      drawer = NewDrawer();
    }
    const bool filled = aItem.shape == Shape::Triangles;
    float alpha = static_cast<float>(aItem.color.Alpha) / 255.0F * aStrength;
    if (filled) {
      alpha = std::fmin(alpha * kFillSolid, 1.0F);
    }
    const float gain = filled ? kFillGain : kLineGain;
    const uint16_t color[4] = {Linear(aItem.color.Red, gain), Linear(aItem.color.Green, gain), Linear(aItem.color.Blue, gain), Half(alpha)};
    const Layer layer = filled ? Layer::Fill : aItem.size > 0 ? Layer::Bar : Layer::Hairline;
    const bool clear = alpha < 0.999F;
    const auto batchOf = [&](Layer aLayer) -> Batch & {
      const int key = static_cast<int>(aLayer) << 2 | (aThroughWalls ? 2 : 0) | (clear ? 1 : 0);
      return batches.try_emplace(key, drawer, aLayer, aThroughWalls, clear, aPlaced).first->second;
    };
    Batch &batch = batchOf(layer);
    const auto addHairline = [&](Batch &aBatch, const RED4ext::Vector4 &aFrom, const RED4ext::Vector4 &aTo) {
      const uint16_t base = aBatch.Room(2);
      aBatch.Add(&aFrom.X, color);
      aBatch.Add(&aTo.X, color);
      aBatch.Index({0, 1}, base);
    };

    if (filled) {
      for (size_t n = 0; n + 2 < aItem.points.size(); n += 3) {
        const uint16_t base = batch.Room(3);
        for (size_t corner = 0; corner < 3; ++corner) {
          batch.Add(&aItem.points[n + corner].X, color);
        }
        // Both ways round, so it shows from either side.
        batch.Index({0, 1, 2, 0, 2, 1}, base);
      }
      return;
    }
    for (size_t n = 0; n + 1 < aItem.points.size(); n += 2) {
      if (aItem.size > 0) {
        const uint16_t black[4] = {0, 0, 0, color[3]};
        AddBar(batch, aItem.points[n], aItem.points[n + 1], aItem.size * kEdge, black, true);
        AddBar(batch, aItem.points[n], aItem.points[n + 1], aItem.size, color, false);
        // Far away a bar is thinner than a pixel and breaks up into dashes. A hairline is a pixel wide at any distance.
        addHairline(batchOf(Layer::Core), aItem.points[n], aItem.points[n + 1]);
      } else {
        addHairline(batch, aItem.points[n], aItem.points[n + 1]);
      }
    }
  };

  for (const Item &item : aItems) {
    if (item.shape == Shape::Text) {
      continue;
    }
    add(item, item.throughWalls, 1.0F);
    const auto xray = aXray.find(item.channel);
    if (!item.throughWalls && xray != aXray.end()) {
      add(item, true, xray->second);
    }
  }
  for (auto &[key, batch] : batches) {
    batch.Flush();
  }
  return drawer;
}

uint8_t *CameraOf(void *aContext) { return *reinterpret_cast<uint8_t **>(static_cast<uint8_t *>(aContext) + kContextCamera); }

uint8_t *&PointerAt(void *aBase, size_t aOffset) {
  return *reinterpret_cast<uint8_t **>(static_cast<uint8_t *>(aBase) + aOffset);
}

// A context to run the step with, in place of the one of the step it is in.
class Copy {
public:
  // For shapes the step is told there is no upscaler, so that it draws at the size and with the depth the
  // scene has before one.
  Copy(void *aContext, int32_t aKind) : m_from(static_cast<uint8_t *>(aContext)) {
    std::memcpy(m_context, aContext, sizeof(m_context));
    uint8_t *camera = CameraOf(aContext);
    if (!camera) {
      return;
    }
    m_camera.resize(kCameraSize / sizeof(Block));
    std::memcpy(m_camera.data(), camera, kCameraSize);
    PointerAt(m_context, kContextCamera) = Camera();
    // The slot is a drawer and its reference count, and the copy holds no reference. Another mod can put a drawer of
    // its own in the slot during the step, which releases what was there: a count left here would be released once
    // too often.
    std::memset(Camera() + kCameraDrawer, 0, 2 * sizeof(void *));
    if (aKind == kShapes) {
      *reinterpret_cast<uint64_t *>(Camera() + kCameraFeatures) &= ~kUpscaled;
    }
  }
  // What the step bound, for the step it is in to let go of.
  ~Copy() {
    std::memcpy(m_from + kContextBound, m_context + kContextBound, kContextSize - kContextBound);
    // A drawer another mod left in the slot came with a reference, which goes with the copy.
    if (!m_camera.empty() && PointerAt(Camera(), kCameraDrawer + sizeof(void *))) {
      uint8_t *drawer = PointerAt(Camera(), kCameraDrawer);
      if (s_dropReference(Camera() + kCameraDrawer)) {
        Release(drawer);
      }
    }
  }
  Copy(const Copy &) = delete;
  Copy &operator=(const Copy &) = delete;

  void *Context() { return m_context; }
  uint8_t *Camera() { return reinterpret_cast<uint8_t *>(m_camera.data()); }

private:
  struct alignas(16) Block {
    uint8_t bytes[16];
  };
  uint8_t *m_from;
  alignas(8) uint8_t m_context[kContextSize];
  std::vector<Block> m_camera;
};

// Hands a drawer's shapes to the frame a copy stands for.
void Collect(void *aDrawer, Copy &aCopy, void *aJobs) {
  PointerAt(aCopy.Camera(), kCameraDrawer) = static_cast<uint8_t *>(aDrawer);
  Node node;
  s_collect(&node, aCopy.Context(), aJobs);
}

uint32_t Stage() {
  static const uint32_t stage = [] {
    uint32_t found = 0;
    // The engine's own name for the stage.
    const TextView name{"renderstage_debugdraw", 21};
    s_registerStage(static_cast<uint8_t *>(*s_renderer) + kStageRegistry, &found, &name, 0);
    return found;
  }();
  return stage;
}

// A list of shapes of a copy's own. Only one is in use at a time.
class OwnList {
public:
  explicit OwnList(Copy &aCopy) {
    static std::vector<uint64_t> memory(kCollectorSize / sizeof(uint64_t));
    m_list = reinterpret_cast<uint8_t *>(memory.data());
    uint8_t *theirs = PointerAt(aCopy.Camera(), kCameraCollector);
    PointerAt(m_list, kCollectorPages) = PointerAt(theirs, kCollectorPages);
    PointerAt(m_list, kCollectorCamera) = PointerAt(theirs, kCollectorCamera);
    m_list[kCollectorList] = theirs[kCollectorList];
    PointerAt(aCopy.Camera(), kCameraCollector) = m_list;
  }
  ~OwnList() {
    for (size_t bucket = 0; bucket < kBuckets; ++bucket) {
      s_clearBucket(m_list + kCollector + (Stage() * kBuckets + bucket) * kBucketSize, PointerAt(m_list, kCollectorPages));
    }
  }
  OwnList(const OwnList &) = delete;
  OwnList &operator=(const OwnList &) = delete;

private:
  uint8_t *m_list;
};

// Takes in what scripts changed, and lets go of what the graphics card is done with.
void Update() {
  ++s_frame;
  while (!s_retired.empty() && s_retired.front().frame + kKeepFrames < s_frame) {
    Release(s_retired.front().drawer);
    s_retired.pop_front();
  }

  std::lock_guard lock(s_lock);
  if (!s_changed) {
    return;
  }
  s_changed = false;
  if (s_drawer) {
    s_retired.push_back({s_drawer, s_frame});
  }
  s_drawer = Build(s_items, s_xray, s_placed);
  s_texts.clear();
  for (const Item &item : s_items) {
    if (item.shape == Shape::Text) {
      s_texts.push_back(item);
    }
  }
}

// Moves what is drawn toward the camera. Shrunk about the camera, it stays where it is on the screen.
void Pull(const uint8_t *aCamera) {
  int32_t at[3];
  std::memcpy(at, aCamera + kCameraPosition, sizeof(at));
  for (const Placed &placed : s_placed) {
    const float pull = kPull[static_cast<size_t>(placed.layer)];
    const float matrix[16] = {1 - pull, 0, 0, 0, 0, 1 - pull, 0, 0, 0, 0, 1 - pull, 0,
                              static_cast<float>(at[0]) * kFixedPoint * pull, static_cast<float>(at[1]) * kFixedPoint * pull,
                              static_cast<float>(at[2]) * kFixedPoint * pull, 1};
    std::memcpy(placed.matrix, matrix, sizeof(matrix));
  }
}

// Shapes are drawn with the flags they were made under, so what is waiting goes out before they change.
void SetBuilderFlags(uint16_t aFlags) {
  uint16_t before;
  std::memcpy(&before, s_builder + kBuilderFlags, sizeof(before));
  if (before != aFlags) {
    s_flush(s_builder);
    std::memcpy(s_builder + kBuilderFlags, &aFlags, sizeof(aFlags));
  }
}

// Text at a place in the world, aX and aY pixels from it.
void AddWorldText(const float *aPlace, int32_t aX, int32_t aY, const TextView *aText, float aScale) {
  std::memcpy(s_builder + kBuilderTextPlace, aPlace, 3 * sizeof(float));
  uint16_t before;
  std::memcpy(&before, s_builder + kBuilderFlags, sizeof(before));
  SetBuilderFlags(static_cast<uint16_t>(before | kTextPlaced));
  s_addFlatText(s_builder, aX, aY, aText, aScale);
  SetBuilderFlags(before);
}

// Collecting text moves its letters to where they are on the screen, so it is made again every frame.
void CollectText(Copy &aCopy, void *aJobs) {
  if (s_texts.empty()) {
    return;
  }
  void *drawer = NewDrawer();
  s_builderCtor(s_builder, drawer, 0xFF, 0);
  for (const Item &item : s_texts) {
    const TextView view{item.text.c_str(), static_cast<uint32_t>(item.text.size())};
    // With a black edge, so it reads on any background.
    const uint32_t black = static_cast<uint32_t>(item.color.Alpha) << 24;
    std::memcpy(s_builder + kBuilderColor, &black, sizeof(black));
    for (const auto &[x, y] : {std::pair{1, 0}, std::pair{-1, 0}, std::pair{0, 1}, std::pair{0, -1}}) {
      AddWorldText(&item.points[0].X, x, y, &view, item.size);
    }
    std::memcpy(s_builder + kBuilderColor, &item.color, sizeof(uint32_t));
    AddWorldText(&item.points[0].X, 0, 0, &view, item.size);
  }
  s_builderDtor(s_builder);
  Collect(drawer, aCopy, aJobs);
  s_retired.push_back({drawer, s_frame});
}

// The first instructions of the two steps in each game, which hold no addresses, so a copy of them runs anywhere.
using Start = std::span<const uint8_t>;
constexpr uint8_t kFragments25[] = {0x48, 0x8B, 0xC4, 0x48, 0x89, 0x58, 0x10, 0x48, 0x89, 0x48, 0x08,
                                             0x55, 0x56, 0x57, 0x41, 0x54, 0x41, 0x55, 0x41, 0x56, 0x41, 0x57};
constexpr uint8_t kFragments251[] = {0x48, 0x89, 0x4C, 0x24, 0x08, 0x55, 0x53, 0x41, 0x55, 0x41, 0x56, 0x48, 0x8D,
                                     0xAC, 0x24, 0xC8, 0xF5, 0xFF, 0xFF, 0x48, 0x81, 0xEC, 0x38, 0x0B, 0x00, 0x00};
constexpr uint8_t kCollect25[] = {0x48, 0x89, 0x5C, 0x24, 0x08, 0x48, 0x89, 0x74, 0x24, 0x18, 0x55,
                                  0x57, 0x41, 0x56, 0x48, 0x8D, 0xAC, 0x24, 0xD0, 0xFC, 0xFF, 0xFF};
constexpr uint8_t kCollect251[] = {0x40, 0x55, 0x53, 0x56, 0x48, 0x8D, 0xAC, 0x24, 0xD0, 0xFC,
                                   0xFF, 0xFF, 0x48, 0x81, 0xEC, 0x30, 0x04, 0x00, 0x00};

// Whether the game's exe, as it is on disk, has these bytes at an address. In memory another mod can have changed them.
bool OnDisk(const uint8_t *aAddress, Start aBytes) {
  const auto *base = reinterpret_cast<const uint8_t *>(GetModuleHandleW(nullptr));
  const auto *headers = reinterpret_cast<const IMAGE_NT_HEADERS64 *>(base + reinterpret_cast<const IMAGE_DOS_HEADER *>(base)->e_lfanew);
  const auto rva = static_cast<uint32_t>(aAddress - base);
  const IMAGE_SECTION_HEADER *section = IMAGE_FIRST_SECTION(headers);
  for (int n = 0; n < headers->FileHeader.NumberOfSections; ++n, ++section) {
    if (rva < section->VirtualAddress || rva + aBytes.size() > section->VirtualAddress + section->SizeOfRawData) {
      continue;
    }
    wchar_t path[MAX_PATH]{};
    GetModuleFileNameW(nullptr, path, MAX_PATH);
    std::ifstream exe(path, std::ios::binary);
    std::vector<uint8_t> found(aBytes.size());
    exe.seekg(section->PointerToRawData + (rva - section->VirtualAddress));
    exe.read(reinterpret_cast<char *>(found.data()), static_cast<std::streamsize>(found.size()));
    return exe && !std::memcmp(found.data(), aBytes.data(), found.size());
  }
  return false;
}

// A way into one of the engine's functions that no mod's hook on it is on: its first instructions, then a jump to the
// rest. A hook replaces only those first ones. So what other mods do when the step runs stays out of the runs made
// here. The function itself when the game's build has another start.
Execute_t Unhooked(Execute_t aFunction, std::initializer_list<Start> aStarts) {
  auto *address = reinterpret_cast<uint8_t *>(aFunction);
  const auto *known = std::ranges::find_if(aStarts, [&](Start aStart) { return address && OnDisk(address, aStart); });
  if (known == aStarts.end()) {
    s_sdk->logger->Warn(s_handle, "a render step does not start as known, so other mods' hooks run inside it");
    return aFunction;
  }
  const size_t size = known->size();
  constexpr uint8_t kJump[] = {0xFF, 0x25, 0, 0, 0, 0}; // to the address that follows
  const uint8_t *rest = address + size;
  auto *code = static_cast<uint8_t *>(VirtualAlloc(nullptr, size + sizeof(kJump) + sizeof(rest), MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE));
  if (!code) {
    return aFunction;
  }
  std::memcpy(code, known->data(), size);
  std::memcpy(code + size, kJump, sizeof(kJump));
  std::memcpy(code + size + sizeof(kJump), &rest, sizeof(rest));
  DWORD before;
  VirtualProtect(code, size, PAGE_EXECUTE_READ, &before);
  FlushInstructionCache(GetCurrentProcess(), code, size + sizeof(kJump) + sizeof(rest));
  return reinterpret_cast<Execute_t>(code);
}

bool Draws(const void *aContext) { return (static_cast<const uint8_t *>(aContext)[kContextFlags] & kDraws) != 0; }

// Runs the engine's debug step inside another step. For shapes the camera keeps its offset for the frame,
// which the upscaler expects.
void RunStep(int32_t aKind, Copy &aCopy, void *aJobs) {
  Node node;
  node.kind = aKind;
  t_keepOffset = aKind == kShapes;
  t_frameOffset = t_keepOffset ? aCopy.Camera() + kCameraView + kViewOffset : nullptr;
  s_fragments(&node, aCopy.Context(), aJobs);
  t_keepOffset = false;
  t_frameOffset = nullptr;
}

void OnSubpixelOffset(void *aCamera, float aX, float aY, uint32_t aWidth, uint32_t aHeight, uint32_t aPhase) {
  if (!t_keepOffset) {
    s_subpixelOffset(aCamera, aX, aY, aWidth, aHeight, aPhase);
  }
}

// Game 2.51 takes the offset off the step's own copy of the camera without a call to SetSubpixelOffset, so it is put back
// before the matrices are made from it.
void OnCalculateMatrices(void *aCamera) {
  if (t_frameOffset) {
    struct {
      float x = 0, y = 0;
      uint32_t width = 1, height = 1, phase = 0;
    } none;
    static_assert(sizeof(none) == kViewOffsetSize);
    uint8_t *offset = static_cast<uint8_t *>(aCamera) + kViewOffset;
    if (!std::memcmp(offset, &none, sizeof(none))) {
      std::memcpy(offset, t_frameOffset, kViewOffsetSize);
    }
  }
  s_calculateMatrices(aCamera);
}

// Whether a frame's first run ran the debug step, so that its second does too.
class Plan {
public:
  void Set(const void *aContext, int32_t aKind, bool aRuns) {
    std::lock_guard lock(m_lock);
    m_runs[KeyOf(aContext, aKind)] = aRuns;
  }

  bool Get(const void *aContext, int32_t aKind) {
    std::lock_guard lock(m_lock);
    const auto found = m_runs.find(KeyOf(aContext, aKind));
    return found != m_runs.end() && found->second;
  }

private:
  // The frame's own list of requests, which both its runs share, and which step of which view it is.
  using Key = std::tuple<const void *, uint8_t, uint8_t, int32_t>;
  static Key KeyOf(const void *aContext, int32_t aKind) {
    const auto *context = static_cast<const uint8_t *>(aContext);
    const void *const *flow = *reinterpret_cast<const void *const *const *>(context + kContextFlow);
    return {*flow, context[kContextView], context[kContextGroup], aKind};
  }

  std::mutex m_lock;
  std::map<Key, bool> m_runs;
};
Plan s_plan;

// Runs the debug step where both runs of the frame do. aWanted is asked in the first.
void RunPlanned(int32_t aKind, void *aContext, void *aJobs, bool aWanted) {
  const bool draws = Draws(aContext);
  if (!draws) {
    s_plan.Set(aContext, aKind, aWanted);
  } else {
    aWanted = s_plan.Get(aContext, aKind);
  }
  if (!aWanted) {
    return;
  }
  Copy copy(aContext, aKind);
  if (!draws) {
    RunStep(aKind, copy, aJobs);
    return;
  }
  std::lock_guard frame(s_frameLock);
  OwnList list(copy);
  if (aKind == kText) {
    CollectText(copy, aJobs);
  } else {
    Update();
    if (s_drawer) {
      Pull(copy.Camera());
      Collect(s_drawer, copy, aJobs);
    }
  }
  RunStep(aKind, copy, aJobs);
}

void OnUpscale(void *aNode, void *aContext, void *aJobs) {
  RunPlanned(kShapes, aContext, aJobs, s_wanted);
  s_upscale(aNode, aContext, aJobs);
}

void OnGlyph(void *aNode, void *aContext, void *aJobs) {
  RunPlanned(kText, aContext, aJobs, s_wanted && s_hasText);
  s_glyph(aNode, aContext, aJobs);
}

// Called with s_lock held.
void Changed() {
  s_changed = true;
  bool text = false;
  for (const Item &item : s_items) {
    text = text || item.shape == Shape::Text;
  }
  s_hasText = text;
  s_wanted = !s_items.empty();
}

void Push(Item &&aItem) {
  std::lock_guard lock(s_lock);
  s_items.push_back(std::move(aItem));
  Changed();
}

void PushPoints(RED4ext::CStackFrame *aFrame, Shape aShape, uint32_t aEach) {
  RED4ext::DynArray<RED4ext::Vector4> points;
  RED4ext::Color color{};
  float seconds = 0, width = 0;
  bool throughWalls = false;
  RED4ext::CName channel;
  RED4ext::GetParameter(aFrame, &points);
  RED4ext::GetParameter(aFrame, &color);
  RED4ext::GetParameter(aFrame, &seconds);
  RED4ext::GetParameter(aFrame, &throughWalls);
  RED4ext::GetParameter(aFrame, &channel);
  RED4ext::GetParameter(aFrame, &width);
  aFrame->code++;
  if (points.Size() < aEach) {
    return;
  }
  Item item{channel.hash, aShape, {}, color, throughWalls, aShape == Shape::Lines ? width : 0.0F, {}};
  for (uint32_t n = 0; n < points.Size() / aEach * aEach; ++n) {
    item.points.push_back(points[n]);
  }
  Push(std::move(item));
}

// native func WBNavDraw_Lines(points: array<Vector4>, color: Color, seconds: Float, overlay: Bool, channel: CName, width: Float)
// Pairs of ends. The seconds are not used: shapes stay until their channel is cleared.
void Native_Lines(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, void *, const RED4ext::rtti::IType *) { PushPoints(aFrame, Shape::Lines, 2); }

// native func WBNavDraw_Triangles(points: array<Vector4>, color: Color, seconds: Float, overlay: Bool, channel: CName, width: Float)
void Native_Triangles(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, void *, const RED4ext::rtti::IType *) {
  PushPoints(aFrame, Shape::Triangles, 3);
}

// native func WBNavDraw_Text(position: Vector4, text: String, color: Color, seconds: Float, channel: CName, scale: Float)
void Native_Text(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, void *, const RED4ext::rtti::IType *) {
  RED4ext::Vector4 position{};
  RED4ext::CString text;
  RED4ext::Color color{};
  float seconds = 0, scale = 1;
  RED4ext::CName channel;
  RED4ext::GetParameter(aFrame, &position);
  RED4ext::GetParameter(aFrame, &text);
  RED4ext::GetParameter(aFrame, &color);
  RED4ext::GetParameter(aFrame, &seconds);
  RED4ext::GetParameter(aFrame, &channel);
  RED4ext::GetParameter(aFrame, &scale);
  aFrame->code++;
  Push({channel.hash, Shape::Text, {position}, color, false, scale, text.c_str()});
}

// native func WBNavDraw_SetXRay(channel: CName, strength: Float): how strongly what is behind walls shows.
void Native_SetXRay(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, void *, const RED4ext::rtti::IType *) {
  RED4ext::CName channel;
  float strength = 0;
  RED4ext::GetParameter(aFrame, &channel);
  RED4ext::GetParameter(aFrame, &strength);
  aFrame->code++;
  std::lock_guard lock(s_lock);
  if (strength > 0) {
    s_xray[channel.hash] = std::fmin(strength, 1.0F);
  } else {
    s_xray.erase(channel.hash);
  }
  Changed();
}

// native func WBNavDraw_Clear(channel: CName)
void Native_Clear(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, void *, const RED4ext::rtti::IType *) {
  RED4ext::CName channel;
  RED4ext::GetParameter(aFrame, &channel);
  aFrame->code++;
  std::lock_guard lock(s_lock);
  std::erase_if(s_items, [&](const Item &aItem) { return aItem.channel == channel.hash; });
  Changed();
}

// native func WBNavDraw_Status() -> String
void Native_Status(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  aFrame->code++;
  if (!aOut) {
    return;
  }
  size_t items, drawers;
  {
    std::lock_guard lock(s_lock);
    items = s_items.size();
  }
  {
    std::lock_guard frame(s_frameLock);
    drawers = s_retired.size() + (s_drawer ? 1 : 0);
  }
  *aOut = RED4ext::CString(("items " + std::to_string(items) + ", frames " + std::to_string(s_frame) + ", drawers " + std::to_string(drawers)).c_str());
}

} // namespace

bool Load(const RED4ext::v1::Sdk *aSdk, RED4ext::v1::PluginHandle aHandle) {
  s_sdk = aSdk;
  s_handle = aHandle;
  const auto find = [](uint32_t aHash) { return RED4ext::UniversalRelocBase::Resolve(aHash); };
  s_fragments = reinterpret_cast<Execute_t>(find(kFragmentsExecute));
  s_collect = reinterpret_cast<Execute_t>(find(kCollectExecute));
  s_registerStage = reinterpret_cast<RegisterStage_t>(find(kRegisterStage));
  s_clearBucket = reinterpret_cast<ClearBucket_t>(find(kClearBucket));
  s_renderer = reinterpret_cast<void **>(find(kRenderer));
  s_dropReference = reinterpret_cast<bool (*)(void *)>(find(kDropReference));
  s_createDrawer = reinterpret_cast<CreateDrawer_t>(find(kCreateDrawer));
  s_settingsDtor = reinterpret_cast<Settings_t>(find(kSettingsDtor));
  s_builderCtor = reinterpret_cast<BuilderCtor_t>(find(kBuilderCtor));
  s_builderDtor = reinterpret_cast<BuilderDtor_t>(find(kBuilderDtor));
  s_addFlatText = reinterpret_cast<AddFlatText_t>(find(kAddFlatText));
  s_flush = reinterpret_cast<Flush_t>(find(kFlush));
  if (!s_fragments || !s_collect || !s_registerStage || !s_clearBucket || !s_renderer ||
      !s_dropReference || !s_createDrawer || !s_settingsDtor || !s_builderCtor || !s_builderDtor || !s_addFlatText || !s_flush) {
    aSdk->logger->Warn(aHandle, "a drawing address is missing, so shapes are drawn flat on the screen");
    return false;
  }

  struct Hook {
    uint32_t hash;
    void *detour;
    void **original;
  };
  const Hook hooks[] = {{kUpscaleExecute, reinterpret_cast<void *>(&OnUpscale), reinterpret_cast<void **>(&s_upscale)},
                        {kSubpixelOffset, reinterpret_cast<void *>(&OnSubpixelOffset), reinterpret_cast<void **>(&s_subpixelOffset)},
                        {kCalculateMatrices, reinterpret_cast<void *>(&OnCalculateMatrices), reinterpret_cast<void **>(&s_calculateMatrices)},
                        {kGlyphExecute, reinterpret_cast<void *>(&OnGlyph), reinterpret_cast<void **>(&s_glyph)}};
  constexpr size_t kHooks = sizeof(hooks) / sizeof(hooks[0]);
  s_fragments = Unhooked(s_fragments, {kFragments25, kFragments251});
  s_collect = Unhooked(s_collect, {kCollect25, kCollect251});
  uintptr_t done[kHooks]{};
  for (size_t n = 0; n < kHooks; ++n) {
    const uintptr_t address = find(hooks[n].hash);
    if (!address || !aSdk->hooking->Attach(aHandle, reinterpret_cast<void *>(address), hooks[n].detour, hooks[n].original)) {
      aSdk->logger->Warn(aHandle, "a drawing step could not be hooked, so shapes are drawn flat on the screen");
      for (size_t k = 0; k < n; ++k) {
        aSdk->hooking->Detach(aHandle, reinterpret_cast<void *>(done[k]));
      }
      return false;
    }
    done[n] = address;
  }
  return true;
}

void RegisterNatives() {
  using F = RED4ext::NativeFunction<void *>;
  const auto add = [](const char *aName, void *aFunc, std::initializer_list<std::pair<const char *, const char *>> aParams,
                      const char *aReturn = nullptr) {
    auto function = RED4ext::CGlobalFunction::Create(aName, aName, reinterpret_cast<F>(aFunc));
    for (const auto &[type, name] : aParams) {
      function->AddParam(type, name);
    }
    if (aReturn) {
      function->SetReturnType(aReturn);
    }
    RED4ext::CRTTISystem::Get()->RegisterFunction(function);
  };
  for (const auto &[name, func] : {std::pair{"WBNavDraw_Lines", &Native_Lines}, std::pair{"WBNavDraw_Triangles", &Native_Triangles}}) {
    add(name, reinterpret_cast<void *>(func),
        {{"array:Vector4", "points"}, {"Color", "color"}, {"Float", "seconds"}, {"Bool", "overlay"}, {"CName", "channel"}, {"Float", "width"}});
  }
  add("WBNavDraw_Text", reinterpret_cast<void *>(&Native_Text),
      {{"Vector4", "position"}, {"String", "text"}, {"Color", "color"}, {"Float", "seconds"}, {"CName", "channel"}, {"Float", "scale"}});
  add("WBNavDraw_SetXRay", reinterpret_cast<void *>(&Native_SetXRay), {{"CName", "channel"}, {"Float", "strength"}});
  add("WBNavDraw_Clear", reinterpret_cast<void *>(&Native_Clear), {{"CName", "channel"}});
  add("WBNavDraw_Status", reinterpret_cast<void *>(&Native_Status), {}, "String");
}

} // namespace Draw
