// Drawing in the world with the game's own renderer.
#pragma once

#include <RED4ext/RED4ext.hpp>

namespace Draw {

// Hooks the renderer. False when it cannot be, and then there is nothing to register.
bool Load(const RED4ext::v1::Sdk *aSdk, RED4ext::v1::PluginHandle aHandle);

void RegisterNatives();

} // namespace Draw
