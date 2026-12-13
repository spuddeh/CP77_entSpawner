// The triangles of a mesh the game has loaded.
#include "MeshShape.hpp"

#include "mesh/Shape.hpp"

#include <RED4ext/RED4ext.hpp>

#include <RED4ext/Scripting/Natives/Generated/CMesh.hpp>
#include <RED4ext/Scripting/Natives/Generated/rend/Chunk.hpp>
#include <RED4ext/Scripting/Natives/Generated/rend/RenderMeshBlob.hpp>

namespace MeshShape {

std::string Read(const char *aPath, std::vector<float> &aOut) {
  using Usage = RED4ext::GpuWrapApi::VertexPacking::ePackingUsage;
  using Type = RED4ext::GpuWrapApi::VertexPacking::ePackingType;

  auto token = RED4ext::ResourceLoader::Get()->FindToken<RED4ext::CMesh>(RED4ext::ResourcePath(aPath));
  if (!token || !token->IsLoaded()) {
    return "fail not loaded";
  }
  auto &mesh = token->Get();
  auto *rtti = RED4ext::CRTTISystem::Get();
  if (!mesh || !mesh->GetType()->IsA(rtti->GetClass("CMesh"))) {
    return "fail not a mesh";
  }
  auto &resource = mesh->renderResourceBlob;
  if (!resource || !resource->GetType()->IsA(rtti->GetClass("rendRenderMeshBlob"))) {
    return "fail no render data";
  }
  auto *blob = static_cast<RED4ext::rend::RenderMeshBlob *>(resource.GetPtr());
  const auto &header = blob->header;

  meshshape::Buffer buffer;
  buffer.data = static_cast<const uint8_t *>(blob->renderBuffer.buffer.data);
  buffer.size = blob->renderBuffer.buffer.size;
  buffer.indexStart = header.indexBufferOffset;
  const float scale[3] = {header.quantizationScale.X, header.quantizationScale.Y, header.quantizationScale.Z};
  const float offset[3] = {header.quantizationOffset.X, header.quantizationOffset.Y, header.quantizationOffset.Z};
  for (int i = 0; i < 3; ++i) {
    buffer.scale[i] = scale[i];
    buffer.offset[i] = offset[i];
  }
  if (!buffer.data || buffer.size == 0) {
    return "fail the game let go of the points";
  }

  std::string error;
  for (const auto &chunk : header.renderChunkInfos) {
    // Bit 0 is the closest level of detail.
    if ((chunk.lodMask & 1) == 0) {
      continue;
    }
    const auto &vertices = chunk.chunkVertices;
    const RED4ext::GpuWrapApi::VertexPacking::PackingElement *position = nullptr;
    for (uint32_t i = 0; i < vertices.vertexLayout.elements.Size(); ++i) {
      const auto &element = vertices.vertexLayout.elements[i];
      if (element.usage == Usage::PS_Position && element.usageIndex == 0) {
        position = &element;
        break;
      }
    }
    if (!position || position->type != Type::PT_Short4N || position->streamIndex >= vertices.byteOffsets.Size() ||
        position->streamIndex >= vertices.vertexLayout.slotStrides.Size()) {
      error = "points of another kind";
      continue;
    }
    meshshape::Part part;
    part.positionOffset = vertices.byteOffsets[position->streamIndex];
    part.stride = vertices.vertexLayout.slotStrides[position->streamIndex];
    part.vertices = chunk.numVertices;
    part.indexOffset = chunk.chunkIndices.teOffset;
    part.indices = chunk.numIndices;
    meshshape::Read(buffer, part, aOut, error);
  }
  if (aOut.empty()) {
    return "fail " + (error.empty() ? std::string("no parts") : error);
  }
  return "ok " + std::to_string(aOut.size() / 9) + (error.empty() ? "" : ", a part left out: " + error);
}

} // namespace MeshShape
