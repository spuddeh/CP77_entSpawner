// The triangles of a mesh, from the buffer it is drawn from. No game or SDK dependency, so it builds and tests anywhere.
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace meshshape {

// One part of a mesh, as the buffer's header has it.
struct Part {
  uint32_t positionOffset = 0; // of the first point, from the start of the buffer
  uint32_t stride = 0;         // bytes from one point to the next
  uint32_t vertices = 0;
  uint32_t indexOffset = 0; // of the first index, from the start of the indices
  uint32_t indices = 0;
};

struct Buffer {
  const uint8_t *data = nullptr;
  size_t size = 0;
  uint32_t indexStart = 0; // where the indices start
  float scale[3] = {1, 1, 1};
  float offset[3] = {0, 0, 0};
};

// Adds a part's triangles to aOut, nine numbers each, in the mesh's own space. Points are four signed 16-bit numbers,
// as a share of the scale; indices are 16-bit. False, with the reason, when something lies outside the buffer.
bool Read(const Buffer &aBuffer, const Part &aPart, std::vector<float> &aOut, std::string &aError);

} // namespace meshshape
