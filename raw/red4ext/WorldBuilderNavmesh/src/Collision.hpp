// Object flags on the collision of a component that is already in the world.
#pragma once

#include <RED4ext/RED4ext.hpp>

#include <RED4ext/Scripting/Natives/Generated/ent/ColliderComponent.hpp>

#include <cstdint>
#include <string>

namespace Collision {

// Finds the addresses. False when one is missing.
bool Load();

// Marks every body of the component: the same bits an exported collision actor has as `Uk1` (4 stairs, 32 not
// climbable). The component must be attached. A new body starts with none, so this is called after every spawn.
// "ok <bodies>", or "fail <why>".
std::string SetObjectFlags(RED4ext::ent::ColliderComponent *aComponent, uint8_t aFlags);

} // namespace Collision
