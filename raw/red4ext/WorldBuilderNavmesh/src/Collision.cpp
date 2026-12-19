// Object flags on the collision of a component that is already in the world.
#include "Collision.hpp"

namespace Collision {

namespace {

// The hashes and offsets below are the same in game 2.5 and 2.51.
//
// SharedPtr<physics::IProxy> physics::ProxyIDLookup::GetProxy(physics::ProxyID) const
constexpr uint32_t kGetProxy = 4224462602;
// physics::ProxyIDLookup*, the game's one lookup.
constexpr uint32_t kProxyLookup = 37956006;
// bool red::internal::AtomicSharedStorage::InternalRelease(), true for the last reference.
constexpr uint32_t kDropReference = 2816742918;
// physx::PxRigidActor* physics::GetPxRigidActor(physics::ProxyID, uint32_t)
// It and GetProxy answer nothing for an id that is free or not ready. For some kinds of proxy it does not check the
// number it is given, so it is only asked for bodies the proxy has.
constexpr uint32_t kGetPxRigidActor = 814094301;

// physics::IProxy's virtual functions: its destructor, and how many bodies it has.
constexpr size_t kProxyDelete = 0, kProxyBodyCount = 0x48 / sizeof(void *);

// ent::ColliderComponent: the physics::ProxyID of its bodies.
constexpr size_t kComponentProxy = 0x1A4;
// physx::PxActor::userData, which the game fills with physics::PackedUserData: the proxy id, the body's index
// (uint16) and the object flags (uint16, the low six bits).
constexpr size_t kActorUserData = 0x10;
constexpr size_t kUserDataFlags = 0x06;
constexpr uint16_t kFlagBits = 0x3F;

struct ProxyRef {
  void *proxy = nullptr;
  void *counts = nullptr;
};
using GetProxy_t = ProxyRef *(*)(const void *aLookup, ProxyRef *aOut, uint32_t aId);
using DropReference_t = bool (*)(ProxyRef *);
using GetPxRigidActor_t = char *(*)(uint32_t, uint32_t);

GetProxy_t s_proxy = nullptr;
void *const *s_lookup = nullptr;
DropReference_t s_dropReference = nullptr;
GetPxRigidActor_t s_actor = nullptr;

// How many bodies a proxy has, 0 for an id that is free or not ready.
uint32_t BodyCount(uint32_t aId) {
  if (!*s_lookup) {
    return 0;
  }
  ProxyRef ref;
  s_proxy(*s_lookup, &ref, aId);
  uint32_t count = 0;
  if (ref.proxy) {
    count = reinterpret_cast<uint32_t (*)(const void *)>((*reinterpret_cast<void ***>(ref.proxy))[kProxyBodyCount])(ref.proxy);
  }
  if (ref.counts && s_dropReference(&ref) && ref.proxy) {
    reinterpret_cast<void *(*)(void *, uint32_t)>((*reinterpret_cast<void ***>(ref.proxy))[kProxyDelete])(ref.proxy, 1);
  }
  return count;
}

} // namespace

bool Load() {
  s_proxy = reinterpret_cast<GetProxy_t>(RED4ext::UniversalRelocBase::Resolve(kGetProxy));
  s_lookup = reinterpret_cast<void *const *>(RED4ext::UniversalRelocBase::Resolve(kProxyLookup));
  s_dropReference = reinterpret_cast<DropReference_t>(RED4ext::UniversalRelocBase::Resolve(kDropReference));
  s_actor = reinterpret_cast<GetPxRigidActor_t>(RED4ext::UniversalRelocBase::Resolve(kGetPxRigidActor));
  return s_proxy && s_lookup && s_dropReference && s_actor;
}

std::string SetObjectFlags(RED4ext::ent::ColliderComponent *aComponent, uint8_t aFlags) {
  if (!s_proxy || !s_lookup || !s_dropReference || !s_actor) {
    return "fail no addresses";
  }
  if (!aComponent) {
    return "fail no component";
  }
  const uint32_t proxy = *reinterpret_cast<const uint32_t *>(reinterpret_cast<const char *>(aComponent) + kComponentProxy);
  const uint32_t count = BodyCount(proxy);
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
