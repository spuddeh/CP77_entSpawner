// Unpacks one block of a game file: meshfile_test <oo2ext_7_win64.dll> <file> <unpacked size> <out>
#include "mesh/File.hpp"

#include <windows.h>

#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>

namespace {
using Decompress_t = int64_t (*)(const void *, int64_t, void *, int64_t, int, int, int, void *, int64_t, void *, void *, void *, int64_t, int);
Decompress_t s_decompress = nullptr;

int64_t Unpack(const uint8_t *aIn, int64_t aInSize, uint8_t *aOut, int64_t aOutSize) {
  return s_decompress(aIn, aInSize, aOut, aOutSize, 1, 0, 0, nullptr, 0, nullptr, nullptr, nullptr, 0, 3);
}
} // namespace

int main(int argc, char **argv) {
  if (argc != 5) {
    return 2;
  }
  s_decompress = reinterpret_cast<Decompress_t>(GetProcAddress(LoadLibraryA(argv[1]), "OodleLZ_Decompress"));
  if (!s_decompress) {
    printf("fail no unpacker\n");
    return 1;
  }
  std::ifstream in(argv[2], std::ios::binary);
  const std::vector<char> bytes((std::istreambuf_iterator<char>(in)), {});
  const auto *data = reinterpret_cast<const uint8_t *>(bytes.data());
  const size_t size = std::strtoul(argv[3], nullptr, 10);
  std::vector<meshfile::Block> blocks;
  std::vector<uint8_t> out;
  std::string error;
  if (!meshfile::Blocks(data, bytes.size(), blocks, error)) {
    printf("fail %s\n", error.c_str());
    return 1;
  }
  int matches = 0;
  const meshfile::Block *found = nullptr;
  for (const auto &block : blocks) {
    if (block.size == size) {
      found = found ? found : &block;
      ++matches;
    }
  }
  if (!found || found->offset > bytes.size() || found->diskSize > bytes.size() - found->offset) {
    printf("fail no block of %zu in %zu blocks\n", size, blocks.size());
    return 1;
  }
  if (!meshfile::Unpack(data + found->offset, found->diskSize, found->size, &Unpack, out, error)) {
    printf("fail %s\n", error.c_str());
    return 1;
  }
  // Cut short, it is turned down.
  std::vector<uint8_t> cut;
  if (meshfile::Blocks(data, 100, blocks, error)) {
    printf("fail a cut file was read\n");
    return 1;
  }
  std::ofstream(argv[4], std::ios::binary).write(reinterpret_cast<const char *>(out.data()), out.size());
  printf("ok blocks %zu matches %d packed %d\n", blocks.size(), matches, found->diskSize != found->size);
  return 0;
}
