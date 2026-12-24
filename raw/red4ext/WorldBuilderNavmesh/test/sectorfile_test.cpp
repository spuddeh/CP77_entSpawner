// Reads sectors and writes what they hold, one line a thing: sectorfile_test <oo2ext_7_win64.dll> <folder> <out>
// Each file in the folder is a sector as it is stored, behind the stored and unpacked size of its main part.
#include "mesh/File.hpp"
#include "world/Sector.hpp"

#include <windows.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <mutex>
#include <thread>

namespace {
using Decompress_t = int64_t (*)(const void *, int64_t, void *, int64_t, int, int, int, void *, int64_t, void *, void *, void *, int64_t, int);
Decompress_t s_decompress = nullptr;

int64_t Unpack(const uint8_t *aIn, int64_t aInSize, uint8_t *aOut, int64_t aOutSize) {
  return s_decompress(aIn, aInSize, aOut, aOutSize, 1, 0, 0, nullptr, 0, nullptr, nullptr, nullptr, 0, 3);
}

struct Stored {
  std::vector<uint8_t> bytes, main;
  std::vector<meshfile::Block> blocks;
  uint32_t mainStored = 0;
};

bool ReadBlock(void *aContext, size_t aIndex, std::vector<uint8_t> &aOut, std::string &aError) {
  const auto &file = *static_cast<Stored *>(aContext);
  if (aIndex >= file.blocks.size()) {
    aError = "no such block";
    return false;
  }
  const auto &block = file.blocks[aIndex];
  const size_t at = 8 + size_t{file.mainStored} + block.offset - file.main.size();
  if (block.offset < file.main.size() || at > file.bytes.size() || block.diskSize > file.bytes.size() - at) {
    aError = "a block outside the file";
    return false;
  }
  return meshfile::Unpack(&file.bytes[at], block.diskSize, block.size, &Unpack, aOut, aError);
}
} // namespace

int main(int argc, char **argv) {
  if (argc != 4) {
    return 2;
  }
  s_decompress = reinterpret_cast<Decompress_t>(GetProcAddress(LoadLibraryExA(argv[1], nullptr, LOAD_WITH_ALTERED_SEARCH_PATH), "OodleLZ_Decompress"));
  if (!s_decompress) {
    printf("fail no unpacker\n");
    return 1;
  }
  std::vector<std::filesystem::path> files;
  for (const auto &entry : std::filesystem::directory_iterator(argv[2])) {
    files.push_back(entry.path());
  }
  FILE *out = nullptr;
  if (fopen_s(&out, argv[3], "wb") != 0) {
    return 1;
  }
  std::atomic<size_t> next{0}, items{0}, failed{0}, cutRead{0};
  std::atomic<long long> spent{0};
  std::mutex lock;
  const auto work = [&] {
    for (size_t i; (i = next++) < files.size();) {
      Stored file;
      std::ifstream in(files[i], std::ios::binary);
      file.bytes.assign(std::istreambuf_iterator<char>(in), {});
      uint32_t sizes[2] = {};
      std::string error = "short";
      sectorfile::Sector sector;
      bool ok = file.bytes.size() > 8;
      const auto start = std::chrono::steady_clock::now();
      if (ok) {
        std::memcpy(sizes, file.bytes.data(), 8);
        file.mainStored = sizes[0];
        ok = sizes[0] <= file.bytes.size() - 8 && meshfile::Unpack(&file.bytes[8], sizes[0], sizes[1], &Unpack, file.main, error) &&
             meshfile::Blocks(file.main.data(), file.main.size(), file.blocks, error) &&
             sectorfile::Read(file.main.data(), file.main.size(), true, &ReadBlock, &file, sector, error);
      }
      spent += std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - start).count();
      std::string text;
      std::vector<sectorfile::Listed> listed;
      size_t total = 0;
      if (std::string why; !ok && sectorfile::ReadBlock(file.main.data(), file.main.size(), listed, total, why)) {
        ok = true;
        printf("block %s lists %zu, with something switched %zu\n", files[i].stem().string().c_str(), total, listed.size());
        for (const auto &s : listed) {
          char line[200];
          snprintf(line, sizeof(line), "L %llu %d %.9g %.9g %.9g %.9g %.9g %.9g", static_cast<unsigned long long>(s.path), s.quest, s.low[0], s.low[1],
                   s.low[2], s.high[0], s.high[1], s.high[2]);
          text += line;
          for (const auto &[range, variant] : s.names) {
            text += " " + std::to_string(range) + ":" + variant;
          }
          text += "\n";
        }
      }
      const std::string name = files[i].stem().string();
      for (const auto &item : sector.items) {
        char line[320];
        snprintf(line, sizeof(line), "%s %u %u %u %llu %.9g %.9g %.9g %.9g %.9g %.9g %.9g %.9g %.9g %.9g\n", name.c_str(), item.row, item.range, item.entity,
                 static_cast<unsigned long long>(item.file), item.at[0], item.at[1], item.at[2], item.turn[0], item.turn[1], item.turn[2],
                 item.turn[3], item.size[0], item.size[1], item.size[2]);
        text += line;
      }
      items += sector.items.size();
      // Cut short at any place it is turned down or read in part, and never read past its end.
      for (size_t part = 1; ok && part < 8; ++part) {
        const std::vector<uint8_t> cut(file.main.begin(), file.main.begin() + file.main.size() * part / 8);
        sectorfile::Sector none;
        std::string why;
        cutRead += sectorfile::Read(cut.data(), cut.size(), true, &ReadBlock, &file, none, why);
      }
      const std::lock_guard hold(lock);
      if (!ok) {
        ++failed;
        printf("fail %s: %s\n", name.c_str(), error.c_str());
      }
      fwrite(text.data(), 1, text.size(), out);
    }
  };
  std::vector<std::thread> threads;
  for (unsigned n = (std::max)(1U, std::thread::hardware_concurrency() / 2); n > 0; --n) {
    threads.emplace_back(work);
  }
  for (auto &thread : threads) {
    thread.join();
  }
  fclose(out);
  printf("files %zu failed %zu meshes %zu cut read %zu, %.2f s of work\n", files.size(), failed.load(), items.load(), cutRead.load(), spent.load() / 1e6);
  return failed == 0 ? 0 : 1;
}
