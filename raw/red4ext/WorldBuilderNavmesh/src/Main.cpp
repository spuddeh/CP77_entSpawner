// RED4ext plugin entry. Registers the global natives the CET mod calls
// (Game.WBNavStatus() and the rest).
#include <cstdlib>
#include <cstring>
#include <RED4ext/RED4ext.hpp>

#include "Collision.hpp"
#include "Draw.hpp"
#include "Engine.hpp"
#include "Links.hpp"
#include "LiveTiles.hpp"
#include "MeshShape.hpp"
#include "Switched.hpp"
#include "View.hpp"
#include "tile/Builder.hpp"
#include "tile/Tile.hpp"

#include <cmath>
#include <cstddef>
#include <new>
#include <algorithm>
#include <string>
#include <utility>
#include <vector>

namespace {

RED4ext::v1::PluginHandle g_handle = nullptr;
const RED4ext::v1::Sdk *g_sdk = nullptr;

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

// native func WBNavStatus() -> String
void Native_Status(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  aFrame->code++;
  // Asked for on every frame the tab is drawn, so it is never logged.
  if (aOut) {
    *aOut = RED4ext::CString(LiveTiles::Status().c_str());
  }
}

// native func WBNavAddTestSlab(center: Vector4, half: Float, link: Bool, linkTo: Vector4, twoWay: Bool) -> String
void Native_AddTestSlab(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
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
  navtile::SlabSpec spec;
  spec.center = {center.X, center.Y, center.Z};
  spec.half = half;
  spec.link = link;
  spec.linkTo = {linkTo.X, linkTo.Y, linkTo.Z};
  spec.twoWay = twoWay;
  if (!navtile::MakeSlab(spec, tile, error)) {
    Return(aOut, error);
    return;
  }
  Return(aOut, LiveTiles::Add(std::move(tile), Engine::kHuman, 1));
}

// native func WBNavCutVanilla(center: Vector4, radius: Float) -> String
void Native_CutVanilla(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  RED4ext::Vector4 center{};
  float radius = 0.0F;
  RED4ext::GetParameter(aFrame, &center);
  RED4ext::GetParameter(aFrame, &radius);
  aFrame->code++;
  Return(aOut, LiveTiles::CutVanilla(center.X, center.Y, center.Z, radius, Engine::kHuman));
}

// native func WBNavLinkVanilla(from: Vector4, to: Vector4, radius: Float, twoWay: Bool, area: Int32, polyFlags: Int32, id: String) -> String
// id is the link's 64-bit id in decimal, the number a door switches its link by; empty gives one made from where the link is.
void Native_LinkVanilla(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  RED4ext::Vector4 from{}, to{};
  float radius = 1.0F;
  bool twoWay = true;
  int32_t area = 3, polyFlags = 3;
  RED4ext::GetParameter(aFrame, &from);
  RED4ext::GetParameter(aFrame, &to);
  RED4ext::GetParameter(aFrame, &radius);
  RED4ext::GetParameter(aFrame, &twoWay);
  RED4ext::GetParameter(aFrame, &area);
  RED4ext::CString idText;
  RED4ext::GetParameter(aFrame, &polyFlags);
  RED4ext::GetParameter(aFrame, &idText);
  aFrame->code++;
  navtile::Connection connection;
  connection.from = {from.X, from.Y, from.Z};
  connection.to = {to.X, to.Y, to.Z};
  connection.radius = radius;
  connection.twoWay = twoWay;
  connection.areaId = static_cast<uint8_t>(area);
  connection.polyFlags = static_cast<uint16_t>(polyFlags);
  // An id of its own, from where the link is: no two links start and end on the same spots.
  uint64_t id = 1469598103934665603ULL;
  for (const float value : {from.X, from.Y, from.Z, to.X, to.Y, to.Z}) {
    uint32_t bits = 0;
    std::memcpy(&bits, &value, sizeof(bits));
    id = (id ^ bits) * 1099511628211ULL;
  }
  const uint64_t given = idText.Length() > 0 ? std::strtoull(idText.c_str(), nullptr, 10) : 0;
  connection.id = given != 0 ? given : id;
  Return(aOut, LiveTiles::LinkVanilla(connection, Engine::kHuman));
}

// native func WBNavLinkData(id: String, tags: String, smartObject: String, linkType: String, values: array<Float>) -> String
// What a link's tile cannot carry: tags separated by commas, the smart object's file name, the
// link type's name, and ten numbers (trajectory start and end, then the node's x, y, z and yaw).
// Set before the link is added; it is filed with the link when its tile goes into the mesh.
void Native_LinkData(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  RED4ext::CString idText, tags, smartObject, linkType;
  RED4ext::DynArray<float> values;
  RED4ext::GetParameter(aFrame, &idText);
  RED4ext::GetParameter(aFrame, &tags);
  RED4ext::GetParameter(aFrame, &smartObject);
  RED4ext::GetParameter(aFrame, &linkType);
  RED4ext::GetParameter(aFrame, &values);
  aFrame->code++;
  const uint64_t id = std::strtoull(idText.c_str(), nullptr, 10);
  if (id == 0) {
    Return(aOut, "fail no id");
    return;
  }
  Links::Data data;
  std::string tag;
  for (const char *c = tags.c_str();; ++c) {
    if (*c == ',' || *c == 0) {
      if (!tag.empty()) {
        data.tags.push_back(tag);
      }
      tag.clear();
      if (*c == 0) {
        break;
      }
    } else {
      tag += *c;
    }
  }
  data.smartObject = smartObject.c_str();
  data.type = linkType.c_str();
  for (uint32_t i = 0; i < values.Size() && i < 10; ++i) {
    (i < 6 ? data.trajectory[i] : data.node[i - 6]) = values[i];
  }
  Links::Set(id, data);
  Return(aOut, "ok");
}

// native func WBNavLinkStatus() -> String
void Native_LinkStatus(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  aFrame->code++;
  Return(aOut, Links::Status());
}

// native func WBNavRemoveAll() -> String
void Native_RemoveAll(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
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
                      const RED4ext::rtti::IType *) {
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
                       const RED4ext::rtti::IType *) {
  int32_t group = 0, kind = 0;
  RED4ext::GetParameter(aFrame, &group);
  RED4ext::GetParameter(aFrame, &kind);
  aFrame->code++;
  ReturnPoints(aOut, ViewPoints(group, kind));
}

// native func WBNavViewFloats(group: Int32, kind: Int32) -> array<Float>
// The same points as WBNavViewPoints as plain numbers, x, y, z for each: a script that
// projects them itself reads these far faster than a Vector4 each.
void Native_ViewFloats(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<float> *aOut, const RED4ext::rtti::IType *) {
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
                      const RED4ext::rtti::IType *) {
  int32_t kind = 0;
  RED4ext::GetParameter(aFrame, &kind);
  aFrame->code++;
  ReturnTexts(aOut, kind == 3 ? s_view.linkTexts : kind == 4 ? s_view.labelTexts : std::vector<std::string>{});
}

// native func WBNavProbe(point: Vector4, agent: Int32) -> String
void Native_Probe(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  RED4ext::Vector4 point{};
  int32_t agent = 0;
  RED4ext::GetParameter(aFrame, &point);
  RED4ext::GetParameter(aFrame, &agent);
  aFrame->code++;
  if (aOut) {
    *aOut = RED4ext::CString(View::Probe({point.X, point.Y, point.Z}, agent).c_str());
  }
}

// native func WBNavHeights(points: array<Float>, agent: Int32) -> array<Float>
// points: x, y, z each. For each of them the navmesh's height there and its area, or View::kNoHeight twice.
void Native_Heights(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<float> *aOut, const RED4ext::rtti::IType *) {
  RED4ext::DynArray<float> points;
  int32_t agent = 0;
  RED4ext::GetParameter(aFrame, &points);
  RED4ext::GetParameter(aFrame, &agent);
  aFrame->code++;
  if (!aOut) {
    return;
  }
  std::vector<View::P3> list;
  list.reserve(points.Size() / 3);
  for (uint32_t i = 0; i + 2 < points.Size(); i += 3) {
    list.push_back({points[i], points[i + 1], points[i + 2]});
  }
  const std::vector<float> heights = View::Heights(list, agent);
  aOut->Clear();
  aOut->Reserve(static_cast<uint32_t>(heights.size()));
  for (const float value : heights) {
    aOut->PushBack(value);
  }
}

// native func WBNavIslands(points: array<Float>, center: Vector4, radius: Float, reach: Float, agent: Int32) -> array<Float>
// points: x, y, z each. See View::Islands.
void Native_Islands(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<float> *aOut, const RED4ext::rtti::IType *) {
  RED4ext::DynArray<float> points;
  RED4ext::Vector4 center{};
  float radius = 0, reach = 0;
  int32_t agent = 0;
  RED4ext::GetParameter(aFrame, &points);
  RED4ext::GetParameter(aFrame, &center);
  RED4ext::GetParameter(aFrame, &radius);
  RED4ext::GetParameter(aFrame, &reach);
  RED4ext::GetParameter(aFrame, &agent);
  aFrame->code++;
  if (!aOut) {
    return;
  }
  std::vector<View::P3> list;
  list.reserve(points.Size() / 3);
  for (uint32_t i = 0; i + 2 < points.Size(); i += 3) {
    list.push_back({points[i], points[i + 1], points[i + 2]});
  }
  aOut->Clear();
  for (const float value : View::Islands(list, {center.X, center.Y, center.Z}, radius, reach, agent)) {
    aOut->PushBack(value);
  }
}

// native func WBNavBorder(center: Vector4, radius: Float, height: Float, agent: Int32) -> array<Float>
// The edges of the navmesh near a point that nothing is across: x, y, z of both ends of each.
void Native_Border(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<float> *aOut, const RED4ext::rtti::IType *) {
  RED4ext::Vector4 center{};
  float radius = 10.0F, height = 6.0F;
  int32_t agent = 0;
  RED4ext::GetParameter(aFrame, &center);
  RED4ext::GetParameter(aFrame, &radius);
  RED4ext::GetParameter(aFrame, &height);
  RED4ext::GetParameter(aFrame, &agent);
  aFrame->code++;
  if (!aOut) {
    return;
  }
  aOut->Clear();
  for (const View::P3 &p : View::Border({center.X, center.Y, center.Z}, radius, height, agent)) {
    aOut->PushBack(p.x);
    aOut->PushBack(p.y);
    aOut->PushBack(p.z);
  }
}

// native func WBNavLinkNear(point: Vector4, radius: Float, area: Int32, agent: Int32) -> String
void Native_LinkNear(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  RED4ext::Vector4 point{};
  float radius = 1.0F;
  int32_t area = -1, agent = 0;
  RED4ext::GetParameter(aFrame, &point);
  RED4ext::GetParameter(aFrame, &radius);
  RED4ext::GetParameter(aFrame, &area);
  RED4ext::GetParameter(aFrame, &agent);
  aFrame->code++;
  Return(aOut, View::LinkNear({point.X, point.Y, point.Z}, radius, area, agent));
}

std::string Base64(const std::vector<uint8_t> &aBytes) {
  static const char kAlphabet[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out;
  out.reserve((aBytes.size() + 2) / 3 * 4);
  for (size_t i = 0; i < aBytes.size(); i += 3) {
    const uint32_t b0 = aBytes[i], b1 = i + 1 < aBytes.size() ? aBytes[i + 1] : 0, b2 = i + 2 < aBytes.size() ? aBytes[i + 2] : 0;
    const uint32_t triple = (b0 << 16) | (b1 << 8) | b2;
    out.push_back(kAlphabet[(triple >> 18) & 0x3F]);
    out.push_back(kAlphabet[(triple >> 12) & 0x3F]);
    out.push_back(i + 1 < aBytes.size() ? kAlphabet[(triple >> 6) & 0x3F] : '=');
    out.push_back(i + 2 < aBytes.size() ? kAlphabet[triple & 0x3F] : '=');
  }
  return out;
}

// FNV-1a, 64 bit: a link's id from the project and the link's own name, the same on every build.
uint64_t Fnv1a64(const std::string &aText) {
  uint64_t hash = 0xcbf29ce484222325ULL;
  for (const char c : aText) {
    hash = (hash ^ static_cast<uint8_t>(c)) * 0x100000001b3ULL;
  }
  return hash;
}

// native func WBNavBuild(areas: array<Float>, areaNames: array<String>, links: array<Float>,
//                        linkNames: array<String>, project: String) -> array<String>
// Builds the project's navmesh and puts it in the live mesh in place of the last build.
// areas: for each area its corner count, cut-out (0 or 1), surface area id, options (1 shrink its
//   edges, 2 change the surface of floor already there, 4 only that),
//   then x, y, z for each corner. links: nine numbers each: from x, y, z, to x, y, z, two-way
//   (0 or 1), radius, area id. The names are in the same order.
// Returns the summary line (starts "ok" when every tile went in), then one line per issue.
void Native_Build(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<RED4ext::CString> *aOut, const RED4ext::rtti::IType *) {
  RED4ext::DynArray<float> areas, links;
  RED4ext::DynArray<RED4ext::CString> areaNames, linkNames;
  RED4ext::CString project;
  RED4ext::GetParameter(aFrame, &areas);
  RED4ext::GetParameter(aFrame, &areaNames);
  RED4ext::GetParameter(aFrame, &links);
  RED4ext::GetParameter(aFrame, &linkNames);
  RED4ext::GetParameter(aFrame, &project);
  aFrame->code++;

  std::vector<std::string> lines;
  std::vector<navbuild::Area> areaList;
  for (uint32_t at = 0, n = 0; at + 4 <= areas.size(); ++n) {
    const uint32_t corners = static_cast<uint32_t>(areas[at]);
    if (at + 4 + corners * 3 > areas.size()) {
      lines.push_back("The area list handed to the builder is cut short.");
      break;
    }
    navbuild::Area area;
    area.name = n < areaNames.size() ? areaNames[n].c_str() : "Navmesh Area";
    area.cutOut = areas[at + 1] != 0.0F;
    area.areaId = static_cast<uint8_t>(areas[at + 2]);
    const int options = static_cast<int>(areas[at + 3]);
    area.shrinkEdges = (options & 1) != 0;
    area.repaint = (options & 2) != 0;
    area.paintOnly = (options & 4) != 0;
    for (uint32_t c = 0; c < corners; ++c) {
      area.corners.push_back({areas[at + 4 + c * 3], areas[at + 5 + c * 3], areas[at + 6 + c * 3]});
    }
    areaList.push_back(std::move(area));
    at += 4 + corners * 3;
  }
  std::vector<navbuild::Link> linkList;
  for (uint32_t n = 0; (n + 1) * 9 <= links.size(); ++n) {
    const float *v = &links[n * 9];
    navbuild::Link link;
    link.name = n < linkNames.size() ? linkNames[n].c_str() : "Navmesh Link";
    link.from = {v[0], v[1], v[2]};
    link.to = {v[3], v[4], v[5]};
    link.twoWay = v[6] != 0.0F;
    link.radius = v[7];
    link.areaId = static_cast<uint8_t>(v[8]);
    link.id = Fnv1a64(std::string(project.c_str()) + "/navmesh link/" + link.name + "/" + std::to_string(n));
    linkList.push_back(std::move(link));
  }

  // Floor goes into the game's own tiles where there are any, so it is one mesh with what it
  // meets; tiles of the tool's own are built for the cells the game has none in.
  std::set<std::pair<int, int>> merged;
  std::vector<std::string> mergeIssues;
  const std::string joined = LiveTiles::FloorGame(areaList, Engine::kHuman, merged, mergeIssues);
  std::erase_if(areaList, [](const navbuild::Area &area) { return area.paintOnly; });
  navbuild::Result result = navbuild::Build(areaList, linkList, navbuild::Settings{}, &merged);
  if (!merged.empty()) {
    lines.push_back(joined);
  }
  // The same areas were looked at twice; their issues are reported once.
  for (const std::string &issue : mergeIssues) {
    if (std::find(result.issues.begin(), result.issues.end(), issue) == result.issues.end()) {
      result.issues.push_back(issue);
    }
  }
  const int polygons = result.polygons, linkCount = result.links;
  const std::string live = LiveTiles::ReplaceBuilt(std::move(result.tiles), Engine::kHuman);
  char summary[200];
  snprintf(summary, sizeof(summary), "%s; %d polygons, %d links", live.c_str(), polygons, linkCount);
  lines.insert(lines.begin(), summary);
  lines.insert(lines.end(), result.issues.begin(), result.issues.end());
  Log(summary);
  ReturnTexts(aOut, lines);
}

// native func WBNavBuiltTiles() -> array<String>: the last build's tiles, base64, for an export.
void Native_BuiltTiles(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<RED4ext::CString> *aOut, const RED4ext::rtti::IType *) {
  aFrame->code++;
  std::vector<std::string> tiles;
  for (const std::vector<uint8_t> &bytes : LiveTiles::BuiltBytes()) {
    tiles.push_back(Base64(bytes));
  }
  ReturnTexts(aOut, tiles);
}

// native func WBNavEditedGameTiles() -> array<String>, each "agent|x|y|base64 of the tile"
void Native_EditedGameTiles(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<RED4ext::CString> *aOut, const RED4ext::rtti::IType *) {
  aFrame->code++;
  std::vector<std::string> tiles;
  for (const LiveTiles::GameTile &tile : LiveTiles::EditedGameTiles()) {
    tiles.push_back(std::to_string(tile.agent) + "|" + std::to_string(tile.x) + "|" + std::to_string(tile.y) + "|" + Base64(tile.bytes));
  }
  ReturnTexts(aOut, tiles);
}

// What Base64 writes, read back.
std::vector<uint8_t> FromBase64(const std::string &aText) {
  std::vector<uint8_t> out;
  out.reserve(aText.size() / 4 * 3);
  uint32_t bits = 0;
  int count = 0;
  for (const char c : aText) {
    const int value = c >= 'A' && c <= 'Z'   ? c - 'A'
                      : c >= 'a' && c <= 'z' ? c - 'a' + 26
                      : c >= '0' && c <= '9' ? c - '0' + 52
                      : c == '+'             ? 62
                      : c == '/'             ? 63
                                             : -1;
    if (value < 0) {
      continue;
    }
    bits = (bits << 6) | static_cast<uint32_t>(value);
    count += 6;
    if (count >= 8) {
      count -= 8;
      out.push_back(static_cast<uint8_t>(bits >> count));
    }
  }
  return out;
}

// native func WBNavOffline(on: Bool) -> String
// On: builds go into copies of the game's tiles and leave the live mesh alone, for an export.
void Native_Offline(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  bool on = false;
  RED4ext::GetParameter(aFrame, &on);
  aFrame->code++;
  LiveTiles::SetOffline(on);
  Return(aOut, on ? "export build on" : "export build off");
}

// native func WBNavSaveTile(agent: Int32, x: Int32, y: Int32, bytes: String) -> String
// Hands over a game tile saved in another session. Empty bytes: the game has none there.
void Native_SaveTile(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  int32_t agent = 0, x = 0, y = 0;
  RED4ext::CString text;
  RED4ext::GetParameter(aFrame, &agent);
  RED4ext::GetParameter(aFrame, &x);
  RED4ext::GetParameter(aFrame, &y);
  RED4ext::GetParameter(aFrame, &text);
  aFrame->code++;
  LiveTiles::Save({agent, x, y, FromBase64(text.c_str())});
  if (aOut) {
    *aOut = RED4ext::CString("ok");
  }
}

// native func WBNavOriginals() -> array<String>, each "agent|x|y|base64" of a game tile that stands
// edited, as it was. The first entry is "exported" when one of them came from an exported mod, else "".
void Native_Originals(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<RED4ext::CString> *aOut, const RED4ext::rtti::IType *) {
  aFrame->code++;
  bool exported = false;
  const std::vector<LiveTiles::GameTile> tiles = LiveTiles::Originals(exported);
  std::vector<std::string> lines = {exported ? "exported" : ""};
  for (const LiveTiles::GameTile &tile : tiles) {
    lines.push_back(std::to_string(tile.agent) + "|" + std::to_string(tile.x) + "|" + std::to_string(tile.y) + "|" + Base64(tile.bytes));
  }
  ReturnTexts(aOut, lines);
}

// native func WBNavLinksNear(point: Vector4, radius: Float, agent: Int32) -> array<String>
// See View::LinksNear.
void Native_LinksNear(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<RED4ext::CString> *aOut, const RED4ext::rtti::IType *) {
  RED4ext::Vector4 point{};
  float radius = 1.0F;
  int32_t agent = 0;
  RED4ext::GetParameter(aFrame, &point);
  RED4ext::GetParameter(aFrame, &radius);
  RED4ext::GetParameter(aFrame, &agent);
  aFrame->code++;
  ReturnTexts(aOut, View::LinksNear({point.X, point.Y, point.Z}, radius, agent));
}

// native func WBNavUnlinkGame(id: String, from: Vector4, to: Vector4) -> String
// Takes one of the game's own links, by its id in decimal, out of the navmesh people use and out of
// the one large NPCs use, which has most links too. "ok" when people's had it.
void Native_UnlinkGame(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  RED4ext::CString id;
  RED4ext::Vector4 from{}, to{};
  RED4ext::GetParameter(aFrame, &id);
  RED4ext::GetParameter(aFrame, &from);
  RED4ext::GetParameter(aFrame, &to);
  aFrame->code++;
  const uint64_t number = std::strtoull(id.c_str(), nullptr, 10);
  const navtile::GamePoint a{from.X, from.Y, from.Z}, b{to.X, to.Y, to.Z};
  const std::string people = LiveTiles::UnlinkGame(number, a, b, Engine::kHuman);
  LiveTiles::UnlinkGame(number, a, b, Engine::kVehicle);
  Return(aOut, people);
}

// native func WBNavMissing() -> array<String>, each "agent|x|y" of a cell the last build needed a
// game tile in and found none.
void Native_Missing(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<RED4ext::CString> *aOut, const RED4ext::rtti::IType *) {
  aFrame->code++;
  std::vector<std::string> lines;
  for (const LiveTiles::GameTile &tile : LiveTiles::Missing()) {
    lines.push_back(std::to_string(tile.agent) + "|" + std::to_string(tile.x) + "|" + std::to_string(tile.y));
  }
  ReturnTexts(aOut, lines);
}

// native func WBNavCutGame(shapes: array<Float>) -> String
// Each shape: its corner count, then 1 to keep a person's width from it or 0, then x, y, z per corner.
void Native_CutGame(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  RED4ext::DynArray<float> values;
  RED4ext::GetParameter(aFrame, &values);
  aFrame->code++;
  std::vector<navbuild::Area> cuts;
  for (uint32_t at = 0; at + 2 <= values.size();) {
    const uint32_t corners = static_cast<uint32_t>(values[at]);
    if (corners < 3 || at + 2 + corners * 3 > values.size()) {
      break;
    }
    navbuild::Area cut;
    cut.cutOut = true;
    cut.shrinkEdges = values[at + 1] != 0.0F;
    for (uint32_t c = 0; c < corners; ++c) {
      cut.corners.push_back({values[at + 2 + c * 3], values[at + 3 + c * 3], values[at + 4 + c * 3]});
    }
    cuts.push_back(std::move(cut));
    at += 2 + corners * 3;
  }
  Return(aOut, LiveTiles::CutGame(cuts, Engine::kHuman));
}

// native func WBNavRestoreGame() -> String
void Native_RestoreGame(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  aFrame->code++;
  Return(aOut, LiveTiles::RestoreGame());
}

// native func WBNavRemoveBuilt() -> String
void Native_RemoveBuilt(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  aFrame->code++;
  Return(aOut, LiveTiles::RemoveBuilt());
}

// native func WBCollisionFlags(component: handle:entIComponent, flags: Int32) -> String
// See Collision::SetObjectFlags. A parameter can only have a type the game knows by the time natives are registered, and a handle
// to a collider component is not one yet, so the kind is checked here.
void Native_CollisionFlags(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  RED4ext::Handle<RED4ext::ent::IComponent> component;
  int32_t flags = 0;
  RED4ext::GetParameter(aFrame, &component);
  RED4ext::GetParameter(aFrame, &flags);
  aFrame->code++;
  auto *collider = RED4ext::CRTTISystem::Get()->GetClass("entColliderComponent");
  if (!component || !collider || !component->GetType()->IsA(collider)) {
    Return(aOut, "fail not a collider component");
    return;
  }
  Return(aOut, Collision::SetObjectFlags(static_cast<RED4ext::ent::ColliderComponent *>(component.GetPtr()), static_cast<uint8_t>(flags)));
}

// native func WBMeshShape(path: String) -> array<Float>
// See MeshShape::Read. The caller keeps the mesh loaded. Empty when it could not be read, and the log says why.
void Native_MeshShape(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<float> *aOut, const RED4ext::rtti::IType *) {
  RED4ext::CString path;
  RED4ext::GetParameter(aFrame, &path);
  aFrame->code++;
  std::vector<float> triangles;
  Log("mesh " + std::string(path.c_str()) + ": " + MeshShape::Read(path.c_str(), triangles));
  if (aOut) {
    aOut->Clear();
    aOut->Reserve(static_cast<uint32_t>(triangles.size()));
    for (const float value : triangles) {
      aOut->PushBack(value);
    }
  }
}

// native func WBMeshCast(path: String, origin: Vector4, direction: Vector4) -> Float
// See MeshShape::Cast. Both are in the mesh's own space.
void Native_MeshCast(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, float *aOut, const RED4ext::rtti::IType *) {
  RED4ext::CString path;
  RED4ext::Vector4 origin{}, direction{};
  RED4ext::GetParameter(aFrame, &path);
  RED4ext::GetParameter(aFrame, &origin);
  RED4ext::GetParameter(aFrame, &direction);
  aFrame->code++;
  const float from[3] = {origin.X, origin.Y, origin.Z}, along[3] = {direction.X, direction.Y, direction.Z};
  const float distance = MeshShape::Cast(path.c_str(), from, along);
  if (aOut) {
    *aOut = distance;
  }
}

// Twelve numbers a mesh: where it is, then its x, y and z axes, each as long as its size.
std::vector<MeshShape::Placed> PlacedMeshes(const RED4ext::DynArray<RED4ext::CString> &aPaths, const RED4ext::DynArray<float> &aPlaces) {
  std::vector<MeshShape::Placed> meshes;
  for (uint32_t i = 0; i < aPaths.size() && (i + 1) * 12 <= aPlaces.size(); ++i) {
    MeshShape::Placed mesh;
    mesh.path = aPaths[i].c_str();
    double *parts[4] = {mesh.at, mesh.x, mesh.y, mesh.z};
    for (uint32_t n = 0; n < 12; ++n) {
      parts[n / 3][n % 3] = aPlaces[i * 12 + n];
    }
    meshes.push_back(std::move(mesh));
  }
  return meshes;
}

// native func WBMeshFindSurfaces(paths: array<String>, places: array<Float>) -> Int32
// See MeshShape::StartSurfaces and PlacedMeshes.
void Native_MeshFindSurfaces(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, int32_t *aOut, const RED4ext::rtti::IType *) {
  RED4ext::DynArray<RED4ext::CString> paths;
  RED4ext::DynArray<float> places;
  RED4ext::GetParameter(aFrame, &paths);
  RED4ext::GetParameter(aFrame, &places);
  aFrame->code++;
  const int number = MeshShape::StartSurfaces(PlacedMeshes(paths, places));
  if (aOut) {
    *aOut = number;
  }
}

// native func WBMeshFindBlocked(paths: array<String>, places: array<Float>, cells: array<Float>, step: Float, low: Float,
//                               tall: Float, top: Float) -> Int32
// See MeshShape::StartBlocked and PlacedMeshes.
void Native_MeshFindBlocked(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, int32_t *aOut, const RED4ext::rtti::IType *) {
  RED4ext::DynArray<RED4ext::CString> paths;
  RED4ext::DynArray<float> places, cells;
  float step = 0, low = 0, tall = 0, top = 0;
  RED4ext::GetParameter(aFrame, &paths);
  RED4ext::GetParameter(aFrame, &places);
  RED4ext::GetParameter(aFrame, &cells);
  RED4ext::GetParameter(aFrame, &step);
  RED4ext::GetParameter(aFrame, &low);
  RED4ext::GetParameter(aFrame, &tall);
  RED4ext::GetParameter(aFrame, &top);
  aFrame->code++;
  int number = -1;
  if (step > 0.01F) {
    std::vector<double> list;
    list.reserve(cells.size());
    for (const float value : cells) {
      list.push_back(value);
    }
    number = MeshShape::StartBlocked(PlacedMeshes(paths, places), std::move(list), step, low, tall, top);
  }
  if (aOut) {
    *aOut = number;
  }
}

// native func WBMeshAnswer(number: Int32) -> array<Float>
// See MeshShape::Answer.
void Native_MeshAnswer(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<float> *aOut, const RED4ext::rtti::IType *) {
  int32_t number = 0;
  RED4ext::GetParameter(aFrame, &number);
  aFrame->code++;
  const std::vector<float> values = MeshShape::Answer(number);
  if (aOut) {
    aOut->Clear();
    aOut->Reserve(static_cast<uint32_t>(values.size()));
    for (const float value : values) {
      aOut->PushBack(value);
    }
  }
}

// native func WBSwitchedFind(gaps: array<Float>) -> Int32
// Each gap is how many floors, each its corners n and 3 n numbers, then how many cut-outs, the same. See Switched::Start.
void Native_SwitchedFind(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, int32_t *aOut, const RED4ext::rtti::IType *) {
  RED4ext::DynArray<float> values;
  RED4ext::GetParameter(aFrame, &values);
  aFrame->code++;
  std::vector<Switched::Gap> gaps;
  uint32_t at = 0;
  const auto next = [&] { return at < values.size() ? values[at++] : 0.0F; };
  const auto outlines = [&](std::vector<Switched::Outline> &aInto) {
    for (int left = static_cast<int>(next()); left > 0 && at < values.size(); --left) {
      Switched::Outline outline;
      for (int corners = static_cast<int>(next()); corners > 0 && at < values.size(); --corners) {
        Switched::Point point;
        point.x = next(), point.y = next(), point.z = next();
        outline.push_back(point);
      }
      aInto.push_back(std::move(outline));
    }
  };
  while (at < values.size()) {
    Switched::Gap gap;
    outlines(gap.floors);
    outlines(gap.cuts);
    gaps.push_back(std::move(gap));
  }
  const int number = Switched::Start(std::move(gaps));
  if (aOut) {
    *aOut = number;
  }
}

// native func WBSwitchedAnswer(number: Int32) -> array<String>
void Native_SwitchedAnswer(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::DynArray<RED4ext::CString> *aOut,
                           const RED4ext::rtti::IType *) {
  int32_t number = 0;
  RED4ext::GetParameter(aFrame, &number);
  aFrame->code++;
  ReturnTexts(aOut, Switched::Answer(number));
}

// native func WBMeshStatus() -> String
void Native_MeshStatus(RED4ext::IScriptable *, RED4ext::CStackFrame *aFrame, RED4ext::CString *aOut, const RED4ext::rtti::IType *) {
  aFrame->code++;
  Return(aOut, MeshShape::Status());
}

void RegisterNative(const char *aName, void *aFunc, std::vector<std::pair<const char *, const char *>> aParams,
                    const char *aReturn = "String") {
  using F = RED4ext::NativeFunction<void *>;
  auto function = RED4ext::CGlobalFunction::Create(aName, aName, reinterpret_cast<F>(aFunc));
  for (const auto &[type, name] : aParams) {
    if (!function->AddParam(type, name)) {
      Log(std::string("fail ") + aName + " has no parameter " + name + ": the game does not know " + type);
    }
  }
  function->SetReturnType(aReturn);
  RED4ext::CRTTISystem::Get()->RegisterFunction(function);
}

void RegisterNatives() {
  RegisterNative("WBNavStatus", &Native_Status, {});
  RegisterNative("WBNavAddTestSlab", &Native_AddTestSlab,
                 {{"Vector4", "center"}, {"Float", "half"}, {"Bool", "link"}, {"Vector4", "linkTo"}, {"Bool", "twoWay"}});
  RegisterNative("WBNavCutVanilla", &Native_CutVanilla, {{"Vector4", "center"}, {"Float", "radius"}});
  RegisterNative("WBNavLinkVanilla", &Native_LinkVanilla,
                 {{"Vector4", "from"}, {"Vector4", "to"}, {"Float", "radius"}, {"Bool", "twoWay"}, {"Int32", "area"}, {"Int32", "polyFlags"}, {"String", "id"}});
  RegisterNative("WBNavLinkData", &Native_LinkData,
                 {{"String", "id"}, {"String", "tags"}, {"String", "smartObject"}, {"String", "linkType"}, {"array:Float", "values"}});
  RegisterNative("WBNavLinkStatus", &Native_LinkStatus, {});
  RegisterNative("WBNavRemoveAll", &Native_RemoveAll, {});
  RegisterNative("WBNavViewBuild", &Native_ViewBuild,
                 {{"Vector4", "center"}, {"Float", "radius"}, {"Float", "height"}, {"Int32", "agent"}, {"Int32", "mode"},
                  {"Vector4", "eye"}, {"Float", "bias"}},
                 "array:String");
  RegisterNative("WBNavViewFloats", &Native_ViewFloats, {{"Int32", "group"}, {"Int32", "kind"}}, "array:Float");
  RegisterNative("WBNavViewPoints", &Native_ViewPoints, {{"Int32", "group"}, {"Int32", "kind"}}, "array:Vector4");
  RegisterNative("WBNavViewTexts", &Native_ViewTexts, {{"Int32", "kind"}}, "array:String");
  RegisterNative("WBNavProbe", &Native_Probe, {{"Vector4", "point"}, {"Int32", "agent"}});
  RegisterNative("WBNavHeights", &Native_Heights, {{"array:Float", "points"}, {"Int32", "agent"}}, "array:Float");
  RegisterNative("WBNavIslands", &Native_Islands, {{"array:Float", "points"}, {"Vector4", "center"}, {"Float", "radius"}, {"Float", "reach"}, {"Int32", "agent"}}, "array:Float");
  RegisterNative("WBNavBorder", &Native_Border, {{"Vector4", "center"}, {"Float", "radius"}, {"Float", "height"}, {"Int32", "agent"}}, "array:Float");
  RegisterNative("WBNavLinkNear", &Native_LinkNear, {{"Vector4", "point"}, {"Float", "radius"}, {"Int32", "area"}, {"Int32", "agent"}});
  RegisterNative("WBNavBuild", &Native_Build,
                 {{"array:Float", "areas"}, {"array:String", "areaNames"}, {"array:Float", "links"}, {"array:String", "linkNames"},
                  {"String", "project"}},
                 "array:String");
  RegisterNative("WBNavBuiltTiles", &Native_BuiltTiles, {}, "array:String");
  RegisterNative("WBNavEditedGameTiles", &Native_EditedGameTiles, {}, "array:String");
  RegisterNative("WBNavOffline", &Native_Offline, {{"Bool", "on"}});
  RegisterNative("WBNavSaveTile", &Native_SaveTile, {{"Int32", "agent"}, {"Int32", "x"}, {"Int32", "y"}, {"String", "bytes"}});
  RegisterNative("WBNavOriginals", &Native_Originals, {}, "array:String");
  RegisterNative("WBNavLinksNear", &Native_LinksNear, {{"Vector4", "point"}, {"Float", "radius"}, {"Int32", "agent"}}, "array:String");
  RegisterNative("WBNavUnlinkGame", &Native_UnlinkGame, {{"String", "id"}, {"Vector4", "from"}, {"Vector4", "to"}});
  RegisterNative("WBNavMissing", &Native_Missing, {}, "array:String");
  RegisterNative("WBNavCutGame", &Native_CutGame, {{"array:Float", "shapes"}});
  RegisterNative("WBNavRestoreGame", &Native_RestoreGame, {});
  RegisterNative("WBNavRemoveBuilt", &Native_RemoveBuilt, {});
  RegisterNative("WBMeshCast", &Native_MeshCast, {{"String", "path"}, {"Vector4", "origin"}, {"Vector4", "direction"}}, "Float");
  RegisterNative("WBMeshFindSurfaces", &Native_MeshFindSurfaces, {{"array:String", "paths"}, {"array:Float", "places"}}, "Int32");
  RegisterNative("WBMeshFindBlocked", &Native_MeshFindBlocked,
                 {{"array:String", "paths"}, {"array:Float", "places"}, {"array:Float", "cells"}, {"Float", "step"}, {"Float", "low"}, {"Float", "tall"}, {"Float", "top"}},
                 "Int32");
  RegisterNative("WBMeshAnswer", &Native_MeshAnswer, {{"Int32", "number"}}, "array:Float");
  RegisterNative("WBSwitchedFind", &Native_SwitchedFind, {{"array:Float", "gaps"}}, "Int32");
  RegisterNative("WBSwitchedAnswer", &Native_SwitchedAnswer, {{"Int32", "number"}}, "array:String");
  RegisterNative("WBMeshStatus", &Native_MeshStatus, {});
  RegisterNative("WBMeshShape", &Native_MeshShape, {{"String", "path"}}, "array:Float");
  RegisterNative("WBCollisionFlags", &Native_CollisionFlags, {{"handle:entIComponent", "component"}, {"Int32", "flags"}});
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
    if (!runtime || runtime->major != 2 || runtime->minor != 5 || runtime->patch > 1) {
      aSdk->logger->Error(aHandle, "World Builder's navmesh plugin reads game 2.5 and 2.51; this game is another version, so it stays off");
      return true;
    }
    if (!Engine::Load()) {
      aSdk->logger->Error(aHandle, "an engine address is missing, so World Builder's navmesh plugin stays off");
      return true;
    }
    if (!Collision::Load()) {
      aSdk->logger->Warn(aHandle, "collision flags are only seen once exported: an engine address is missing");
    }
    if (!Switched::Load(aSdk, aHandle)) {
      aSdk->logger->Warn(aHandle, "Scan cannot tell which gaps are there on purpose: the loading of a world could not be hooked");
    }
    AddPostRegisterCallback(&RegisterNatives);
    if (Draw::Load(aSdk, aHandle)) {
      AddPostRegisterCallback(&Draw::RegisterNatives);
    }
  }
  return true;
}

RED4EXT_C_EXPORT void RED4EXT_CALL Query(RED4ext::v1::PluginInfo *aInfo) {
  aInfo->name = L"WorldBuilderNavmesh";
  aInfo->author = L"Spuddeh";
  aInfo->version = RED4EXT_V1_SEMVER(0, 1, 0);
  // The plugin checks the game version itself and stays off on any build but 2.5 and 2.51 (2.5.1).
  aInfo->runtime = RED4EXT_V1_RUNTIME_VERSION_INDEPENDENT;
  aInfo->sdk = RED4EXT_V1_SDK_VERSION_CURRENT;
}

RED4EXT_C_EXPORT std::uint32_t RED4EXT_CALL Supports() { return RED4EXT_API_VERSION_1; }