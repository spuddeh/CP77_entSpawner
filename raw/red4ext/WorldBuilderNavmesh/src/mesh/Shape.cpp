#include "Shape.hpp"

#include <algorithm>
#include <cstring>

namespace meshshape {

bool Read(const Buffer &aBuffer, const Part &aPart, std::vector<float> &aOut, std::string &aError) {
  constexpr size_t kPoint = 4 * sizeof(int16_t);
  if (!aBuffer.data || aPart.stride < kPoint || aPart.vertices == 0) {
    aError = "no points";
    return false;
  }
  const size_t lastPoint = static_cast<size_t>(aPart.positionOffset) + static_cast<size_t>(aPart.stride) * (aPart.vertices - 1) + kPoint;
  const size_t firstIndex = static_cast<size_t>(aBuffer.indexStart) + aPart.indexOffset;
  if (lastPoint > aBuffer.size || firstIndex + static_cast<size_t>(aPart.indices) * sizeof(uint16_t) > aBuffer.size) {
    aError = "outside the buffer";
    return false;
  }

  const size_t before = aOut.size();
  aOut.reserve(before + static_cast<size_t>(aPart.indices) * 3);
  for (uint32_t i = 0; i + 2 < aPart.indices; i += 3) {
    uint16_t corners[3];
    std::memcpy(corners, aBuffer.data + firstIndex + i * sizeof(uint16_t), sizeof(corners));
    for (const uint16_t corner : corners) {
      if (corner >= aPart.vertices) {
        aOut.resize(before);
        aError = "an index past the points";
        return false;
      }
      int16_t packed[3];
      std::memcpy(packed, aBuffer.data + aPart.positionOffset + static_cast<size_t>(aPart.stride) * corner, sizeof(packed));
      for (int axis = 0; axis < 3; ++axis) {
        aOut.push_back(std::max(packed[axis] / 32767.0F, -1.0F) * aBuffer.scale[axis] + aBuffer.offset[axis]);
      }
    }
  }
  return true;
}

} // namespace meshshape
