# Navmesh rules for World Builder

Navmesh is the floor NPCs know they can walk on. This page explains how it works, then gives the rules for making your own with World Builder's navmesh tools.

## Short version

1. Finish the build and its collision first, then do the navmesh.
2. Cover the floor NPCs should use, and cut out what stands on it.
3. Join every piece to the rest, by touching it or with a link.
4. Use the Door, Stairs, Ladder, Climb and Vault tools for those things.
5. Run Check, then Test walk, before you export.

## How navmesh works

**It is a map, not a surface.** Navmesh is an invisible layer that tells NPCs where they can walk. An NPC uses it to plan a route, then follows the route. It does not hold anyone up. That is collision's job, and an NPC needs both.

**V does not need it.** V can walk on anything with collision. A place that works when you walk through it can still be closed to every NPC.

**The game's navmesh is fixed.** It was made for the city as CDPR built it, and placing or removing objects does not change it:

- Build a new floor, and NPCs do not know it is there.
- Put a wall or a vending machine on the navmesh, and NPCs still try to walk through it.
- Remove a wall, and the gap in the navmesh where it stood is still there.

**It is made of three things:**

- **Floor**: flat or sloped areas NPCs can walk on.
- **Holes**: places with no floor, where walls and furniture stand.
- **Links**: connections that carry NPCs where floor cannot, such as through a door, up a ladder or over a barrier.

**Pieces that do not join are islands.** An NPC can reach anywhere on its own island, and nowhere on another one. A room with perfect floor and no way in is an island. This is the most common reason an NPC will not go somewhere.

## Rules for floor

1. **Draw it where feet can go.** Follow the walls and leave out what is solid. NPCs trust the navmesh, even where it runs through a wall.
2. **Overlap the floor next to it.** New floor joins floor it touches at about the same height. With "Keep a person's width" on, your outline is pulled in by 0.3 m, so overlap by more than that.
3. **Click along the walls and keep "Keep a person's width" on.** It stops NPCs from brushing against the walls. It takes 0.3 m off each side, so a 1 m corridor has 0.4 m left to walk on.
4. **Do not make it too narrow.** Check reports floor less than 0.3 m wide.
5. **Leave 1.8 m of headroom.** That is the height the game's navmesh for people is made for.
6. **Put corners at the real height.** Each corner takes the height of what you click, so a ramp is a floor with one end higher. Use a separate floor for each level or slope.
7. **Give what is under it collision.** Most meshes have none until you add a Collision Shape, and NPCs sink through them.

**Where there is floor already**, pick what a new floor does:

- **Fill gaps**: adds floor where there is none, and leaves the rest as it is.
- **Replace and fill**: fills the gaps, and gives all of it your surface.
- **Replace only**: changes the surface of floor that is there, and adds none.

## Rules for surfaces

The surface tells the game what kind of ground it is. If you are not sure, use Match.

- **Match**: the same as most of the navmesh around it.
- **Regular**: ordinary ground, indoors and out.
- **Pavement**: where crowds walk.
- **Road**: where cars drive. NPCs avoid crossing it when they can.
- **Terrain**: open ground, such as dirt and grass.
- **Stairs**: flights of stairs. The Stairs tool sets it for you.
- **Crouchable**: vents and crawlspaces. Only the player's GPS line uses it, and NPCs do not walk on it. Join both ends to ordinary floor.
- **Drones**: a flat layer in the air for drones. Keep it at least 1.5 m above floor people walk on, or drones may ignore it.

## Holes that are there on purpose

**Not every hole in the game's navmesh is a mistake.** Some parts of the world are sector variants: sets of objects the game switches on and off, for example at a certain point in a quest. A hole with nothing in it may be the space for something that is not there right now.

1. **Scan warns you about these holes.** One where the game can switch something on has an amber outline with stripes, and reads **Check first: objects can appear here** in the list. Point at it to see the game's name for those objects. They may be there already. Fill it only if you know it is safe.
2. **The warning covers objects from the game and from installed mods.** It cannot know about people or cars that scripts put there. If a hole on open ground has a clear shape and you do not know why it is there, leave it.
3. **If NPCs start walking through objects later on, this could be why.** The objects were switched on after you filled their space. Delete the floor you added there.

## Rules for cut-outs

1. **Cut out what NPCs should walk around**, such as walls, counters and large furniture.
2. **Leave low things alone.** NPCs step over or onto things up to about 0.45 m high, and the game's own navmesh runs over them too.
3. **Do not close off a room by accident.** A cut-out across the only way in makes everything behind it an island.
4. **Use few corners**, above all on open ground such as the Badlands, where a detailed cut-out can be slow.
5. **Replace the old navmesh under a new building.** It was made for the empty ground, so it runs straight through your walls. Scan can do this for you: accept the suggestion called Building. By hand, draw a cut-out under the whole building with "Only the game's navmesh" on, then draw the floors.
6. **Leave no narrow strip between cut-outs.** NPCs can walk along a strip a few centimetres wide, even inside a wall. Overlap the cut-outs, or keep "Keep a person's width from cut-outs" on, which pushes each one out by 0.3 m.

A cut-out also cuts floor you drew, unless "Only the game's navmesh" is on.

## Rules for links

These apply to every link:

1. **Both ends need navmesh close to them.** For a link you draw with the Link tool, that is within 0.5 m. For links from the Door, Ladder, Climb and Vault tools, it is within 1 m. The navmesh also has to be within 0.6 m above or below the end.
2. **A red link does nothing**, because one or both ends have no navmesh in reach. Links more than 120 m from V are not checked.
3. **Check the direction.** A two-way link works both ways. A one-way link only goes from its first click to its second.
4. **Crowds and children do not use ladders, climbs or vaults.** Give them another way, or accept that they stay out.
5. **Use the tool made for the job.** The Ladder, Climb and Vault tools also set the animation, which a link you draw yourself does not have.

### Doors

1. **Stop the floor on each side of the door, then use the Door tool.** Point at the door: it lights up and shows its link. Click to add it. If NPCs can already get through, for example because your floor runs through the doorway, the tool adds nothing.
2. **Bring the floor up to the door on both sides.** The link is only 0.4 m long, or 1 m on shutters and large gates, and sits in the middle of the doorway. On a normal door, floor that stops more than about 1.2 m from the middle is out of reach.
3. **Doors that lock need a NodeRef.** Without one, the link stays on when the door is locked. Two doors must not have NodeRefs that differ only in the last part, or they share one link.
4. **Open doorways need no link.** Run the floor straight through.

### Ladders, climbs, vaults and gaps

- **Ladder**: at least 1.5 m high. Point at one of the game's ladders: it lights up and shows its links. Click to add them. For any other ladder, or with ALT held, click where the NPC stands to start climbing, about 0.4 m in front of the ladder, then the floor at the top. The top needs floor to about 1.2 m past the ladder. **Scan** suggests the links for the game's own ladders when there is navmesh, or suggested floor, at both ends. For a roof, scan while standing on the roof. It leaves out sliding ladders, and ladders that are only a mesh.
- **Climb**: 0.7 to 3.4 m up. Drops go down as far as 6 m, and above 3.4 m you only get the way down. Leave about 2 m of clear floor at the bottom and 1 m at the top. The ledge needs collision, or the tool has to guess where the edge is.
- **Vault**: barriers 0.7 to 1.4 m high and up to 1.3 m thick, with the ground on both sides within 0.4 m of the same height. Leave clear floor to about 2.2 m from the middle of the barrier on each side.
- **Join**: for a gap between two floors that cannot touch. The game's own are about 1 to 5 m long.

NPCs step up about 0.6 m by themselves, so anything lower needs no climb.

## Rules for stairs

Stairs need two things: navmesh, and collision marked as stairs.

1. **Navmesh: one ramp for each flight, and one floor for each landing.** Do not draw each step. Most of the game's flights slope between 17 and 36 degrees.
2. **Collision: one slope through the middle of the steps, with the Stairs flag on it.** The flag is what makes an NPC use its stairs walk. Without it, the NPC goes up at full speed and its legs go through the steps. The Stairs surface on the navmesh does not do this.
3. **Ordinary collision does not have the flag.** You get it in one of these ways:
   - The **Stairs tool** with **Add collision** on. It places the slope and sets the flag for you.
   - **Scan** or **Make walkable** with **Add collision** on, when they find stairs you built.
   - By hand, tick **Stairs** on a Collision Shape or Collision Mesh.
4. **To check it in WolvenKit**, look for `Uk1` on the collision actor in the exported sector. Stairs is the value 4. If Not Climbable is ticked too, it is 36.
5. **A Bended Mesh cannot have the flag.** Put a Collision Shape with Stairs ticked over it.

## Rules for NPCs you place

**Keep all the AI spots of one NPC on the same island.** An NPC in a community only uses the spots it can walk to.

## The order to work in

1. Finish the build and add its collision. If you move a wall later, you have to fix the navmesh too.
2. Turn on the eye button to see the navmesh that is already there.
3. Run **Scan** inside the build, or select what you built and use **Make walkable**. Floors it makes stay 0.3 m from walls, railings and posts in the selection, so they do not need "Keep a person's width". For an upper floor, stand on that floor and scan again.
4. Look at each suggestion before you accept it, above all floor that fills a hole in the game's own navmesh. Scan does most of the work, and you fix the rest by hand.
5. Set **Color by** to **Island**. Places NPCs should walk between must have the same color.
6. Run **Check** and fix what it lists.
7. Use **Test walk** through every door, up every flight of stairs and on every ladder.
8. Export, install, and test again in the game with the group removed from World Builder.

## When something is wrong

- **The NPC does not go there at all**: the floor is an island, or there is no floor. Color by Island and look for the gap.
- **The NPC walks into a wall or an object**: the navmesh runs under it. Cut it out. If you filled a hole there, delete that floor instead. See "Holes that are there on purpose".
- **The NPC sinks into the floor**: the collision is missing.
- **The NPC runs up stairs with its legs through the steps**: the collision does not have the Stairs flag.
- **The NPC's feet sink into the stairs**: the collision does not run through the middle of the steps.
- **The NPC stops at a door**: the door has no link, or the floor on one side stops too far from it.
- **The NPC will not climb a ladder**: try two or three times. The game's own ladders sometimes fail too.
- **Your changes seem to be there twice**: an installed export of the same place is on. Turn it off while you edit.

## Good to know

- The game only loads navmesh around V, so stand near the place you are checking. Check skips pieces more than 100 m away.
- An export replaces the game's navmesh in squares of 162 m. Two mods that change the same square may conflict. This has not been tested.
- There is no tool for elevators yet.
- Navmesh does not make NPCs take cover. Cover is a separate system.
