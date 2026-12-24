#include "Sector.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <string_view>
#include <unordered_map>

namespace sectorfile {

namespace {

constexpr uint32_t kFile = 0x57325243; // "CR2W"
// The layouts of a sector that game 2.5 and 2.51 read: their own, and the one of game 2.3, which many mods have.
constexpr uint32_t kVersion = 68, kOldVersion = 62;
constexpr size_t kHeader = 40, kTable = 12, kTables = 10;
enum Table { kStrings, kNames, kImports, kProperties, kObjects };
constexpr size_t kNameRow = 8, kImportRow = 8, kObjectRow = 24;
// A row of the sector's nodes, and where its parts are.
constexpr size_t kRow = 144, kRowSize = 32, kRowBits = 112, kRowEntry = 128, kOldRowBits = 120;
constexpr uint64_t kNodeMask = 0x7FFFF, kOldNodeMask = 0xFFFFF;
// A number for a block of data has this bit set. One without it is a size, with the data right behind.
constexpr uint32_t kIsBlock = 0x80000000;

// Reads in order, and gives zeros once it is past the end.
class Cursor {
public:
  Cursor(const uint8_t *aData, size_t aSize) : m_data(aData), m_size(aSize) {}

  bool Ok() const { return m_ok; }
  size_t Left() const { return m_size - m_at; }
  const uint8_t *Here() const { return m_data + m_at; }

  const uint8_t *Take(size_t aSize) {
    if (!m_ok || aSize > Left()) {
      m_ok = false;
      return nullptr;
    }
    const uint8_t *at = m_data + m_at;
    m_at += aSize;
    return at;
  }

  template <typename T> T Get() {
    T value{};
    if (const uint8_t *at = Take(sizeof(T))) {
      std::memcpy(&value, at, sizeof(T));
    }
    return value;
  }

  // A number of one to five bytes: the first holds the sign and six bits, the others seven.
  int64_t Packed() {
    const uint8_t first = Get<uint8_t>();
    int64_t value = first & 0x3F;
    bool more = (first & 0x40) != 0;
    for (int shift = 6; more && shift < 34; shift += 7) {
      const uint8_t next = Get<uint8_t>();
      value |= static_cast<int64_t>(next & 0x7F) << shift;
      more = (next & 0x80) != 0;
    }
    return (first & 0x80) != 0 ? -value : value;
  }

private:
  const uint8_t *m_data;
  size_t m_size, m_at = 0;
  bool m_ok = true;
};

struct Place {
  float at[3] = {}, turn[4] = {0, 0, 0, 1};
};

class File {
public:
  bool Open(const uint8_t *aData, size_t aSize) {
    m_data = aData;
    m_size = aSize;
    if (!aData || aSize < kHeader + kTable * kTables) {
      return false;
    }
    uint32_t magic;
    std::memcpy(&magic, aData, sizeof(magic));
    return magic == kFile && Fits(kStrings, 1) && Fits(kNames, kNameRow) && Fits(kImports, kImportRow) && Fits(kObjects, kObjectRow);
  }

  uint32_t Count(Table aTable) const { return Number(kHeader + kTable * aTable + 4); }

  std::string_view Name(uint32_t aIndex) const { return aIndex < Count(kNames) ? Text(Number(Row(kNames, aIndex, kNameRow))) : std::string_view{}; }

  // The path another file is named by, counted from 1.
  std::string_view ImportPath(uint32_t aIndex) const {
    return aIndex == 0 || aIndex > Count(kImports) ? std::string_view{} : Text(Number(Row(kImports, aIndex - 1, kImportRow)));
  }

  // The number that path stands for.
  uint64_t Import(uint32_t aIndex) const {
    const std::string_view path = ImportPath(aIndex);
    return path.empty() ? 0 : PathNumber(path.data(), path.size());
  }

  bool Object(uint32_t aIndex, std::string_view &aType, Cursor &aOut) const {
    if (aIndex >= Count(kObjects)) {
      return false;
    }
    const size_t row = Row(kObjects, aIndex, kObjectRow);
    const size_t size = Number(row + 8), offset = Number(row + 12);
    if (offset > m_size || size > m_size - offset) {
      return false;
    }
    aType = Name(Number(row) & 0xFFFF);
    aOut = Cursor(m_data + offset, size);
    return true;
  }

  // Goes through an object's properties, and leaves the cursor behind them.
  template <typename F> bool Properties(Cursor &aCursor, F &&aEach) const {
    aCursor.Take(1);
    while (aCursor.Ok()) {
      const uint16_t name = aCursor.Get<uint16_t>();
      if (name == 0) {
        return aCursor.Ok();
      }
      aCursor.Get<uint16_t>(); // its type
      const uint32_t size = aCursor.Get<uint32_t>();
      const uint8_t *data = size >= 4 ? aCursor.Take(size - 4) : nullptr;
      if (!data) {
        return false;
      }
      aEach(Name(name), Cursor(data, size - 4));
    }
    return false;
  }

private:
  uint32_t Number(size_t aAt) const {
    uint32_t value;
    std::memcpy(&value, m_data + aAt, sizeof(value));
    return value;
  }

  size_t Row(Table aTable, uint32_t aIndex, size_t aRow) const { return Number(kHeader + kTable * aTable) + size_t{aIndex} * aRow; }

  bool Fits(Table aTable, size_t aRow) const {
    const size_t offset = Number(kHeader + kTable * aTable);
    return offset <= m_size && Count(aTable) <= (m_size - offset) / aRow;
  }

  std::string_view Text(uint32_t aOffset) const {
    const size_t size = Count(kStrings);
    if (aOffset >= size) {
      return {};
    }
    const char *text = reinterpret_cast<const char *>(m_data) + Number(kHeader + kTable * kStrings) + aOffset;
    return {text, strnlen(text, size - aOffset)};
  }

  const uint8_t *m_data = nullptr;
  size_t m_size = 0;
};

// What a node says of its meshes.
struct Node {
  bool read = false, whole = true, entity = false;
  std::vector<uint64_t> files;  // one for each entry of a node that holds many
  std::vector<Place> places;    // from each of its rows, for one that is a group
};

// Not things with a mesh that nothing walks into. Nor bent ones: their mesh is straight, and the bend is kept elsewhere.
bool IsSolid(std::string_view aType) {
  constexpr std::string_view kNot[] = {"worldCookedStaticDecalNode", "worldStaticOccluderMeshNode", "worldInstancedOccluderNode",
                                       "worldClothMeshNode",         "worldWaterPatchNode",         "worldFoliageNode"};
  // Those named after a proxy stand in for the real thing far away.
  return std::find(std::begin(kNot), std::end(kNot), aType) == std::end(kNot) && aType.find("Proxy") == std::string_view::npos;
}

// Reads the numbers of a point or a turn.
void Numbers(const File &aFile, Cursor aData, const std::string_view (&aNames)[4], float *aOut, int aMost) {
  aFile.Properties(aData, [&](std::string_view name, Cursor value) {
    for (int n = 0; n < aMost; ++n) {
      if (name == aNames[n]) {
        aOut[n] = value.Get<float>();
      }
    }
  });
}

std::vector<Place> Places(const File &aFile, Cursor aData) {
  std::vector<Place> places;
  const uint32_t count = aData.Get<uint32_t>();
  for (uint32_t i = 0; i < count && aData.Ok(); ++i) {
    Place place;
    const bool whole = aFile.Properties(aData, [&](std::string_view name, Cursor value) {
      if (name == "position") {
        Numbers(aFile, value, {"X", "Y", "Z", "W"}, place.at, 3);
      } else if (name == "orientation") {
        Numbers(aFile, value, {"i", "j", "k", "r"}, place.turn, 4);
      }
    });
    if (!whole) {
      break;
    }
    places.push_back(place);
  }
  return places;
}

void ReadNode(const File &aFile, uint32_t aObject, Node &aOut) {
  aOut.read = true;
  std::string_view type;
  Cursor data(nullptr, 0);
  if (!aFile.Object(aObject, type, data)) {
    aOut.whole = false;
    return;
  }
  if (!IsSolid(type)) {
    return;
  }
  uint64_t mesh = 0, entity = 0;
  aOut.whole = aFile.Properties(data, [&](std::string_view name, Cursor value) {
    if (name == "mesh" || (name == "staticMesh" && mesh == 0)) {
      mesh = aFile.Import(value.Get<uint16_t>());
    } else if (name == "entityTemplate") {
      entity = aFile.Import(value.Get<uint16_t>());
    } else if (name == "instanceTransforms") {
      aOut.places = Places(aFile, value);
    }
  });
  // How long an entry is, for the nodes that hold many meshes. Each starts with its mesh.
  const size_t entry = type == "worldCookedStaticMeshNode" ? 33 : 0;
  if (entry == 0) {
    aOut.entity = entity != 0;
    if (aOut.entity || mesh != 0) {
      aOut.files.push_back(aOut.entity ? entity : mesh);
    }
    return;
  }
  if (aOut.whole) {
    const int64_t size = data.Packed();
    for (int64_t n = 0; n < size / static_cast<int64_t>(entry) && data.Ok(); ++n) {
      Cursor one(data.Take(entry), entry);
      if (data.Ok()) {
        aOut.files.push_back(one.Get<uint64_t>());
      }
    }
  }
}

void Turn(const float aTurn[4], const float aPoint[3], float aOut[3]) {
  const float *q = aTurn, *p = aPoint;
  const float t[3] = {2 * (q[1] * p[2] - q[2] * p[1]), 2 * (q[2] * p[0] - q[0] * p[2]), 2 * (q[0] * p[1] - q[1] * p[0])};
  aOut[0] = p[0] + q[3] * t[0] + q[1] * t[2] - q[2] * t[1];
  aOut[1] = p[1] + q[3] * t[1] + q[2] * t[0] - q[0] * t[2];
  aOut[2] = p[2] + q[3] * t[2] + q[0] * t[1] - q[1] * t[0];
}

// The item of one of the places a node is in.
Item Placed(const Item &aRow, const Place &aPlace) {
  Item item = aRow;
  const float scaled[3] = {aPlace.at[0] * aRow.size[0], aPlace.at[1] * aRow.size[1], aPlace.at[2] * aRow.size[2]};
  float moved[3];
  Turn(aRow.turn, scaled, moved);
  for (int i = 0; i < 3; ++i) {
    item.at[i] = aRow.at[i] + moved[i];
  }
  const float *a = aRow.turn, *b = aPlace.turn;
  item.turn[0] = a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1];
  item.turn[1] = a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0];
  item.turn[2] = a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3];
  item.turn[3] = a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2];
  return item;
}

} // namespace

uint64_t PathNumber(const char *aText, size_t aSize) {
  uint64_t number = 0xCBF29CE484222325;
  for (size_t i = 0; i < aSize; ++i) {
    char c = aText[i];
    c = c == '/' ? '\\' : c >= 'A' && c <= 'Z' ? static_cast<char>(c + 32) : c;
    number = (number ^ static_cast<uint8_t>(c)) * 0x100000001B3;
  }
  return number;
}

bool Read(const uint8_t *aData, size_t aSize, bool aAll, BlockReader aBlock, void *aContext, Sector &aOut, std::string &aError) {
  aOut = {};
  File file;
  std::string_view type;
  Cursor data(nullptr, 0);
  if (!file.Open(aData, aSize) || !file.Object(0, type, data) || type != "worldStreamingSector") {
    aError = "not a sector";
    return false;
  }
  if (!file.Properties(data, [](std::string_view, Cursor) {})) {
    aError = "its properties do not end";
    return false;
  }
  const uint32_t version = data.Get<uint32_t>();
  const bool old = version == kOldVersion;
  if (version != kVersion && !old) {
    aError = "sector version " + std::to_string(version);
    return false;
  }
  data.Get<uint32_t>(); // the size of what follows
  std::vector<uint8_t> rows;
  const uint32_t block = data.Get<uint32_t>();
  if (block > kIsBlock) {
    if (!aBlock(aContext, (block ^ kIsBlock) - 1, rows, aError)) {
      aError = "nodes: " + aError;
      return false;
    }
  } else if (block < kIsBlock && block > 0) {
    if (const uint8_t *at = data.Take(block)) {
      rows.assign(at, at + block);
    }
  }
  const int64_t nodes = data.Packed();
  if (nodes < 0 || static_cast<uint64_t>(nodes) > data.Left() / 4) {
    aError = "more nodes than its size";
    return false;
  }
  std::vector<uint32_t> objects;
  for (int64_t i = 0; i < nodes; ++i) {
    objects.push_back(data.Get<uint32_t>());
  }
  const int64_t refs = data.Packed();
  for (int64_t i = 0; i < refs && data.Ok(); ++i) {
    // Letters of two bytes when it is above zero, of one below.
    const int64_t size = data.Packed();
    data.Take(static_cast<size_t>(size > 0 ? size * 2 : -size));
  }
  const int64_t ranges = data.Packed();
  std::vector<uint32_t> starts;
  for (int64_t i = 0; i < ranges && data.Ok(); ++i) {
    starts.push_back(data.Get<uint32_t>());
  }
  if (!data.Ok() || rows.size() % kRow != 0) {
    aError = "it ends too soon";
    return false;
  }

  aOut.rows = static_cast<uint32_t>(rows.size() / kRow);
  std::vector<Node> read(objects.size());
  const auto nodeOf = [&](uint32_t row) {
    uint64_t bits;
    std::memcpy(&bits, &rows[row * kRow + (old ? kOldRowBits : kRowBits)], sizeof(bits));
    return static_cast<size_t>(bits & (old ? kOldNodeMask : kNodeMask));
  };
  for (uint32_t row = 0; row < aOut.rows; ++row) {
    const size_t index = nodeOf(row);
    if (index >= read.size()) {
      continue;
    }
    Node &node = read[index];
    const auto range = std::upper_bound(starts.begin(), starts.end(), row) - starts.begin() - 1;
    if (!aAll && range <= 0) {
      continue;
    }
    if (!node.read && objects[index] > 0) {
      ReadNode(file, objects[index] - 1, node);
    }
    if (!node.whole) {
      aOut = {};
      aError = "a node it holds is cut short";
      return false;
    }
    if (node.files.empty()) {
      continue;
    }
    const uint8_t *from = &rows[row * kRow];
    uint32_t entry = 0;
    if (!old) {
      std::memcpy(&entry, from + kRowEntry, sizeof(entry));
    }
    Item item;
    item.row = row;
    item.range = static_cast<uint16_t>((std::max)(range, decltype(range){0}));
    item.entity = node.entity;
    item.file = node.files.size() == 1 ? node.files[0] : entry < node.files.size() ? node.files[entry] : 0;
    std::memcpy(item.at, from, sizeof(item.at));
    std::memcpy(item.turn, from + 16, sizeof(item.turn));
    std::memcpy(item.size, from + kRowSize, sizeof(item.size));
    if (item.file == 0) {
      continue;
    }
    if (node.places.empty()) {
      aOut.items.push_back(item);
      continue;
    }
    for (const Place &place : node.places) {
      aOut.items.push_back(Placed(item, place));
    }
  }
  return true;
}

bool ReadBlock(const uint8_t *aData, size_t aSize, std::vector<Listed> &aOut, size_t &aTotal, std::string &aError) {
  File file;
  std::string_view type;
  Cursor data(nullptr, 0);
  aTotal = 0;
  if (!file.Open(aData, aSize) || !file.Object(0, type, data) || type != "worldStreamingBlock") {
    aError = "not a block";
    return false;
  }
  bool whole = true;
  const auto variants = [&](Cursor list, Listed &sector) {
    const uint32_t count = list.Get<uint32_t>();
    for (uint32_t i = 0; i < count && whole; ++i) {
      uint32_t range = 0;
      std::string text;
      whole = file.Properties(list, [&](std::string_view name, Cursor value) {
        if (name == "rangeIndex") {
          range = value.Get<uint32_t>();
        } else if (name == "name") {
          text = file.Name(value.Get<uint16_t>());
        }
      });
      sector.names.push_back({range, std::move(text)});
    }
  };
  const bool ends = file.Properties(data, [&](std::string_view list, Cursor sectors) {
    if (list != "descriptors") {
      return;
    }
    const uint32_t count = sectors.Get<uint32_t>();
    for (; aTotal < count && whole; ++aTotal) {
      Listed sector;
      uint16_t path = 0;
      const bool read = file.Properties(sectors, [&](std::string_view name, Cursor value) {
        if (name == "data") {
          path = value.Get<uint16_t>();
        } else if (name == "category") {
          sector.quest = file.Name(value.Get<uint16_t>()) == "Quest";
        } else if (name == "variants") {
          variants(value, sector);
        } else if (name == "streamingBox") {
          file.Properties(value, [&](std::string_view side, Cursor corner) {
            if (side == "Min" || side == "Max") {
              Numbers(file, corner, {"X", "Y", "Z", "W"}, side == "Min" ? sector.low : sector.high, 3);
            }
          });
        }
      });
      whole = whole && read;
      if (whole && (sector.quest || !sector.names.empty())) {
        sector.path = file.Import(path);
        aOut.push_back(std::move(sector));
      }
    }
  });
  if (!ends || !whole) {
    aError = "a sector it lists is cut short";
    return false;
  }
  return true;
}

bool MeshBox(const uint8_t *aData, size_t aSize, float aLow[3], float aHigh[3]) {
  File file;
  std::string_view type;
  Cursor data(nullptr, 0);
  if (!file.Open(aData, aSize) || !file.Object(0, type, data) || type != "CMesh") {
    return false;
  }
  bool found = false;
  file.Properties(data, [&](std::string_view name, Cursor value) {
    if (name != "boundingBox") {
      return;
    }
    found = file.Properties(value, [&](std::string_view side, Cursor corner) {
      if (side == "Min" || side == "Max") {
        Numbers(file, corner, {"X", "Y", "Z", "W"}, side == "Min" ? aLow : aHigh, 3);
      }
    });
  });
  return found && aLow[0] <= aHigh[0] && aLow[1] <= aHigh[1] && aLow[2] <= aHigh[2];
}

bool IsSeen(const uint8_t *aData, size_t aSize) {
  File file;
  if (!file.Open(aData, aSize)) {
    return false;
  }
  for (uint32_t i = 1; i <= file.Count(kImports); ++i) {
    const std::string_view path = file.ImportPath(i);
    const std::string_view end = path.substr((std::min)(path.size(), path.rfind('.')));
    if (end == ".mesh" || end == ".w2mesh" || end == ".app") {
      return true;
    }
  }
  return false;
}

} // namespace sectorfile
