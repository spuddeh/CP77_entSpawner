cmake_minimum_required(VERSION 3.21)

project(WorldBuilderNavmesh VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# RED4ext plugins are loaded into the game process, so keep the CRT static: the game install must
# not need a VC++ redistributable for this DLL to load.
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>")

if (MSVC)
    add_compile_options(/W4 /permissive- /utf-8)
endif()

# The tile format, with no game or SDK dependency, so it builds and tests anywhere.
add_library(navtile STATIC src/tile/Tile.cpp src/tile/Builder.cpp)
target_include_directories(navtile PUBLIC src)

# Reads every tile buffer in a folder and writes it back: navtile_test <folder of .bin files>.
add_executable(navtile_test test/navtile_test.cpp)
target_link_libraries(navtile_test PRIVATE navtile)

# Writes one test tile to a file, for checking that a tile from this writer loads from an archive.
add_executable(navtile_slab test/navtile_slab.cpp)
target_link_libraries(navtile_slab PRIVATE navtile)
add_executable(navtile_cut test/navtile_cut.cpp)
target_link_libraries(navtile_cut PRIVATE navtile)

# Edits every tile buffer in a folder and checks the tile's own floor is kept: navtile_keep <folder>.
add_executable(navtile_keep test/navtile_keep.cpp)
target_link_libraries(navtile_keep PRIVATE navtile)

# Builds tiles from made-up floors, cut-outs and links and checks them.
add_executable(navbuild_test test/navbuild_test.cpp)
target_link_libraries(navbuild_test PRIVATE navtile)

# Builds one rectangular floor with a link and writes its tiles to files.
add_executable(navbuild_rect test/navbuild_rect.cpp)
target_link_libraries(navbuild_rect PRIVATE navtile)

# Paints outlines over a flat tile and checks it stays small.
add_executable(navbuild_paint test/navbuild_paint.cpp)
target_link_libraries(navbuild_paint PRIVATE navtile)

# The triangles of a mesh, with no game or SDK dependency.
add_library(meshshape STATIC src/mesh/Shape.cpp src/mesh/File.cpp src/mesh/Surfaces.cpp)
target_include_directories(meshshape PUBLIC src)

add_executable(meshshape_test test/meshshape_test.cpp)
target_link_libraries(meshshape_test PRIVATE meshshape)

add_executable(meshcast_test test/meshcast_test.cpp)
target_link_libraries(meshcast_test PRIVATE meshshape)

add_executable(meshsurface_test test/meshsurface_test.cpp)
target_link_libraries(meshsurface_test PRIVATE meshshape)
target_compile_definitions(meshsurface_test PRIVATE _CRT_SECURE_NO_WARNINGS)

# Unpacks a block of a game file with the game's own oo2ext_7_win64.dll.
add_executable(meshfile_test test/meshfile_test.cpp)
target_link_libraries(meshfile_test PRIVATE meshshape)
target_compile_definitions(meshfile_test PRIVATE WIN32_LEAN_AND_MEAN NOMINMAX)

# What a sector's file holds, with no game or SDK dependency.
add_library(sectorfile STATIC src/world/Sector.cpp)
target_include_directories(sectorfile PUBLIC src)

add_executable(sectorfile_test test/sectorfile_test.cpp)
target_link_libraries(sectorfile_test PRIVATE sectorfile meshshape)
target_compile_definitions(sectorfile_test PRIVATE WIN32_LEAN_AND_MEAN NOMINMAX)

# RED4ext.SDK is used header-only. It defaults to the checkout WorldBuilderTools builds against.
set(RED4EXT_SDK_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../WorldBuilder/vendor/RED4ext.SDK" CACHE PATH "RED4ext.SDK checkout")
if (NOT EXISTS "${RED4EXT_SDK_DIR}/include/RED4ext/RED4ext.hpp")
    message(FATAL_ERROR "RED4ext.SDK not found at ${RED4EXT_SDK_DIR}. Pass -DRED4EXT_SDK_DIR=<checkout>.")
endif()

add_library(WorldBuilderNavmesh SHARED
    src/Main.cpp
    src/Engine.cpp
    src/LiveTiles.cpp
    src/Links.cpp
    src/Collision.cpp
    src/GameFile.cpp
    src/MeshShape.cpp
    src/Switched.cpp
    src/View.cpp
    src/Draw.cpp
)
target_include_directories(WorldBuilderNavmesh PRIVATE "${RED4EXT_SDK_DIR}/include")
target_link_libraries(WorldBuilderNavmesh PRIVATE navtile meshshape sectorfile)
target_compile_definitions(WorldBuilderNavmesh PRIVATE WIN32_LEAN_AND_MEAN NOMINMAX _CRT_SECURE_NO_WARNINGS)

# A PDB for reading crash reports. /DEBUG turns off the linker's size options unless they are asked for, and
# /PDBALTPATH keeps the build machine's folders out of the DLL. Keep the PDB of every build that is handed out.
if (MSVC)
    target_compile_options(navtile PRIVATE /Z7)
    target_compile_options(WorldBuilderNavmesh PRIVATE /Z7)
    target_link_options(WorldBuilderNavmesh PRIVATE /DEBUG /OPT:REF /OPT:ICF /INCREMENTAL:NO /PDBALTPATH:%_PDB%)
endif()

# RED4ext discovers plugins as red4ext/plugins/<dir>/<anything>.dll; the name is what shows up in
# the RED4ext log, so keep it stable.
set_target_properties(WorldBuilderNavmesh PROPERTIES
    OUTPUT_NAME "WorldBuilderNavmesh"
    PREFIX ""
)

# Drop the built DLL straight into the mod's deploy tree, so packing needs no extra copy step.
set(WBN_DEPLOY_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../resources/red4ext/plugins/WorldBuilderNavmesh")

add_custom_command(TARGET WorldBuilderNavmesh POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "${WBN_DEPLOY_DIR}"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "$<TARGET_FILE:WorldBuilderNavmesh>" "${WBN_DEPLOY_DIR}/WorldBuilderNavmesh.dll"
    COMMENT "Deploying WorldBuilderNavmesh.dll to resources/red4ext/plugins/WorldBuilderNavmesh"
)
