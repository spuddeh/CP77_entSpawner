// Reads a mesh buffer and writes its triangles: meshshape_test <buffer> <index start> <6 numbers: scale, offset> <out>
// then for each part <position offset> <stride> <points> <index offset> <indices>.
#include "mesh/Shape.hpp"

#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>

int main(int argc, char **argv) {
  if (argc < 15 || (argc - 10) % 5 != 0) {
    return 2;
  }
  std::ifstream in(argv[1], std::ios::binary);
  const std::vector<char> bytes((std::istreambuf_iterator<char>(in)), {});
  meshshape::Buffer buffer;
  buffer.data = reinterpret_cast<const uint8_t *>(bytes.data());
  buffer.size = bytes.size();
  buffer.indexStart = std::strtoul(argv[2], nullptr, 10);
  for (int i = 0; i < 3; ++i) {
    buffer.scale[i] = std::strtof(argv[3 + i], nullptr);
    buffer.offset[i] = std::strtof(argv[6 + i], nullptr);
  }
  std::vector<float> out;
  std::string error;
  for (int a = 10; a < argc; a += 5) {
    meshshape::Part part;
    part.positionOffset = std::strtoul(argv[a], nullptr, 10);
    part.stride = std::strtoul(argv[a + 1], nullptr, 10);
    part.vertices = std::strtoul(argv[a + 2], nullptr, 10);
    part.indexOffset = std::strtoul(argv[a + 3], nullptr, 10);
    part.indices = std::strtoul(argv[a + 4], nullptr, 10);
    if (!meshshape::Read(buffer, part, out, error)) {
      printf("fail %s\n", error.c_str());
      return 1;
    }
  }
  std::ofstream(argv[9], std::ios::binary).write(reinterpret_cast<const char *>(out.data()), out.size() * sizeof(float));
  // A part that runs past the end is turned down, and adds nothing.
  meshshape::Part bad;
  bad.stride = 8;
  bad.vertices = static_cast<uint32_t>(bytes.size());
  const size_t had = out.size();
  if (meshshape::Read(buffer, bad, out, error) || out.size() != had) {
    printf("fail a bad part was read\n");
    return 1;
  }
  printf("ok %zu triangles\n", out.size() / 9);
  return 0;
}
