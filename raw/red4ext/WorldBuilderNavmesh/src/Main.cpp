// RED4ext plugin entry. Registers the global natives the CET mod calls
// (Game.WBNavStatus() and the rest).
#include <RED4ext/RED4ext.hpp>

#include "Engine.hpp"
#include "LiveTiles.hpp"
#include "View.hpp"
#include "tile/Tile.hpp"

#include <cmath>
#include <cstddef>
#include <new>
#include <string>
#include <utility>
#include <vector>

namespace {

RED4ext::v1::PluginHandle g_handle = nullptr;
const RED4ext::v1::Sdk *g_sdk = nullptr;

// The navmesh grid: square cells this wide, cell index = floor(position / width).
constexpr float kTileSize = 32.4F;

void Log(const std::string &aText) {
  if (g_sdk && g_handle) {
    g_sdk->logger->Info(g_handle, aText.c_str());
  }
}

void Return(RED4ext::CString *aOut, const std::string &aText) {
  Log(aText);
  if (aOut) {
    *aOut = RED4ext::CString(aText.c_str());
  }
}

// A flat square of two triangles centred on aCenter, in one cell, with an optional off-mesh
// connection from its centre to aLinkTo. Returns false when the square or the link end leaves the cell.
bool BuildSlab(const RED4ext::Vector4 &aCenter, float aHalf, bool aLink, const RED4ext::Vector4 &aLinkTo, bool aTwoWay,
               navtile::Tile &aOut, std::string &aError) {
  const int32_t tx = static_cast<int32_t>(std::floor(aCenter.X / kTileSize));
  const int32_t ty = static_cast<int32_t>(std::floor(aCenter.Y / kTileSize));
  const float cellX = static_cast<float>(tx) * kTileSize, cellY = static_cast<float>(ty) * kTileSize;
  const auto inCell = [&](float aX, float aY) {
    return aX > cellX && aX < cellX + kTileSize && aY > cellY && aY < cellY + kTileSize;
  };
  const float x0 = aCenter.X - aHalf, x1 = aCenter.X + aHalf, y0 = aCenter.Y - aHalf, y1 = aCenter.Y + aHalf;
  if (!(aHalf > 0.0F) || !inCell(x0, y0) || !inCell(x1, y1)) {
    aError = "the square crosses a cell border";
    return false;
  }
  if (aLink && !inCell(aLinkTo.X, aLinkTo.Y)) {
    aError = "the link end is in another cell";
    return false;
  }

  navtile::Header &h = aOut.header;
  h.magic = navtile::kMagic;
  h.version = navtile::kVersion;
  h.x = tx;
  h.y = ty;
  h.walkableHeight = 1.8F;
  h.walkableRadius = 0.3F;
  h.walkableClimb = 0.6F;
  const float low = aLink ? std::min(aCenter.Z, aLinkTo.Z) : aCenter.Z;
  const float high = aLink ? std::max(aCenter.Z, aLinkTo.Z) : aCenter.Z;
  h.bmin[0] = cellX;
  h.bmin[1] = low - 2.0F;
  h.bmin[2] = cellY;
  h.bmax[0] = cellX + kTileSize;
  h.bmax[1] = high + 2.0F;
  h.bmax[2] = cellY + kTileSize;
  h.bvQuantFactor = 10.0F;

  // Stored as x, up, y. Triangles wind clockwise seen from above, as the game's do.
  aOut.verts = {{x0, aCenter.Z, y0}, {x1, aCenter.Z, y0}, {x1, aCenter.Z, y1}, {x0, aCenter.Z, y1}};
  constexpr uint16_t kWalkable = 3;
  constexpr uint8_t kAreaRegular = 3;
  navtile::Poly a{}, b{};
  a.verts[0] = 0, a.verts[1] = 2, a.verts[2] = 1;
  a.neis[0] = 2; // the diagonal, shared with the second triangle (index + 1)
  b.verts[0] = 0, b.verts[1] = 3, b.verts[2] = 2;
  b.neis[2] = 1;
  a.flags = b.flags = kWalkable;
  a.vertCount = b.vertCount = 3;
  a.areaAndType = b.areaAndType = kAreaRegular;
  aOut.polys = {a, b};

  if (aLink) {
    aOut.verts.push_back({aCenter.X, aCenter.Z, aCenter.Y});
    aOut.verts.push_back({aLinkTo.X, aLinkTo.Z, aLinkTo.Y});
    navtile::Poly link{};
    link.verts[0] = 4, link.verts[1] = 5;
    link.flags = kWalkable;
    link.vertCount = 2;
    link.areaAndType = static_cast<uint8_t>(kAreaRegular | (1 << 6));
    aOut.polys.push_back(link);

    navtile::OffMeshCon con{};
    con.pos[0] = aCenter.X, con.pos[1] = aCenter.Z, con.pos[2] = aCenter.Y;
    con.pos[3] = aLinkTo.X, con.pos[4] = aLinkTo.Z, con.pos[5] = aLinkTo.Y;
    con.radius = 0.5F;
    con.poly = 2;
    con.flags = aTwoWay ? 1 : 0;
    con.side = 0xFF; // the end is inside this tile's own cell
    aOut.offMeshCons = {con};
  }
  return true;
}

// native func WBNavStatus() -> String
void Native_Status(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, int64_t) {
  aFrame->code++;
  Return(aOut, LiveTiles::Status());
}

// native func WBNavAddTestSlab(center: Vector4, half: Float, link: Bool, linkTo: Vector4, twoWay: Bool) -> String
void Native_AddTestSlab(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, int64_t) {
  RED4ext::Vector4 center{}, linkTo{};
  float half = 0.0F;
  bool link = false, twoWay = false;
  RED4ext::GetParameter(aFrame, &center);
  RED4ext::GetParameter(aFrame, &half);
  RED4ext::GetParameter(aFrame, &link);
  RED4ext::GetParameter(aFrame, &linkTo);
  RED4ext::GetParameter(aFrame, &twoWay);
  aFrame->code++;

  navtile::Tile tile;
  std::string error;
  if (!BuildSlab(center, half, link, linkTo, twoWay, tile, error)) {
    Return(aOut, error);
    return;
  }
  Return(aOut, LiveTiles::Add(std::move(tile), Engine::kHuman, 1));
}

// native func WBNavCutVanilla(center: Vector4, radius: Float) -> String
void Native_CutVanilla(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, int64_t) {
  RED4ext::Vector4 center{};
  float radius = 0.0F;
  RED4ext::GetParameter(aFrame, &center);
  RED4ext::GetParameter(aFrame, &radius);
  aFrame->code++;
  Return(aOut, LiveTiles::CutVanilla(center.X, center.Y, center.Z, radius, Engine::kHuman));
}

// native func WBNavRemoveAll() -> String
void Native_RemoveAll(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, int64_t) {
  aFrame->code++;
  Return(aOut, LiveTiles::RemoveAll());
}

// The last view built, read back piece by piece by the natives below. Natives run on one thread.
View::Build s_view;

void ReturnPoints(RED4ext::DynArray<RED4ext::Vector4> *aOut, const std::vector<View::P3> *aPoints) {
  if (!aOut) {
    return;
  }
  aOut->Clear();
  if (!aPoints) {
    return;
  }
  aOut->Reserve(static_cast<uint32_t>(aPoints->size()));
  for (const View::P3 &p : *aPoints) {
    aOut->PushBack({p.x, p.y, p.z, 1.0F});
  }
}

void ReturnTexts(RED4ext::DynArray<RED4ext::CString> *aOut, const std::vector<std::string> &aTexts) {
  if (!aOut) {
    return;
  }
  aOut->Clear();
  aOut->Reserve(static_cast<uint32_t>(aTexts.size()));
  for (const std::string &t : aTexts) {
    aOut->PushBack(RED4ext::CString(t.c_str()));
  }
}

// native func WBNavViewBuild(center: Vector4, radius: Float, height: Float, agent: Int32, mode: Int32,
//                                  eye: Vector4, bias: Float) -> array<String>
// Builds the view and returns its group keys; the first entry is the summary line.
// mode: 0 by area, 1 by layer, 2 by tile, 3 by island. bias: see View::Make; 0 for none.
void Native_ViewBuild(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<RED4ext::CString> *aOut,
                      int64_t) {
  RED4ext::Vector4 center{}, eye{};
  float radius = 0.0F, height = 0.0F, bias = 0.0F;
  int32_t agent = 0, mode = 0;
  RED4ext::GetParameter(aFrame, &center);
  RED4ext::GetParameter(aFrame, &radius);
  RED4ext::GetParameter(aFrame, &height);
  RED4ext::GetParameter(aFrame, &agent);
  RED4ext::GetParameter(aFrame, &mode);
  RED4ext::GetParameter(aFrame, &eye);
  RED4ext::GetParameter(aFrame, &bias);
  aFrame->code++;
  if (mode < 0 || mode > 3) {
    mode = 0;
  }
  s_view = View::Make({center.X, center.Y, center.Z}, radius, height, agent, static_cast<View::Mode>(mode),
                      {eye.X, eye.Y, eye.Z}, bias);
  std::vector<std::string> keys = {s_view.summary};
  for (const View::Group &g : s_view.groups) {
    keys.push_back(g.key + " " + std::to_string(g.polys));
  }
  ReturnTexts(aOut, keys);
}

const std::vector<View::P3> *ViewPoints(int32_t aGroup, int32_t aKind) {
  if (aKind == 3) {
    return &s_view.links;
  }
  if (aKind == 4) {
    return &s_view.labels;
  }
  if (aGroup >= 0 && static_cast<size_t>(aGroup) < s_view.groups.size()) {
    const View::Group &g = s_view.groups[static_cast<size_t>(aGroup)];
    return aKind == 0 ? &g.outer : aKind == 1 ? &g.inner : aKind == 2 ? &g.fill : nullptr;
  }
  return nullptr;
}

// native func WBNavViewPoints(group: Int32, kind: Int32) -> array<Vector4>
// kind 0: a group's outer edges (pairs). 1: its inner edges (pairs). 2: its triangles (triples).
// kind 3: off-mesh connections (pairs). 4: label positions. Kinds 3 and 4 ignore group.
void Native_ViewPoints(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<RED4ext::Vector4> *aOut,
                       int64_t) {
  int32_t group = 0, kind = 0;
  RED4ext::GetParameter(aFrame, &group);
  RED4ext::GetParameter(aFrame, &kind);
  aFrame->code++;
  ReturnPoints(aOut, ViewPoints(group, kind));
}

// native func WBNavViewFloats(group: Int32, kind: Int32) -> array<Float>
// The same points as WBNavViewPoints as plain numbers, x, y, z for each: a script that
// projects them itself reads these far faster than a Vector4 each.
void Native_ViewFloats(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<float> *aOut, int64_t) {
  int32_t group = 0, kind = 0;
  RED4ext::GetParameter(aFrame, &group);
  RED4ext::GetParameter(aFrame, &kind);
  aFrame->code++;
  if (!aOut) {
    return;
  }
  aOut->Clear();
  const std::vector<View::P3> *points = ViewPoints(group, kind);
  if (!points) {
    return;
  }
  aOut->Reserve(static_cast<uint32_t>(points->size() * 3));
  for (const View::P3 &p : *points) {
    aOut->PushBack(p.x);
    aOut->PushBack(p.y);
    aOut->PushBack(p.z);
  }
}

// native func WBNavViewTexts(kind: Int32) -> array<String>: 3 one per connection, 4 one per label.
void Native_ViewTexts(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<RED4ext::CString> *aOut,
                      int64_t) {
  int32_t kind = 0;
  RED4ext::GetParameter(aFrame, &kind);
  aFrame->code++;
  ReturnTexts(aOut, kind == 3 ? s_view.linkTexts : kind == 4 ? s_view.labelTexts : std::vector<std::string>{});
}

// native func WBNavProbe(point: Vector4, agent: Int32) -> String
void Native_Probe(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, int64_t) {
  RED4ext::Vector4 point{};
  int32_t agent = 0;
  RED4ext::GetParameter(aFrame, &point);
  RED4ext::GetParameter(aFrame, &agent);
  aFrame->code++;
  if (aOut) {
    *aOut = RED4ext::CString(View::Probe({point.X, point.Y, point.Z}, agent).c_str());
  }
}

void RegisterNative(const char *aName, void *aFunc, std::vector<std::pair<const char *, const char *>> aParams,
                    const char *aReturn = "String") {
  using F = RED4ext::ScriptingFunction_t<void *>;
  auto function = RED4ext::CGlobalFunction::Create(aName, aName, reinterpret_cast<F>(aFunc));
  for (const auto &[type, name] : aParams) {
    function->AddParam(type, name);
  }
  function->SetReturnType(aReturn);
  RED4ext::CRTTISystem::Get()->RegisterFunction(function);
}

void RegisterNatives() {
  RegisterNative("WBNavStatus", &Native_Status, {});
  RegisterNative("WBNavAddTestSlab", &Native_AddTestSlab,
                 {{"Vector4", "center"}, {"Float", "half"}, {"Bool", "link"}, {"Vector4", "linkTo"}, {"Bool", "twoWay"}});
  RegisterNative("WBNavCutVanilla", &Native_CutVanilla, {{"Vector4", "center"}, {"Float", "radius"}});
  RegisterNative("WBNavRemoveAll", &Native_RemoveAll, {});
  RegisterNative("WBNavViewBuild", &Native_ViewBuild,
                 {{"Vector4", "center"}, {"Float", "radius"}, {"Float", "height"}, {"Int32", "agent"}, {"Int32", "mode"},
                  {"Vector4", "eye"}, {"Float", "bias"}},
                 "array:String");
  RegisterNative("WBNavViewFloats", &Native_ViewFloats, {{"Int32", "group"}, {"Int32", "kind"}}, "array:Float");
  RegisterNative("WBNavViewPoints", &Native_ViewPoints, {{"Int32", "group"}, {"Int32", "kind"}}, "array:Vector4");
  RegisterNative("WBNavViewTexts", &Native_ViewTexts, {{"Int32", "kind"}}, "array:String");
  RegisterNative("WBNavProbe", &Native_Probe, {{"Vector4", "point"}, {"Int32", "agent"}});
}

// IRTTISystem::AddPostRegisterCallback (vtable 0xC8) takes a Callback by value, which the x64 ABI
// passes as the address of a copy the callee destroys, so the copy is never destroyed here.
void AddPostRegisterCallback(void (*aFn)()) {
  using Callback = RED4ext::Callback<void (*)(), 64>;
  using Add_t = void (*)(RED4ext::CRTTISystem *, Callback *);
  auto *rtti = RED4ext::CRTTISystem::Get();
  auto add = reinterpret_cast<Add_t>((*reinterpret_cast<void ***>(rtti))[0xC8 / sizeof(void *)]);
  alignas(Callback) std::byte storage[sizeof(Callback)];
  add(rtti, new (storage) Callback(aFn));
}

} // namespace

RED4EXT_C_EXPORT bool RED4EXT_CALL Main(RED4ext::v1::PluginHandle aHandle, RED4ext::v1::EMainReason aReason,
                                        const RED4ext::v1::Sdk *aSdk) {
  if (aReason == RED4ext::v1::EMainReason::Load) {
    g_handle = aHandle;
    g_sdk = aSdk;
    const auto *runtime = aSdk->runtime;
    if (!runtime || runtime->major != 2 || runtime->minor != 5 || runtime->patch != 0) {
      aSdk->logger->Error(aHandle, "World Builder's navmesh plugin reads game 2.5 only; this game is another version, so it stays off");
      return true;
    }
    if (!Engine::Load()) {
      aSdk->logger->Error(aHandle, "an engine address is missing, so World Builder's navmesh plugin stays off");
      return true;
    }
    AddPostRegisterCallback(&RegisterNatives);
  }
  return true;
}

RED4EXT_C_EXPORT void RED4EXT_CALL Query(RED4ext::v1::PluginInfo *aInfo) {
  aInfo->name = L"WorldBuilderNavmesh";
  aInfo->author = L"Spuddeh";
  aInfo->version = RED4EXT_V1_SEMVER(0, 1, 0);
  // The plugin checks the game version itself and stays off on any build but 2.5.
  aInfo->runtime = RED4EXT_V1_RUNTIME_VERSION_INDEPENDENT;
  aInfo->sdk = RED4EXT_V1_SDK_VERSION_CURRENT;
}

RED4EXT_C_EXPORT std::uint32_t RED4EXT_CALL Supports() { return RED4EXT_API_VERSION_1; }
