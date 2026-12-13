// Object flags on the collision of a component that is already in the world.
#include "Collision.hpp"

namespace Collision {

namespace {

// Game 2.5 only: the hashes and offsets below are read from that exe.
//
// uint32_t physics::GetNumSubObjects(physics::ProxyID)
constexpr uint32_t kGetNumSubObjects = 1627852665;
// physx::PxRigidActor* physics::GetPxRigidActor(physics::ProxyID, uint32_t)
// Both answer nothing for an id that is free or not ready.
constexpr uint32_t kGetPxRigidActor = 814094301;

// ent::ColliderComponent: the physics::ProxyID of its bodies.
constexpr size_t kComponentProxy = 0x1A4;
// physx::PxActor::userData, which the game fills with physics::PackedUserData: the proxy id, the body's index
// (uint16) and the object flags (uint16, the low six bits).
constexpr size_t kActorUserData = 0x10;
constexpr size_t kUserDataFlags = 0x06;
constexpr uint16_t kFlagBits = 0x3F;

using GetNumSubObjects_t = uint32_t (*)(uint32_t);
using GetPxRigidActor_t = char *(*)(uint32_t, uint32_t);

GetNumSubObjects_t s_count = nullptr;
GetPxRigidActor_t s_actor = nullptr;

} // namespace

bool Load() {
  s_count = reinterpret_cast<GetNumSubObjects_t>(RED4ext::UniversalRelocBase::Resolve(kGetNumSubObjects));
  s_actor = reinterpret_cast<GetPxRigidActor_t>(RED4ext::UniversalRelocBase::Resolve(kGetPxRigidActor));
  return s_count && s_actor;
}

std::string SetObjectFlags(RED4ext::ent::ColliderComponent *aComponent, uint8_t aFlags) {
  if (!s_count || !s_actor) {
    return "fail no addresses";
  }
  if (!aComponent) {
    return "fail no component";
  }
  const uint32_t proxy = *reinterpret_cast<const uint32_t *>(reinterpret_cast<const char *>(aComponent) + kComponentProxy);
  const uint32_t count = s_count(proxy);
  uint32_t marked = 0;
  for (uint32_t i = 0; i < count; ++i) {
    char *actor = s_actor(proxy, i);
    if (!actor) {
      continue;
    }
    char *userData = actor + kActorUserData;
    // The body names its own proxy, so a body that is not this component's is left alone.
    if (*reinterpret_cast<const uint32_t *>(userData) != proxy) {
      continue;
    }
    auto flags = reinterpret_cast<uint16_t *>(userData + kUserDataFlags);
    *flags = static_cast<uint16_t>((*flags & ~kFlagBits) | (aFlags & kFlagBits));
    ++marked;
  }
  return marked > 0 ? "ok " + std::to_string(marked) : "fail no body";
}

} // namespace Collision
