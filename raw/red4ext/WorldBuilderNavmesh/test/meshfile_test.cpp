// Unpacks one block of a game file: meshfile_test <oo2ext_7_win64.dll> <file> <unpacked size> <out>
#include "mesh/File.hpp"

#include <windows.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>

namespace {
using Decompress_t = int64_t (*)(const void *, int64_t, void *, int64_t, int, int, int, void *, int64_t, void *, void *, void *, int64_t, int);
Decompress_t s_decompress = nullptr;

using MemoryNeeded_t = int64_t (*)(int, int64_t);
MemoryNeeded_t s_memoryNeeded = nullptr;

// As in the game: the library may not ask for memory of its own.
void *NoMemory(int64_t, int32_t) {
  printf("fail the unpacker asked for memory\n");
  std::exit(1);
}

int64_t Unpack(const uint8_t *aIn, int64_t aInSize, uint8_t *aOut, int64_t aOutSize) {
  const auto decompress = s_decompress;
  const auto memoryNeeded = s_memoryNeeded;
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
} // namespace

int main(int argc, char **argv) {
  if (argc != 5) {
    return 2;
  }
  s_decompress = reinterpret_cast<Decompress_t>(GetProcAddress(LoadLibraryExA(argv[1], nullptr, LOAD_WITH_ALTERED_SEARCH_PATH), "OodleLZ_Decompress"));
  s_memoryNeeded = reinterpret_cast<MemoryNeeded_t>(GetProcAddress(GetModuleHandleA(argv[1]), "OodleLZDecoder_MemorySizeNeeded"));
  using SetAllocators_t = void (*)(void *(*)(int64_t, int32_t), void (*)(void *));
  if (const auto set = reinterpret_cast<SetAllocators_t>(GetProcAddress(GetModuleHandleA(argv[1]), "OodleCore_Plugins_SetAllocators"))) {
    set(&NoMemory, [](void *) {});
  }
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
