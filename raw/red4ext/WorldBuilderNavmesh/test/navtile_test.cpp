// Reads every tile buffer in a folder, writes it back and compares the bytes; then
// rebuilds the derived blocks and reports how each compares with the game's.
#include "../src/tile/Tile.hpp"

#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <string>
#include <vector>

namespace {

std::vector<uint8_t> ReadFile(const std::filesystem::path &aPath) {
  std::ifstream in(aPath, std::ios::binary);
  return {std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>()};
}

template <typename T> bool SameBlock(const std::vector<T> &a, const std::vector<T> &b) {
  return a.size() == b.size() && (a.empty() || std::memcmp(a.data(), b.data(), a.size() * sizeof(T)) == 0);
}

template <typename T> bool AllZero(const std::vector<T> &a) {
  const auto *bytes = reinterpret_cast<const uint8_t *>(a.data());
  for (size_t i = 0; i < a.size() * sizeof(T); ++i) {
    if (bytes[i] != 0) {
      return false;
    }
  }
  return true;
}

} // namespace

int main(int argc, char **argv) {
  if (argc < 2) {
    std::printf("usage: navtile_test <folder of tile .bin files>\n");
    return 2;
  }
  int tiles = 0, failed = 0;
  std::map<std::string, int> same; // derived block -> tiles where the rebuilt block equals the stored one
  std::map<int, int> areas, types, flags;
  int linksZero = 0, linkCountExact = 0, linkCountShort = 0, withDetailVerts = 0, rebuiltSound = 0, cutSound = 0, cutPolys = 0;

  for (const auto &entry : std::filesystem::directory_iterator(argv[1])) {
    if (entry.path().extension() != ".bin") {
      continue;
    }
    ++tiles;
    const std::string name = entry.path().filename().string();
    const std::vector<uint8_t> bytes = ReadFile(entry.path());
    navtile::Tile tile;
    std::string error;
    if (!navtile::Parse(bytes, tile, error)) {
      std::printf("FAIL parse  %s: %s\n", name.c_str(), error.c_str());
      ++failed;
      continue;
    }
    if (navtile::Serialize(tile) != bytes) {
      std::printf("FAIL bytes  %s: written tile differs from the file\n", name.c_str());
      ++failed;
      continue;
    }
    const int32_t needed = navtile::LinkCountFor(tile);
    const std::string fault = navtile::Validate(tile);
    if (!fault.empty()) {
      std::printf("FAIL check  %s: %s\n", name.c_str(), fault.c_str());
      ++failed;
      continue;
    }

    for (const navtile::Poly &p : tile.polys) {
      ++areas[p.Area()];
      ++types[p.Type()];
      ++flags[p.flags];
    }
    linksZero += AllZero(tile.links) ? 1 : 0;
    linkCountExact += tile.header.maxLinkCount == needed ? 1 : 0;
    linkCountShort += tile.header.maxLinkCount < needed ? 1 : 0;
    withDetailVerts += tile.detailVerts.empty() ? 0 : 1;

    navtile::Tile rebuilt = tile;
    navtile::BuildDerived(rebuilt);
    same["detail meshes"] += SameBlock(rebuilt.detailMeshes, tile.detailMeshes) ? 1 : 0;
    same["detail triangles"] += SameBlock(rebuilt.detailTris, tile.detailTris) ? 1 : 0;
    same["bounding-volume tree"] += SameBlock(rebuilt.bvNodes, tile.bvNodes) ? 1 : 0;
    const std::string rebuiltFault = navtile::Validate(rebuilt);
    if (!rebuiltFault.empty()) {
      std::printf("FAIL rebuilt %s: %s\n", name.c_str(), rebuiltFault.c_str());
      ++failed;
      continue;
    }
    navtile::Tile again;
    if (!navtile::Parse(navtile::Serialize(rebuilt), again, error)) {
      std::printf("FAIL rebuilt %s: does not read back: %s\n", name.c_str(), error.c_str());
      ++failed;
      continue;
    }
    ++rebuiltSound;

    // Cut the middle of the tile out and check what is left is still a sound tile.
    navtile::Tile cut = tile;
    const float midX = (tile.header.bmin[0] + tile.header.bmax[0]) / 2, midY = (tile.header.bmin[2] + tile.header.bmax[2]) / 2;
    const int32_t gone = navtile::CutPolys(cut, [&](const navtile::Tile &t, const navtile::Poly &p) {
      float x = 0, y = 0;
      for (int j = 0; j < p.vertCount; ++j) {
        x += t.verts[p.verts[j]].x / p.vertCount;
        y += t.verts[p.verts[j]].y / p.vertCount;
      }
      return (x - midX) * (x - midX) + (y - midY) * (y - midY) < 64.0F;
    });
    navtile::BuildDerived(cut);
    const std::string cutFault = navtile::Validate(cut);
    if (!cutFault.empty() || cut.polys.size() + static_cast<size_t>(gone) != tile.polys.size()) {
      std::printf("FAIL cut    %s: %s\n", name.c_str(), cutFault.c_str());
      ++failed;
      continue;
    }
    cutSound += 1;
    cutPolys += gone;
  }

  std::printf("tiles %d, read and written back byte-identical %d, failed %d\n", tiles, tiles - failed, failed);
  std::printf("link block all zero %d, link count equals the stock rule %d, below it %d, tiles with detail vertices %d\n",
              linksZero, linkCountExact, linkCountShort, withDetailVerts);
  std::printf("tiles whose rebuilt derived blocks pass the checks and read back: %d\n", rebuiltSound);
  std::printf("tiles still sound after an 8 m cut in the middle: %d (%d polygons cut)\n", cutSound, cutPolys);
  for (const auto &[block, count] : same) {
    std::printf("rebuilt %-22s equals stored in %d of %d\n", block.c_str(), count, tiles - failed);
  }
  std::printf("areas:");
  for (const auto &[k, v] : areas) {
    std::printf(" %d=%d", k, v);
  }
  std::printf("\ntypes:");
  for (const auto &[k, v] : types) {
    std::printf(" %d=%d", k, v);
  }
  std::printf("\nflags:");
  for (const auto &[k, v] : flags) {
    std::printf(" %d=%d", k, v);
  }
  std::printf("\n");
  return failed == 0 && tiles > 0 ? 0 : 1;
}
