#include "Shape.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <utility>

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

Shape Make(std::vector<float> aTriangles) {
  Shape shape;
  shape.triangles = std::move(aTriangles);
  if (shape.triangles.empty()) {
    return shape;
  }
  for (int axis = 0; axis < 3; ++axis) {
    shape.low[axis] = shape.high[axis] = shape.triangles[axis];
    for (size_t i = axis; i < shape.triangles.size(); i += 3) {
      shape.low[axis] = (std::min)(shape.low[axis], shape.triangles[i]);
      shape.high[axis] = (std::max)(shape.high[axis], shape.triangles[i]);
    }
  }
  return shape;
}

namespace {

bool MeetsBox(const Shape &aShape, const float aOrigin[3], const float aDirection[3]) {
  constexpr float kRoom = 0.001F;
  float enter = 0.0F, leave = (std::numeric_limits<float>::max)();
  for (int axis = 0; axis < 3; ++axis) {
    const float low = aShape.low[axis] - kRoom - aOrigin[axis], high = aShape.high[axis] + kRoom - aOrigin[axis];
    if (aDirection[axis] == 0.0F) {
      if (low > 0.0F || high < 0.0F) {
        return false;
      }
      continue;
    }
    const float a = low / aDirection[axis], b = high / aDirection[axis];
    enter = (std::max)(enter, (std::min)(a, b));
    leave = (std::min)(leave, (std::max)(a, b));
  }
  return enter <= leave;
}

} // namespace

float Cast(const Shape &aShape, const float aOrigin[3], const float aDirection[3]) {
  if (aShape.triangles.empty() || !MeetsBox(aShape, aOrigin, aDirection)) {
    return -1.0F;
  }
  float best = -1.0F;
  const float *d = aDirection;
  for (size_t i = 0; i + 8 < aShape.triangles.size(); i += 9) {
    const float *a = aShape.triangles.data() + i;
    const float e1[3] = {a[3] - a[0], a[4] - a[1], a[5] - a[2]};
    const float e2[3] = {a[6] - a[0], a[7] - a[1], a[8] - a[2]};
    const float p[3] = {d[1] * e2[2] - d[2] * e2[1], d[2] * e2[0] - d[0] * e2[2], d[0] * e2[1] - d[1] * e2[0]};
    const float area = e1[0] * p[0] + e1[1] * p[1] + e1[2] * p[2];
    if (area == 0.0F) {
      continue;
    }
    // Shares of a small triangle and a stretched ray can be tiny, so they are compared as shares and not against a fixed size.
    const float one = 1.0F / area;
    const float s[3] = {aOrigin[0] - a[0], aOrigin[1] - a[1], aOrigin[2] - a[2]};
    const float u = (s[0] * p[0] + s[1] * p[1] + s[2] * p[2]) * one;
    if (!(u >= -1e-5F && u <= 1.00001F)) {
      continue;
    }
    const float q[3] = {s[1] * e1[2] - s[2] * e1[1], s[2] * e1[0] - s[0] * e1[2], s[0] * e1[1] - s[1] * e1[0]};
    const float v = (d[0] * q[0] + d[1] * q[1] + d[2] * q[2]) * one;
    if (!(v >= -1e-5F && u + v <= 1.00001F)) {
      continue;
    }
    const float t = (e2[0] * q[0] + e2[1] * q[1] + e2[2] * q[2]) * one;
    if (std::isfinite(t) && t >= 0.0F && (best < 0.0F || t < best)) {
      best = t;
    }
  }
  return best;
}

} // namespace meshshape
