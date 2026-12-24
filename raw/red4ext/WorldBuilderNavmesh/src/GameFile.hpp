// A file of the game's or a mod's, read from its archive. The game does not load it, so nothing in it comes to life.
#pragma once

#include "mesh/File.hpp"

#include <RED4ext/ResourcePath.hpp>

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

class GameFile {
public:
  GameFile();
  ~GameFile();
  GameFile(const GameFile &) = delete;
  GameFile &operator=(const GameFile &) = delete;

  // A path, or the number one stands for, in decimal.
  static RED4ext::ResourcePath PathOf(const char *aPath);

  // Finds the file and unpacks its main part.
  bool Open(RED4ext::ResourcePath aPath, std::string &aError);

  const std::vector<uint8_t> &Main() const { return m_main; }
  const std::vector<meshfile::Block> &Blocks() const { return m_blocks; }
  // The size of its main part in the archive.
  uint32_t DiskSize() const { return m_diskSize; }

  // Unpacks one of the blocks behind the main part.
  bool Block(size_t aIndex, std::vector<uint8_t> &aOut, std::string &aError) const;

private:
  struct Stored;
  std::unique_ptr<Stored> m_stored;
  std::vector<uint8_t> m_main;
  std::vector<meshfile::Block> m_blocks;
  uint32_t m_diskSize = 0;
};
