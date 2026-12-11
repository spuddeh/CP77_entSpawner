// Draws lines, filled shapes and labels in the world with the game's own renderer.
//
// The engine can draw debug shapes, but its gameplay frame never runs the step that does,
// CRenderNode_RenderDebugFragments. That step claims the buffers it needs when it is run, so it can be
// run inside another step: kind 0 (shapes) inside ApplyFXAA, kind 1 (text) inside
// UpdateGlyphCacheTexture.
//
// Every step runs twice a frame, first to claim its buffers and then to draw. The engine answers the
// second run's requests with the first run's, in order, so a frame has to do the same in both: one
// request more or fewer crashes the game.
//
// The shapes other mods want drawn are set aside while ours are, and put back, so it makes no
// difference which of them are installed.
#include "Draw.hpp"

#include <RED4ext/Scripting/Natives/Generated/Color.hpp>
#include <RED4ext/Scripting/Natives/Vector4.hpp>

#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <deque>
#include <map>
#include <mutex>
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
constexpr uint32_t kFxaaExecute = 4154727883;      // CRenderNode_ApplyFXAA::Execute
constexpr uint32_t kGlyphExecute = 110896081;      // CRenderNode_UpdateGlyphCacheTexture::Execute
constexpr uint32_t kCreateDrawer = 3379896304;     // makes a drawer, which holds shapes to draw
constexpr uint32_t kSettingsCtor = 1721503656;     // how a drawer's shape looks
constexpr uint32_t kSettingsDtor = 1724256169;
constexpr uint32_t kBuilderCtor = 4016837104; // rend::FragmentBuilder
constexpr uint32_t kBuilderDtor = 3134196510;
constexpr uint32_t kAddWorldText = 705305384;
constexpr uint32_t kRegisterStage = 3460832650; // CRenderStageRegistry::RegisterStageId
constexpr uint32_t kClearStage = 4193065760;    // RenderStageCollector::Clear(RenderStageId, SRenderStageCluster)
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
using AddWorldText_t = void (*)(void *aBuilder, const float *aPosition, int32_t aX, int32_t aY, const TextView *aText,
                                float aScale);

using RegisterStage_t = uint32_t *(*)(void *aRegistry, uint32_t *aOut, const TextView *aName, uint32_t aUnused);
using ClearStage_t = void (*)(void *aCollector, uint32_t aStage, uint8_t aBucket);

// Hooked: each calls the engine's own.
Execute_t s_fxaa = nullptr, s_glyph = nullptr, s_collect = nullptr;
Execute_t s_fragments = nullptr;
RegisterStage_t s_registerStage = nullptr;
ClearStage_t s_clearStage = nullptr;
void **s_renderer = nullptr;
CreateDrawer_t s_createDrawer = nullptr;
Settings_t s_settingsCtor = nullptr, s_settingsDtor = nullptr;
BuilderCtor_t s_builderCtor = nullptr;
BuilderDtor_t s_builderDtor = nullptr;
AddWorldText_t s_addWorldText = nullptr;

// SRenderNodeImplContext: the camera's data, and whether this run draws (bit 1) or claims buffers.
constexpr size_t kContextCamera = 0x18, kContextFlags = 0x30, kContextFlow = 0x08, kContextView = 0x34, kContextGroup = 0x38;
constexpr uint8_t kDraws = 2;
// Camera data: the drawer CollectDebug reads, and what collects shapes for the frame.
constexpr size_t kCameraDrawer = 0x24D0, kCameraCollector = 0x2C40, kCollector = 0x40;
// RenderStageCollector: a stage's buckets, and the size of one. GRender: its register of stages.
constexpr size_t kBuckets = 10, kBucketSize = 0x1C0, kStageRegistry = 0x120;
// rend::FragmentBuilder: its size and its color.
constexpr size_t kBuilderSize = 0x40550, kBuilderColor = 0x4E4;
constexpr size_t kSettingsSize = 0x80, kSettingsFlags = 0x11;
// A drawer's virtual functions.
constexpr size_t kDrawerDelete = 0, kDrawerSubmit = 2;

// A step of the render graph as RenderDebugFragments and CollectDebug read it.
struct Node {
  uint8_t unused[0x18]{};
  int32_t kind = 0;
  int32_t feature = 0;
};

struct Vertex {
  float x, y, z;
  uint16_t color[4]; // linear half floats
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
std::vector<Item> s_texts;
struct Retired {
  void *drawer;
  uint64_t frame;
};
std::deque<Retired> s_retired;
uint64_t s_frame = 0;
alignas(16) uint8_t s_builder[kBuilderSize];

thread_local bool t_ours = false;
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

uint16_t Linear(uint8_t aValue) {
  const float value = static_cast<float>(aValue) / 255.0F;
  return Half(value > 0.04045F ? std::pow((value + 0.055F) / 1.055F, 2.4F) : value / 12.92F);
}

void Release(void *aDrawer) {
  if (aDrawer) {
    using Delete_t = void *(*)(void *, uint32_t);
    reinterpret_cast<Delete_t *>(*reinterpret_cast<void **>(aDrawer))[kDrawerDelete](aDrawer, 1);
  }
}

void *NewDrawer() {
  static const uint8_t mask[0x100]{};
  return s_createDrawer(nullptr, mask, 16, 16);
}

// Shapes that are drawn the same way, gathered until there are enough for one draw.
class Batch {
public:
  Batch(void *aDrawer, bool aTriangles, bool aThroughWalls, bool aClear)
      : m_drawer(aDrawer), m_triangles(aTriangles), m_throughWalls(aThroughWalls), m_clear(aClear) {}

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
    alignas(16) uint8_t settings[kSettingsSize]{};
    s_settingsCtor(settings);
    settings[kSettingsFlags] = static_cast<uint8_t>((m_throughWalls ? 1 : 0) | (m_clear ? 2 : 0));
    Geometry geometry;
    geometry.mode = m_triangles ? 2 : 0;
    geometry.vertices = m_vertices.data();
    geometry.vertexCount = static_cast<uint32_t>(m_vertices.size());
    geometry.indices = m_indices.data();
    geometry.indexCount = static_cast<uint32_t>(m_indices.size());
    using Submit_t = void (*)(void *, const void *, const void *);
    reinterpret_cast<Submit_t *>(*reinterpret_cast<void **>(m_drawer))[kDrawerSubmit](m_drawer, settings, &geometry);
    s_settingsDtor(settings);
    m_vertices.clear();
    m_indices.clear();
  }

private:
  void *m_drawer;
  bool m_triangles, m_throughWalls, m_clear;
  std::vector<Vertex> m_vertices;
  std::vector<uint16_t> m_indices;
};

// A line aWidth metres thick from its middle to its edges: a bar with three sides.
void AddBar(Batch &aBatch, const RED4ext::Vector4 &aFrom, const RED4ext::Vector4 &aTo, float aWidth, const uint16_t *aColor) {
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
    aBatch.Index({side, next, side + 3, next, next + 3, side + 3, side, side + 3, next, next, side + 3, next + 3}, base);
  }
}

// Every shape, in a drawer of its own. Null when there is none.
void *Build(const std::vector<Item> &aItems, const std::unordered_map<uint64_t, float> &aXray) {
  void *drawer = nullptr;
  std::map<int, Batch> batches;
  const auto add = [&](const Item &aItem, bool aThroughWalls, float aStrength) {
    if (!drawer) {
      drawer = NewDrawer();
    }
    const float alpha = static_cast<float>(aItem.color.Alpha) / 255.0F * aStrength;
    const uint16_t color[4] = {Linear(aItem.color.Red), Linear(aItem.color.Green), Linear(aItem.color.Blue), Half(alpha)};
    const bool triangles = aItem.shape == Shape::Triangles || aItem.size > 0;
    const bool clear = alpha < 0.999F;
    const int key = (triangles ? 1 : 0) | (aThroughWalls ? 2 : 0) | (clear ? 4 : 0);
    Batch &batch = batches.try_emplace(key, drawer, triangles, aThroughWalls, clear).first->second;

    if (aItem.shape == Shape::Triangles) {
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
        AddBar(batch, aItem.points[n], aItem.points[n + 1], aItem.size, color);
      } else {
        const uint16_t base = batch.Room(2);
        batch.Add(&aItem.points[n].X, color);
        batch.Add(&aItem.points[n + 1].X, color);
        batch.Index({0, 1}, base);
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

// Hands a drawer's shapes to the frame. The camera's own drawer is put straight back.
void Collect(void *aDrawer, void *aContext, void *aJobs) {
  auto *slot = reinterpret_cast<void **>(CameraOf(aContext) + kCameraDrawer);
  void *was = *slot;
  *slot = aDrawer;
  Node node;
  s_collect(&node, aContext, aJobs);
  *slot = was;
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

// While this lives, only what is collected is in the debug stage. What was there is put back after.
class Alone {
public:
  explicit Alone(void *aContext)
      : m_collector(*reinterpret_cast<uint8_t **>(CameraOf(aContext) + kCameraCollector) + kCollector), m_stage(Stage()),
        m_buckets(m_collector + kBucketSize * kBuckets * m_stage) {
    std::memcpy(m_was, m_buckets, sizeof(m_was));
    std::memset(m_buckets, 0, sizeof(m_was));
  }
  ~Alone() {
    for (size_t bucket = 0; bucket < kBuckets; ++bucket) {
      s_clearStage(m_collector, m_stage, static_cast<uint8_t>(bucket));
    }
    std::memcpy(m_buckets, m_was, sizeof(m_was));
  }
  Alone(const Alone &) = delete;
  Alone &operator=(const Alone &) = delete;

private:
  uint8_t *m_collector;
  uint32_t m_stage;
  uint8_t *m_buckets;
  uint8_t m_was[kBucketSize * kBuckets];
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
  s_drawer = Build(s_items, s_xray);
  s_texts.clear();
  for (const Item &item : s_items) {
    if (item.shape == Shape::Text) {
      s_texts.push_back(item);
    }
  }
}

// Collecting text moves its letters to where they are on the screen, so it is made again every frame.
void CollectText(void *aContext, void *aJobs) {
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
      s_addWorldText(s_builder, &item.points[0].X, x, y, &view, item.size);
    }
    std::memcpy(s_builder + kBuilderColor, &item.color, sizeof(uint32_t));
    s_addWorldText(s_builder, &item.points[0].X, 0, 0, &view, item.size);
  }
  s_builderDtor(s_builder);
  Collect(drawer, aContext, aJobs);
  s_retired.push_back({drawer, s_frame});
}

bool Draws(const void *aContext) { return (static_cast<const uint8_t *>(aContext)[kContextFlags] & kDraws) != 0; }

// Runs the engine's debug step inside another step.
void RunStep(int32_t aKind, void *aContext, void *aJobs) {
  Node node;
  node.kind = aKind;
  t_ours = true;
  s_fragments(&node, aContext, aJobs);
  t_ours = false;
}

// Other mods that draw collect their shapes in the debug step. In a run of ours they wait for their own.
void OnCollect(void *aNode, void *aContext, void *aJobs) {
  if (!t_ours) {
    s_collect(aNode, aContext, aJobs);
  }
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
  if (!Draws(aContext)) {
    s_plan.Set(aContext, aKind, aWanted);
    if (aWanted) {
      RunStep(aKind, aContext, aJobs);
    }
    return;
  }
  if (!s_plan.Get(aContext, aKind)) {
    return;
  }
  std::lock_guard frame(s_frameLock);
  Alone alone(aContext);
  if (aKind == 0) {
    Update();
    if (s_drawer) {
      Collect(s_drawer, aContext, aJobs);
    }
  } else {
    CollectText(aContext, aJobs);
  }
  RunStep(aKind, aContext, aJobs);
}

void OnFxaa(void *aNode, void *aContext, void *aJobs) {
  s_fxaa(aNode, aContext, aJobs);
  RunPlanned(0, aContext, aJobs, s_wanted);
}

void OnGlyph(void *aNode, void *aContext, void *aJobs) {
  RunPlanned(1, aContext, aJobs, s_wanted && s_hasText);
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
void Native_Lines(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, void *, int64_t) { PushPoints(aFrame, Shape::Lines, 2); }

// native func WBNavDraw_Triangles(points: array<Vector4>, color: Color, seconds: Float, overlay: Bool, channel: CName, width: Float)
void Native_Triangles(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, void *, int64_t) {
  PushPoints(aFrame, Shape::Triangles, 3);
}

// native func WBNavDraw_Text(position: Vector4, text: String, color: Color, seconds: Float, channel: CName, scale: Float)
void Native_Text(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, void *, int64_t) {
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
void Native_SetXRay(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, void *, int64_t) {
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
void Native_Clear(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, void *, int64_t) {
  RED4ext::CName channel;
  RED4ext::GetParameter(aFrame, &channel);
  aFrame->code++;
  std::lock_guard lock(s_lock);
  std::erase_if(s_items, [&](const Item &aItem) { return aItem.channel == channel.hash; });
  Changed();
}

// native func WBNavDraw_Status() -> String
void Native_Status(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, int64_t) {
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
  s_registerStage = reinterpret_cast<RegisterStage_t>(find(kRegisterStage));
  s_clearStage = reinterpret_cast<ClearStage_t>(find(kClearStage));
  s_renderer = reinterpret_cast<void **>(find(kRenderer));
  s_createDrawer = reinterpret_cast<CreateDrawer_t>(find(kCreateDrawer));
  s_settingsCtor = reinterpret_cast<Settings_t>(find(kSettingsCtor));
  s_settingsDtor = reinterpret_cast<Settings_t>(find(kSettingsDtor));
  s_builderCtor = reinterpret_cast<BuilderCtor_t>(find(kBuilderCtor));
  s_builderDtor = reinterpret_cast<BuilderDtor_t>(find(kBuilderDtor));
  s_addWorldText = reinterpret_cast<AddWorldText_t>(find(kAddWorldText));
  if (!s_fragments || !s_registerStage || !s_clearStage || !s_renderer || !s_createDrawer || !s_settingsCtor || !s_settingsDtor || !s_builderCtor || !s_builderDtor || !s_addWorldText) {
    aSdk->logger->Warn(aHandle, "a drawing address is missing, so shapes are drawn flat on the screen");
    return false;
  }

  struct Hook {
    uint32_t hash;
    void *detour;
    void **original;
  };
  const Hook hooks[] = {{kCollectExecute, reinterpret_cast<void *>(&OnCollect), reinterpret_cast<void **>(&s_collect)},
                        {kFxaaExecute, reinterpret_cast<void *>(&OnFxaa), reinterpret_cast<void **>(&s_fxaa)},
                        {kGlyphExecute, reinterpret_cast<void *>(&OnGlyph), reinterpret_cast<void **>(&s_glyph)}};
  uintptr_t done[3]{};
  for (size_t n = 0; n < 3; ++n) {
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
  using F = RED4ext::ScriptingFunction_t<void *>;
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
