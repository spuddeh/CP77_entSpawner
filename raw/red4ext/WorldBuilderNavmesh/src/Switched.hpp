// Whether the game can switch something on in a gap of the navmesh, which is then a gap that was left on purpose.
#pragma once

#include <string>
#include <vector>

namespace Switched {

struct Point {
  double x = 0, y = 0, z = 0;
};
using Outline = std::vector<Point>;

// Floor that could fill a gap, and what is cut out of it.
struct Gap {
  std::vector<Outline> floors, cuts;
};

// Starts looking, and answers the number to ask Answer by. Reads the sectors the running game has, those of mods too.
int Start(std::vector<Gap> aGaps);

// Called every frame until it is done. {"0"} until then, {"-1", why} when it could not look, and once {"1", what it took}, with
// for each gap what is switched on in it, or nothing for one where nothing can be.
std::vector<std::string> Answer(int aNumber);

} // namespace Switched
