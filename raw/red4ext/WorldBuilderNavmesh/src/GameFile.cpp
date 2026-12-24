// A file of the game's or a mod's, read from its archive.
#include "GameFile.hpp"

#include <RED4ext/RED4ext.hpp>
#include <RED4ext/ResourceDepot.hpp>

#include <windows.h>

#include <algorithm>
#include <cstdlib>
#include <malloc.h>
#include <memory>
#include <string_view>

namespace {

// The layouts below are the same in game 2.5 and 2.51.
//
// How the depot's RequestResource is asked for a file, as the engine asks when it only wants to read one.
struct RequestOptions {
  int32_t unk00 = -1;
  void *unk08 = nullptr;
  bool unk10 = true;
};
static_assert(sizeof(RequestOptions) == 0x18);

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

using Decompress_t = int64_t (*)(const void *, int64_t, void *, int64_t, int, int, int, void *, int64_t, void *, void *, void *, int64_t, int);
// How much memory unpacking to a size takes, for any kind of stream.
using MemoryNeeded_t = int64_t (*)(int, int64_t);

constexpr uint32_t kPage = 4096;
// Nothing that is read here comes near this.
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

} // namespace

struct GameFile::Stored {
  RED4ext::SharedPtr<Source> source;
};

GameFile::GameFile() = default;
GameFile::~GameFile() = default;

RED4ext::ResourcePath GameFile::PathOf(const char *aPath) {
  const std::string_view text = aPath;
  if (!text.empty() && text.find_first_not_of("0123456789") == std::string_view::npos) {
    return RED4ext::ResourcePath(std::strtoull(aPath, nullptr, 10));
  }
  return RED4ext::ResourcePath(aPath);
}

bool GameFile::Open(RED4ext::ResourcePath aPath, std::string &aError) {
  m_main.clear();
  m_blocks.clear();
  m_stored = std::make_unique<Stored>();
  auto *depot = RED4ext::ResourceDepot::Get();
  if (!depot) {
    aError = "no depot";
    return false;
  }
  // It finds a file as the game does, in the game's archives and in those of mods.
  RequestOptions options;
  depot->RequestResource(&m_stored->source, aPath, reinterpret_cast<int32_t *>(&options));
  if (!m_stored->source) {
    aError = "no such file";
    return false;
  }
  Pages stored;
  m_diskSize = m_stored->source->GetSizeOnDisk();
  const ReadSizes sizes = m_stored->source->GetReadSizes(0, m_diskSize);
  if (!ReadStored(*m_stored->source, 0, m_diskSize, stored, aError) ||
      !meshfile::Unpack(stored.get(), m_diskSize, (std::max)(sizes.size, m_diskSize), &UnpackWithGame, m_main, aError)) {
    aError = "main part, " + std::to_string(m_diskSize) + " of " + std::to_string(sizes.size) + ": " + aError;
    return false;
  }
  return meshfile::Blocks(m_main.data(), m_main.size(), m_blocks, aError);
}

bool GameFile::Block(size_t aIndex, std::vector<uint8_t> &aOut, std::string &aError) const {
  if (!m_stored || !m_stored->source || aIndex >= m_blocks.size()) {
    aError = "no such block";
    return false;
  }
  const meshfile::Block &block = m_blocks[aIndex];
  Pages stored;
  if (!ReadStored(*m_stored->source, block.offset, block.diskSize, stored, aError) ||
      !meshfile::Unpack(stored.get(), block.diskSize, block.size, &UnpackWithGame, aOut, aError)) {
    aError = "block " + std::to_string(aIndex) + ": " + aError;
    return false;
  }
  return true;
}
