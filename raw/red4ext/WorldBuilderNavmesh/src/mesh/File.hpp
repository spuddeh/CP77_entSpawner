// The parts of a game file, as it lies in an archive. No game or SDK dependency, so it builds and tests anywhere.
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace meshfile {

// A block of data behind a file's objects.
struct Block {
  uint32_t offset = 0;   // from the start of the file
  uint32_t diskSize = 0; // as it is stored
  uint32_t size = 0;     // unpacked
};

// Reads the table of blocks from a file's main part, unpacked.
bool Blocks(const uint8_t *aData, size_t aSize, std::vector<Block> &aOut, std::string &aError);

// Unpacks one stream: answers how many bytes it wrote.
using Unpacker = int64_t (*)(const uint8_t *aIn, int64_t aInSize, uint8_t *aOut, int64_t aOutSize);

// What stored bytes are once unpacked. Those that are not packed are copied.
bool Unpack(const uint8_t *aData, size_t aSize, size_t aUnpacked, Unpacker aUnpacker, std::vector<uint8_t> &aOut, std::string &aError);

} // namespace meshfile
