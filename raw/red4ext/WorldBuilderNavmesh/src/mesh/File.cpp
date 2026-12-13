#include "File.hpp"

#include <cstring>

namespace meshfile {

namespace {

uint32_t Number(const uint8_t *aAt) {
  uint32_t value;
  std::memcpy(&value, aAt, sizeof(value));
  return value;
}

constexpr uint32_t kFile = 0x57325243;   // "CR2W"
constexpr uint32_t kPacked = 0x4B52414B; // "KARK", then the size it unpacks to
constexpr size_t kPackedHeader = 8;
// After a header of 40 bytes come the tables: where each starts, its number of rows and a checksum. The blocks are the sixth.
constexpr size_t kHeader = 40, kTable = 12, kTables = 10, kBlocks = 5;
// A row: flags, index, offset, stored size, size, checksum.
constexpr size_t kRow = 24;
// No mesh comes near this.
constexpr size_t kMostUnpacked = size_t{512} << 20;

} // namespace

bool Blocks(const uint8_t *aData, size_t aSize, std::vector<Block> &aOut, std::string &aError) {
  aOut.clear();
  if (!aData || aSize < kHeader + kTable * kTables || Number(aData) != kFile) {
    aError = "not a game file";
    return false;
  }
  const uint8_t *table = aData + kHeader + kTable * kBlocks;
  const size_t offset = Number(table), rows = Number(table + 4);
  if (offset > aSize || rows > (aSize - offset) / kRow) {
    aError = "the table of blocks is outside the file";
    return false;
  }
  for (size_t i = 0; i < rows; ++i) {
    const uint8_t *row = aData + offset + i * kRow;
    aOut.push_back({Number(row + 8), Number(row + 12), Number(row + 16)});
  }
  return true;
}

bool Unpack(const uint8_t *aData, size_t aSize, size_t aUnpacked, Unpacker aUnpacker, std::vector<uint8_t> &aOut, std::string &aError) {
  if (!aData || aUnpacked == 0 || aUnpacked > kMostUnpacked) {
    aError = "no data";
    return false;
  }
  if (aSize >= kPackedHeader && Number(aData) == kPacked) {
    if (Number(aData + 4) != aUnpacked) {
      aError = "another size than its table says";
      return false;
    }
    aOut.resize(aUnpacked);
    if (!aUnpacker || aUnpacker(aData + kPackedHeader, static_cast<int64_t>(aSize - kPackedHeader), aOut.data(),
                                static_cast<int64_t>(aUnpacked)) != static_cast<int64_t>(aUnpacked)) {
      aOut.clear();
      aError = "it does not unpack";
      return false;
    }
    return true;
  }
  if (aSize < aUnpacked) {
    aError = "fewer bytes than its table says";
    return false;
  }
  aOut.assign(aData, aData + aUnpacked);
  return true;
}

} // namespace meshfile
