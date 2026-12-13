// Casts rays at a made-up flight of ten steps, 0.2 m high and 0.3 m deep, and times them on a big shape.
#include "mesh/Shape.hpp"

#include <chrono>
#include <cmath>
#include <cstdio>

namespace {

void Quad(std::vector<float> &aOut, const float (&a)[3], const float (&b)[3], const float (&c)[3], const float (&d)[3]) {
  for (const auto *corner : {&a, &b, &c, &a, &c, &d}) {
    aOut.insert(aOut.end(), *corner, *corner + 3);
  }
}

int s_failed = 0;
void Expect(const char *aWhat, float aGot, float aWant) {
  if (std::fabs(aGot - aWant) > 1e-4F) {
    printf("fail %s: %.5f, not %.5f\n", aWhat, aGot, aWant);
    ++s_failed;
  }
}

} // namespace

int main() {
  std::vector<float> steps;
  for (int i = 0; i < 10; ++i) {
    const float y = 0.3F * i, z = 0.2F * i;
    Quad(steps, {0, y, z}, {2, y, z}, {2, y, z + 0.2F}, {0, y, z + 0.2F});
    Quad(steps, {0, y, z + 0.2F}, {2, y, z + 0.2F}, {2, y + 0.3F, z + 0.2F}, {0, y + 0.3F, z + 0.2F});
  }
  const meshshape::Shape flight = meshshape::Make(steps);
  for (int i = 0; i < 10; ++i) {
    const float from[3] = {1, 0.3F * i + 0.15F, 5}, down[3] = {0, 0, -1};
    Expect("the top of a step", 5 - meshshape::Cast(flight, from, down), 0.2F * (i + 1));
    const float before[3] = {1, -1, 0.2F * i + 0.1F}, ahead[3] = {0, 1, 0};
    Expect("the front of a step", meshshape::Cast(flight, before, ahead) - 1, 0.3F * i);
  }
  const float from[3] = {3, 1, 5}, down[3] = {0, 0, -1}, up[3] = {0, 0, 1}, below[3] = {1, 0.15F, -1}, half[3] = {0, 0, 0.5F};
  Expect("beside it", meshshape::Cast(flight, from, down), -1);
  Expect("behind the ray", meshshape::Cast(flight, from, up), -1);
  Expect("from below", meshshape::Cast(flight, below, up), 1.2F);
  Expect("a short direction", meshshape::Cast(flight, below, half), 2.4F);
  Expect("no shape", meshshape::Cast(meshshape::Make({}), from, down), -1);

  // The same flight a hundred times smaller.
  std::vector<float> small = steps;
  for (float &value : small) {
    value *= 0.01F;
  }
  const float close[3] = {0.01F, 0.0015F, 0.05F};
  Expect("a tiny mesh", meshshape::Cast(meshshape::Make(small), close, down), 0.048F);

  std::vector<float> big;
  for (int i = 0; i < 80000 / 2; ++i) {
    const float x = static_cast<float>(i % 200), y = static_cast<float>(i / 200);
    Quad(big, {x, y, 0}, {x + 1, y, 0}, {x + 1, y + 1, 0}, {x, y + 1, 0});
  }
  const meshshape::Shape field = meshshape::Make(big);
  const auto begin = std::chrono::steady_clock::now();
  float sum = 0;
  for (int i = 0; i < 100; ++i) {
    const float above[3] = {i + 0.3F, i + 0.6F, 2};
    sum += meshshape::Cast(field, above, down);
  }
  const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - begin).count() / 100;
  Expect("a big field", sum / 100, 2);
  printf("%s, %.3f ms a ray at 80,000 triangles\n", s_failed ? "FAILED" : "all cases pass", ms);
  return s_failed ? 1 : 0;
}
