extends Node
class_name NPCSpawner

## Fills a freshly generated local map with NPCs.
##
## Lives as a child of the MapGenerator it populates (see local_scene.tscn), so
## the NPCs share that map's lifetime. MainGame drives it through
## populate_local_map() on entry and clear() on exit.
##
## Everyone spawned here is born into the politics of the tile: their names come
## from its culture, and lawful folk are sworn to whoever rules it — see
## get_faction_for_coord() and NPC.LAWFUL_ROLES.

@export var npc_scene: PackedScene = preload("res://scenes/npc.tscn")
@export var world_item_scene: PackedScene = preload("res://scenes/world_item.tscn")

## The MapGenerator whose painted map this spawner fills. Normally the parent;
## the export is an escape hatch for other scene layouts.
@export var map_generator_path: NodePath

## Set by caller when loading a settlement scene.
var settlement_data: MapConfig = null
## Metadata for the area being populated, normalised to a Dictionary. Accepts
## the same shapes MapGenerator.generate_local_map() does, since both are fed
## from the same dict MainGame builds.
var area_metadata: Dictionary = {}
## The Place the current map describes. NPC ids are scoped to its place_id.
var place: Place = null

var spawned_npcs: Array = []
var rng := RandomNumberGenerator.new()
var _map: MapGenerator = null
## Tile key of the encounter map this spawner filled, so its survivors can be
## snapshotted when it is torn down; "" for settlements and empty maps.
var _encounter_tile_key: String = ""

## How many ambient items a map scatters: settlements are swept clean, the wild
## holds a little more the further out (higher tier) it is.
const AMBIENT_BUDGET_SETTLEMENT := 1
const AMBIENT_BUDGET_WILDERNESS := 3

# Margin in tiles so NPCs don't spawn right on the map edge.
const SPAWN_MARGIN_TILES: int = 2

## The old count-from-difficulty wilderness roll, kept for one release while
## the encounter tables settle.
const USE_LEGACY_WILDERNESS := false

## The one translation from EncounterEntry.npc_type strings to NPC types.
const ENCOUNTER_NPC_TYPES := {
	"animal": MainGameState.NpcType.ANIMAL,
	"monster": MainGameState.NpcType.MONSTER,
	"bandit": MainGameState.NpcType.BANDIT,
	"soldier": MainGameState.NpcType.SOLDIER,
	"peasant": MainGameState.NpcType.PEASANT,
	"merchant": MainGameState.NpcType.MERCHANT,
	"noble": MainGameState.NpcType.NOBLE,
	"clergy": MainGameState.NpcType.CLERGY,
	"mage": MainGameState.NpcType.MAGE,
}

## Who keeps which functional building, as {type, variant}. A building type
## absent here has no keeper and is just somewhere to live. These NPCs are
## confined to the building's interior (see NPC.confine_to), so the smith is at
## his forge and the priest at his altar whenever the player walks in.
const BUILDING_KEEPERS := {
	Structure.StructureType.TAVERN: {"type": MainGameState.NpcType.PEASANT, "variant": "innkeeper"},
	Structure.StructureType.SHOP: {"type": MainGameState.NpcType.MERCHANT, "variant": "default"},
	Structure.StructureType.BLACKSMITH: {"type": MainGameState.NpcType.PEASANT, "variant": "blacksmith"},
	Structure.StructureType.CHURCH: {"type": MainGameState.NpcType.CLERGY, "variant": "priest"},
}

func _ready():
	if not map_generator_path.is_empty():
		_map = get_node_or_null(map_generator_path) as MapGenerator
	if _map == null:
		_map = get_parent() as MapGenerator

func clear():
	store_snapshot()
	_encounter_tile_key = ""
	for n in spawned_npcs:
		if is_instance_valid(n):
			n.remove_from_group("NPCs")
			n.queue_free()
	spawned_npcs.clear()
	# Ambient scatter and whatever dead NPCs dropped are all children here, and
	# belong to the map being torn down.
	for child in get_children():
		if child is WorldItem:
			child.queue_free()

# ─── Pursuit across map edges ──────────────────────────────────────────────────

## Detach every living NPC next to `who` that is hostile to it, so they survive
## this map's teardown and can follow onto the next one. They leave this map's
## roster, so its survivor snapshot does not keep a copy of them either.
func take_pursuers(who: Node2D) -> Array:
	var pursuers: Array = []
	var here: Vector2i = TurnManager.tile_of(who.global_position)
	for npc in spawned_npcs.duplicate():
		if not (npc is NPC) or not is_instance_valid(npc) or not npc.is_alive():
			continue
		var gap: Vector2i = TurnManager.tile_of(npc.global_position) - here
		if maxi(absi(gap.x), absi(gap.y)) > 1 or not npc.is_hostile_toward(who):
			continue
		spawned_npcs.erase(npc)
		remove_child(npc)
		pursuers.append(npc)
	return pursuers


## Bring NPCs detached by take_pursuers() onto this map, on the free walkable
## tiles closest to `near` (the tile the player arrived on).
func receive_pursuers(pursuers: Array, near: Vector2i) -> void:
	for npc: NPC in pursuers:
		if not is_instance_valid(npc):
			continue
		add_child(npc)
		var tile := _free_tile_near(near)
		npc.global_position = _map.tile_to_world(tile) if _map else Vector2(tile * MainGameState.TILE_SIZE)
		# A step slide still running would drag the sprite back to the old map's coords.
		if npc.sprite_node_pos_tween:
			npc.sprite_node_pos_tween.kill()
		npc.npc_sprite.global_position = npc.global_position
		npc.is_moving = false
		npc.map_bounds = _map.bounds if _map else Rect2i()
		npc.set_locations(npc.global_position)
		npc.target_position = npc.global_position
		npc.confinement = Rect2i()
		npc.owner_place = place
		if npc.has_meta("spawn"):
			var spawn: Dictionary = npc.get_meta("spawn")
			spawn["tile_key"] = _encounter_tile_key
		spawned_npcs.append(npc)
		var who: String = npc.npc_name if npc.npc_name != "" else "The " + npc.get_display_name().to_lower()
		TurnManager.log_message("%s follows you." % who, "attack")


## The walkable, unoccupied tile nearest `near`, searching outward ring by ring.
func _free_tile_near(near: Vector2i) -> Vector2i:
	for radius in range(1, 6):
		for y in range(near.y - radius, near.y + radius + 1):
			for x in range(near.x - radius, near.x + radius + 1):
				var tile := Vector2i(x, y)
				if maxi(absi(x - near.x), absi(y - near.y)) != radius:
					continue
				if _map and not _map.is_walkable(tile):
					continue
				if TurnManager.is_tile_occupied(tile):
					continue
				return tile
	return _map.nearest_walkable(near) if _map else near

# ─── Entry point ───────────────────────────────────────────────────────────────

## Populate the local map that was just generated from `metadata` — the same
## value MapGenerator.generate_local_map() consumed. Picks settlement or
## wilderness spawning from the overworld hints so callers don't have to.
func populate_local_map(metadata, area_place: Place) -> void:
	set_area_metadata(metadata)
	place = area_place
	if place and place.has_tag("place.castle") and _map and _map.castle_layout:
		spawn_castle_npcs()
	elif _has_settlement():
		settlement_data = _map.map_template if _map else null
		spawn_settlement_npcs()
	else:
		spawn_wilderness_npcs()
	spawn_important_npcs()
	spawn_ambient_items()

## Accepts a TileMetadata resource or a plain Dictionary, mirroring
## MapGenerator.generate_local_map().
func set_area_metadata(metadata) -> void:
	if metadata is TileMetadata:
		area_metadata = (metadata as TileMetadata).to_dict()
	elif metadata is Dictionary:
		area_metadata = metadata
	else:
		area_metadata = {}

## The overworld hint is nested under "overworld" but mirrored top-level, so
## check both rather than depending on which builder produced the dict.
func _has_settlement() -> bool:
	# The Place is the answer when there is one: an authored town can stand on
	# a tile the overworld metadata calls wilderness.
	if place:
		return place.has_tag("place.settlement")
	var overworld = area_metadata.get("overworld", {})
	if overworld is Dictionary and overworld.has("has_settlement"):
		return bool(overworld["has_settlement"])
	return bool(area_metadata.get("has_settlement", false))

## Naming profiles of the people whose land this is, stamped into the metadata
## by MainGame. Empty for areas built without a culture map, which leaves the
## NPC on the generic name lists.
func _name_profiles() -> Dictionary:
	var profiles = area_metadata.get("name_profiles", {})
	return profiles if profiles is Dictionary else {}

# ─── Settlement spawning ───────────────────────────────────────────────────────

## Spawns a settlement's population. `density_override` is a
## MapConfig.BuildingDensity; -1 uses settlement_data.building_density.
func spawn_settlement_npcs(density_override: int = -1) -> void:
	if not settlement_data:
		push_warning("NPCSpawner: no settlement_data set")
		return
	clear()

	# Prefer the authored settlement entry's seed. Procedural areas have no such
	# entry, and fall back to the MapConfig SEED the generator already set from
	# the map metadata — that keeps NPC placement in step with the layout.
	var settlement_entry := _find_settlement_entry()
	if not settlement_entry.is_empty():
		_assign_seed(settlement_entry)
	elif settlement_data.SEED != 0:
		rng.seed = settlement_data.SEED
	else:
		rng.randomize()

	var density: int = density_override if density_override >= 0 else int(settlement_data.building_density)
	var counts_map: Dictionary = MainGameState.settlement_npc_counts.get(density, {})

	var area_key := _area_key()
	var kept := _spawn_building_keepers(area_key)

	# Building positions are preferred but optional — NPCs fall back to random
	# positions within the map bounds if none are available. Buildings that
	# already have a keeper are skipped: the shop is the merchant's, not a house.
	var homes := _building_positions()
	homes = homes.filter(func(pos): return not kept.has(pos))
	if not homes.is_empty():
		homes.shuffle()
	var home_index := 0

	for npc_type: MainGameState.NpcType in counts_map.keys():
		var target_count: int = counts_map[npc_type]
		for i in target_count:
			var spawn_tile: Vector2i
			if not homes.is_empty():
				spawn_tile = homes[home_index % homes.size()]
				home_index += 1
			else:
				spawn_tile = _random_tile()
			# A building's stored position is its top-left wall cell, so nudge every
			# spawn onto solid ground rather than dropping NPCs inside geometry.
			var world_pos := _walkable_world_pos(spawn_tile)
			var npc_id := "%s/npc.%s.%d" % [area_key, str(npc_type), i]
			var npc := _spawn_npc(npc_type, world_pos, "", npc_id)
			npc.set_locations(world_pos)
			spawned_npcs.append(npc)


# ─── Castle spawning ───────────────────────────────────────────────────────────

## Ruler ranks, smallest first. A castle's side ranges (0-2) plus a coin toss
## pick the rank, so a lone keep holds a baron or lord and a full castle a duke
## or king.
const CASTLE_RULERS := [
	{"variant": "baron", "title": "Baron", "consort_title": "Baroness"},
	{"variant": "lord", "title": "Lord", "consort_title": "Lady"},
	{"variant": "duke", "title": "Duke", "consort_title": "Duchess"},
	{"variant": "king", "title": "King", "consort_title": "Queen"},
]
const CASTLE_GUARD_VARIANTS := ["default", "swordsman", "halberdier", "archer", "royal_guard"]

## Everyone besides the ruling couple. Zones: "castle" wanders everywhere inside
## the walls, "courtyard" keeps to the paved yard, "inner_patrol" and
## "outer_patrol" walk the lanes either side of the curtain wall. `title`
## prefixes the generated name.
const CASTLE_HOUSEHOLD := [
	{"key": "advisor", "type": MainGameState.NpcType.NOBLE, "variants": ["scholar"], "count": Vector2i(1, 2), "zone": "castle", "title": "Advisor"},
	{"key": "lady", "type": MainGameState.NpcType.NOBLE, "variants": ["lady"], "count": Vector2i(2, 3), "zone": "castle", "title": "Lady"},
	{"key": "lieutenant", "type": MainGameState.NpcType.SOLDIER, "variants": ["knight"], "count": Vector2i(1, 1), "zone": "castle", "title": "Lieutenant"},
	{"key": "clergy", "type": MainGameState.NpcType.CLERGY, "variants": ["priest", "priestess"], "count": Vector2i(2, 3), "zone": "castle", "title": ""},
	{"key": "smith", "type": MainGameState.NpcType.PEASANT, "variants": ["blacksmith"], "count": Vector2i(1, 1), "zone": "courtyard", "title": ""},
	{"key": "guard_in", "type": MainGameState.NpcType.SOLDIER, "variants": CASTLE_GUARD_VARIANTS, "count": Vector2i(2, 3), "zone": "inner_patrol", "title": ""},
	{"key": "guard_out", "type": MainGameState.NpcType.SOLDIER, "variants": CASTLE_GUARD_VARIANTS, "count": Vector2i(2, 3), "zone": "outer_patrol", "title": ""},
]


## The ruler and consort, their retinue, clergy, a smith and the guard. Same
## castle, same people: everything rolls from the place id and tile seed, and
## each NPC's id is its slot (`<place>/castle.<key>.<n>`), so names and
## belongings come back too. Everyone of a lawful role takes the province's
## ruling faction (see _spawn_npc).
func spawn_castle_npcs() -> void:
	clear()
	var layout: CastleGenerator = _map.castle_layout
	rng.seed = hash([place.place_id, place.tile_seed, "castle_household"])
	var zones := _castle_zones(layout)

	var rank := clampi(layout.buildings.size() - 1 + rng.randi_range(0, 1), 0, CASTLE_RULERS.size() - 1)
	var ruler: Dictionary = CASTLE_RULERS[rank]
	_spawn_castle_npc("ruler", 0, MainGameState.NpcType.NOBLE, ruler["variant"], ruler["title"], "hall", zones)
	_spawn_castle_npc("consort", 0, MainGameState.NpcType.NOBLE, "queen_duchess", ruler["consort_title"], "castle", zones)
	for row: Dictionary in CASTLE_HOUSEHOLD:
		var count := rng.randi_range(row["count"].x, row["count"].y)
		for i in count:
			var variants: Array = row["variants"]
			var variant: String = variants[rng.randi() % variants.size()]
			_spawn_castle_npc(row["key"], i, row["type"], variant, row["title"], row["zone"], zones, i, count)


## zone name -> walkable cells. Patrol zones hold their ring, in order.
func _castle_zones(layout: CastleGenerator) -> Dictionary:
	var rooms := layout.rooms_in(0)
	var inside := layout.inner_cells()
	var courtyard: Array[Vector2i] = _map.castle_courtyard.duplicate()
	if courtyard.is_empty():
		# A courtyard clipped away entirely: the yard just inside the gate.
		var gate: Vector2i = layout.gate[layout.gate.size() / 2]
		for cell in inside:
			if layout.get_cell(cell) == CastleGenerator.YARD and (cell - gate).length() <= 4.0:
				courtyard.append(cell)
	var hall: Array = rooms[0] if not rooms.is_empty() else inside
	# Chests and other props stand on some of these cells; nobody should aim for one.
	return {
		"hall": _walkable_only(hall),
		"castle": _walkable_only(inside),
		"courtyard": _walkable_only(courtyard),
		"inner_patrol": _map.castle_patrol_ring(true),
		"outer_patrol": _map.castle_patrol_ring(false),
	}


func _walkable_only(cells: Array) -> Array:
	return cells.filter(func(cell: Vector2i) -> bool: return _map.is_walkable(cell))


func _spawn_castle_npc(key: String, index: int, npc_type: MainGameState.NpcType, variant: String,
		title: String, zone: String, zones: Dictionary, order: int = 0, of: int = 1) -> NPC:
	var cells: Array = zones[zone]
	if cells.is_empty():
		cells = zones["castle"]
	var patrol := zone.ends_with("_patrol")
	var tile: Vector2i
	if patrol:
		# Spread the watch evenly round the lane.
		tile = cells[(cells.size() * order / maxi(of, 1)) % cells.size()]
	else:
		tile = cells[rng.randi() % cells.size()]
	if not _map.is_walkable(tile) or TurnManager.is_tile_occupied(tile):
		tile = _free_tile_near(tile)
	var world_pos := _map.tile_to_world(tile)
	var npc := _spawn_npc(npc_type, world_pos, variant, "%s/castle.%s.%d" % [place.place_id, key, index])
	if title != "":
		npc.npc_name = title if npc.npc_name.is_empty() else "%s %s" % [title, npc.npc_name]
	npc.set_locations(world_pos)
	npc.use_routes = true
	if patrol:
		var corners := _ring_corners(cells)
		if order % 2 == 1:
			corners.reverse()
		npc.patrol_route = corners
		npc.set_schedule({0: {"state": NPC.NPCState.PATROL, "location": "post", "duration": 24}})
	else:
		npc.wander_cells.assign(cells)
		if zone != "castle":
			npc.confine_to(_bounding_rect(cells))
		npc.set_schedule({0: {"state": NPC.NPCState.WANDER, "location": "post", "duration": 24}})
	spawned_npcs.append(npc)
	return npc


## The four corners of a castle_patrol_ring, in its clockwise order.
func _ring_corners(ring: Array) -> Array[Vector2i]:
	var rect := _bounding_rect(ring)
	return [rect.position, Vector2i(rect.end.x - 1, rect.position.y),
		rect.end - Vector2i.ONE, Vector2i(rect.position.x, rect.end.y - 1)]


func _bounding_rect(cells: Array) -> Rect2i:
	if cells.is_empty():
		return Rect2i()
	var low: Vector2i = cells[0]
	var high: Vector2i = cells[0]
	for cell: Vector2i in cells:
		low = low.min(cell)
		high = high.max(cell)
	return Rect2i(low, high - low + Vector2i.ONE)


## The named residents an authored place lists in MapConfig.important_npcs.
## MapGenerator only sets authored_config for an authored tile's centre parcel.
## Killed ones come back on the next visit until NPC deaths are persisted.
func spawn_important_npcs() -> void:
	if _map == null or _map.authored_config == null:
		return
	var centre := Vector2i(MapGenerator.WIDTH / 2, MapGenerator.HEIGHT / 2)
	var configs: Array[NPCConfig] = _map.authored_config.important_npcs
	for i in configs.size():
		var config := configs[i]
		if config == null:
			continue
		var npc_id := config.npc_id
		if npc_id.is_empty():
			npc_id = "%s/important.%d" % [_area_key(), i]
			push_warning("[NPCSpawner] important_npcs[%d] of %s has no npc_id; quests can't find it" % [i, _map.authored_config.resource_path])
		var cell := config.spawn_cell if config.spawn_cell.x >= 0 and config.spawn_cell.y >= 0 else centre
		var tile := cell if _map.is_walkable(cell) and not TurnManager.is_tile_occupied(cell) else _free_tile_near(cell)
		var world_pos := _map.tile_to_world(tile)
		var npc := _spawn_npc(config.npc_type, world_pos, config.npc_variant, npc_id, _preconfigure_important.bind(config))
		npc.apply_auto_set_config(config)
		npc.set_locations(world_pos)
		spawned_npcs.append(npc)


func _preconfigure_important(npc: NPC, config: NPCConfig) -> void:
	npc.npc_name = config.npc_name
	if config.faction != "":
		npc.faction = config.faction


## Stands the keeper of each functional building inside it and ties them to its
## interior. Returns the tile positions of the buildings now spoken for, so the
## general population is not also housed in them.
func _spawn_building_keepers(area_key: String) -> Array:
	var kept: Array = []
	if _map == null or place == null:
		return kept
	for building in place.slots_of_kind("building"):
		var spec: Dictionary = BUILDING_KEEPERS.get(int(building.data.get("type", -1)), {})
		if spec.is_empty():
			continue
		var rect: Rect2i = building.data["rect"]
		var interior := _interior_rect(rect)
		if interior.size.x <= 0 or interior.size.y <= 0:
			continue
		var pos: Vector2i = rect.position
		var world_pos := _map.tile_to_world(_free_interior_tile(interior))
		var npc_id := "%s/%s.keeper" % [area_key, building.slot_id]
		var npc := _spawn_npc(spec["type"], world_pos, spec["variant"], npc_id)
		npc.set_locations(world_pos, world_pos)
		npc.confine_to(interior)
		spawned_npcs.append(npc)
		kept.append(pos)
	return kept


## The floor of a building — its footprint minus the wall ring.
func _interior_rect(footprint: Rect2i) -> Rect2i:
	return footprint.grow(-1)


## A tile inside `interior` with no furniture on it. Reads the decor layer
## rather than asking is_walkable(), because the tilemap's collision shapes are
## not registered with the physics server until the next physics step and the
## spawner runs before one has passed.
func _free_interior_tile(interior: Rect2i) -> Vector2i:
	var free: Array[Vector2i] = []
	for y in interior.size.y:
		for x in interior.size.x:
			var cell := interior.position + Vector2i(x, y)
			if _map.decor_interior.get_cell_source_id(cell) == -1:
				free.append(cell)
	if free.is_empty():
		return interior.get_center()
	return free[rng.randi() % free.size()]

## Looks up the settlement entry in MainGameState. The place id
## (make_settlement_key of map_type + overworld_tile) is the canonical key and
## is tried first; the authored map_name is kept only as a legacy fallback for
## hand-crafted entries (e.g. "town_1") saved before place ids existed.
func _find_settlement_entry() -> Dictionary:
	if not settlement_data:
		return {}
	if settlement_data.overworld_tile != Vector2i.ZERO:
		var key := MainGameState.make_settlement_key(
			int(settlement_data.map_type), settlement_data.overworld_tile)
		if MainGameState.settlements.has(key):
			return MainGameState.settlements[key]
	return MainGameState.find_settlement_by_name(settlement_data.map_name)

# ─── Wilderness spawning ───────────────────────────────────────────────────────

## Spawns whoever the encounter tables put on this tile right now — see
## EncounterResolver. `count` only applies to the legacy roll.
func spawn_wilderness_npcs(count: int = -1) -> void:
	if USE_LEGACY_WILDERNESS:
		_spawn_wilderness_legacy(count)
		return
	clear()
	if not npc_scene:
		return

	var ctx := EncounterContext.build(area_metadata, place)
	# The spawner's own rng only rolls variants the entry left open; seeding it
	# from the context keeps those in step with the encounter roll.
	rng.seed = ctx.rng.seed
	var walkable := Callable(_map, "is_walkable") if _map else Callable()
	var requests := EncounterResolver.resolve(ctx, EncounterDatabase.ambient_entries(), walkable,
		Vector2i(MapGenerator.WIDTH, MapGenerator.HEIGHT), EncounterDatabase.anchor_entries())
	_encounter_tile_key = ctx.tile_key

	_log_encounters(requests)

	var area_key := _area_key()
	var cooled := {}
	for request in requests:
		var entry: EncounterEntry = request["entry"]
		var pos := _walkable_world_pos(request["tile"])
		var npc_id := "%s/enc.%s.%d.%d" % [area_key, entry.id, request["group"], request["index"]]
		var npc := _spawn_npc(ENCOUNTER_NPC_TYPES[entry.npc_type], pos, request["variant"], npc_id)
		npc.set_locations(pos)
		npc.set_meta("spawn", {
			"entry_id": entry.id,
			"pool_id": entry.pool_id,
			"region_id": ctx.region_id,
			"tile_key": ctx.tile_key,
			"group": request["group"],
			"index": request["index"],
		})
		npc.npc_died.connect(EncounterState.record_death)
		spawned_npcs.append(npc)
		if not request["restored"] and not cooled.has(entry.id):
			cooled[entry.id] = true
			EncounterState.start_cooldown(ctx.tile_key, entry, ctx.now_hour)


## One console line naming each spawned group, e.g. "Encounter: wolf_pack x3, boar x1".
func _log_encounters(requests: Array) -> void:
	if requests.is_empty():
		print("Encounter: none")
		return
	var groups: Array = []
	var sizes := {}
	var restored := false
	for request in requests:
		var key := "%s#%d" % [request["entry"].id, request["group"]]
		if not sizes.has(key):
			groups.append(key)
			sizes[key] = 0
		sizes[key] += 1
		restored = restored or request["restored"]
	var parts: PackedStringArray = []
	for key: String in groups:
		parts.append("%s x%d" % [key.get_slice("#", 0), sizes[key]])
	print("Encounter: %s%s" % [", ".join(parts), " (survivors)" if restored else ""])


## Record who is still alive on this encounter map and where, so a revisit
## within EncounterState.REVISIT_HOURS finds them again instead of a fresh roll.
## Called on teardown and before saving.
func store_snapshot() -> void:
	if _encounter_tile_key.is_empty():
		return
	var survivors: Array = []
	for npc in spawned_npcs:
		if not is_instance_valid(npc) or not npc.is_alive() or not npc.has_meta("spawn"):
			continue
		var spawn: Dictionary = npc.get_meta("spawn")
		survivors.append({
			"entry_id": spawn["entry_id"],
			"variant": npc.npc_variant,
			"group": spawn["group"],
			"index": spawn["index"],
			"tile": _map.world_to_tile(npc.global_position) if _map else Vector2i(npc.global_position / MainGameState.TILE_SIZE),
		})
	EncounterState.store_snapshot(_encounter_tile_key, WorldClock.total_hours(), survivors)

func _spawn_wilderness_legacy(count: int = -1) -> void:
	clear()
	if not npc_scene:
		return

	var difficulty: int = int(area_metadata.get("encounter_difficulty", 1))
	if area_metadata.has("seed"):
		rng.seed = int(area_metadata["seed"])
	else:
		rng.randomize()

	# Derive count from difficulty if not provided: 2–8 creatures.
	if count < 0:
		count = clamp(2 + (difficulty - 1) * 2, 2, 8)

	var area_key := _area_key()
	for i in count:
		var npc_type := _wilderness_npc_type()
		var pos := _walkable_world_pos(_random_tile())
		var npc := _spawn_npc(npc_type, pos, "", "%s/wild.%d" % [area_key, i])
		npc.set_locations(pos)
		spawned_npcs.append(npc)

## Determines the NPC type for a wilderness spawn.
## Uses wildlife.common from area_metadata when populated; defaults to ANIMAL.
func _wilderness_npc_type() -> MainGameState.NpcType:
	var wildlife = area_metadata.get("wildlife", {})
	if wildlife is Dictionary:
		var common: Array = wildlife.get("common", [])
		if not common.is_empty():
			const TYPE_MAP = {
				"animal": MainGameState.NpcType.ANIMAL,
				"monster": MainGameState.NpcType.MONSTER,
				"bandit": MainGameState.NpcType.BANDIT,
				"soldier": MainGameState.NpcType.SOLDIER,
			}
			var pick: String = str(common[rng.randi() % common.size()]).to_lower()
			if TYPE_MAP.has(pick):
				return TYPE_MAP[pick]
	return MainGameState.NpcType.ANIMAL

# ─── Shared helpers ────────────────────────────────────────────────────────────

## `configure`, if given, is called with the NPC just before add_child, for
## anything its _ready reads (name, faction).
func _spawn_npc(npc_type: MainGameState.NpcType, world_pos: Vector2, variant: String = "", npc_id: String = "", configure := Callable()) -> NPC:
	var inst: NPC = npc_scene.instantiate()
	inst.npc_type = npc_type
	if variant.is_empty():
		variant = _get_random_variant_for_type(npc_type)
	inst.npc_variant = variant
	inst.npc_id = npc_id
	inst.culture_name_profiles = _name_profiles()
	# Neutral and lawful folk belong to whoever rules the ground under them;
	# outlaws, beasts and monsters belong to nobody and stay factionless. The
	# role has to be read off the profile table here rather than from the NPC,
	# which has not run its own _ready() yet.
	if NPC.role_for(npc_type, variant) in NPC.LAWFUL_ROLES:
		inst.faction = get_faction_for_coord(_area_coords())
	# Type, variant, id, culture and faction are all set before add_child, so the
	# NPC's own _ready applies the profile, paints on its livery, and generates a
	# name seeded off that id — the same NPC comes back the same on every revisit.
	if configure.is_valid():
		configure.call(inst)
	add_child(inst)
	inst.global_position = world_pos
	inst.add_to_group("NPCs")
	inst.owner_place = place
	if _map:
		inst.map_bounds = _map.bounds
	_stock_owned_items(inst)
	return inst


## Roll what an NPC owns from its table, once per NPC slot. The slot is the
## NPC id under the place ("npc.2.0", "b3.keeper", "wild.1"), so the same NPC
## carries the same things on every visit.
func _stock_owned_items(npc: NPC) -> void:
	if place == null:
		return
	var table_id := npc.owned_table_id()
	if table_id.is_empty():
		return
	var slot_id := npc.npc_id.trim_prefix(place.place_id + "/")
	var ctx := SpawnContext.for_slot(place, slot_id, npc.spawn_tags())
	npc.stock_inventory(ItemSpawnResolver.resolve_slot_once(table_id, ctx))


# ─── Ambient items ─────────────────────────────────────────────────────────────

## Scatter the place's ambient items — forage, debris, salvage — rolled once
## per place. Each item's tile comes from an RNG seeded by its spawn id, so it
## lies in the same spot every visit without the position being stored.
func spawn_ambient_items() -> void:
	if place == null or world_item_scene == null:
		return
	var budget := AMBIENT_BUDGET_SETTLEMENT
	if not place.has_tag("place.settlement"):
		budget = AMBIENT_BUDGET_WILDERNESS + SpawnTier.for_place(place)
	for result in ItemSpawnResolver.resolve_place_once(place, budget):
		var placement := RandomNumberGenerator.new()
		placement.seed = hash([place.tile_seed, result.spawn_id])
		var world_item: WorldItem = world_item_scene.instantiate()
		world_item.item_resource = result.item
		world_item.quantity = result.quantity
		world_item.spawn_id = result.spawn_id
		add_child(world_item)
		world_item.global_position = _walkable_world_pos(_random_tile(placement))

## Stable identifier for the area being populated, used to seed NPC ids (and so
## their names).
func _area_key() -> String:
	if place:
		return place.place_id
	return str(area_metadata.get("coords", area_metadata.get("seed", "unknown")))


## The overworld tile this local map stands on.
func _area_coords() -> Vector2i:
	var coords = area_metadata.get("coords", Vector2i.ZERO)
	return coords if coords is Vector2i else Vector2i.ZERO


## The faction that rules the overworld tile `coord`, as a `faction_id`, or ""
## where nobody holds it — unclaimed land, or a scene with no world map.
##
## Asks the live faction map rather than the metadata, because provinces change
## hands in play while the metadata was stamped on entry. The stamp is the
## fallback for scenes with no faction map to ask, and it only speaks for this
## area's own tile.
func get_faction_for_coord(coord: Vector2i) -> String:
	var factions = _faction_map()
	if factions:
		var ruler = factions.ruler_for_tile(coord)
		return ruler.faction_id if ruler else ""
	if coord == _area_coords():
		return str(area_metadata.get("ruling_faction", ""))
	return ""


## The overworld's map of organisations, or null in the test scenes and anything
## opened straight from the editor.
func _faction_map():
	var root := get_tree().current_scene
	return root.faction_map() if root and root.has_method("faction_map") else null


## Tile positions of the buildings NPCs can call home, read from the Place's
## building slots — the same list whichever pipeline built the map. Falls back
## to the generator's own record when no Place was handed over.
func _building_positions() -> Array:
	var out: Array = []
	if place:
		for slot in place.slots_of_kind("building"):
			out.append((slot.data["rect"] as Rect2i).position)
	elif _map:
		for b in _map.map_buildings:
			out.append(b["pos"])
	return out

## A random tile inside the map, kept clear of the edge.
func _random_tile(source: RandomNumberGenerator = null) -> Vector2i:
	var r := source if source else rng
	return Vector2i(
		r.randi_range(SPAWN_MARGIN_TILES, MapGenerator.WIDTH - 1 - SPAWN_MARGIN_TILES),
		r.randi_range(SPAWN_MARGIN_TILES, MapGenerator.HEIGHT - 1 - SPAWN_MARGIN_TILES)
	)

## World position of the nearest walkable tile to `tile`, so an NPC is never
## dropped inside a wall or a building footprint. Falls back to a plain tile
## conversion when there is no host MapGenerator to ask.
func _walkable_world_pos(tile: Vector2i) -> Vector2:
	if _map:
		return _map.tile_to_world(_map.nearest_walkable(tile))
	return Vector2(tile) * MainGameState.TILE_SIZE

func _assign_seed(entry: Dictionary) -> void:
	if entry.has("seed") and entry["seed"] != null:
		rng.seed = entry["seed"]
	else:
		rng.randomize()

func _get_random_variant_for_type(npc_type: MainGameState.NpcType) -> String:
	# Variant names come straight from the NPC profile table, so adding a variant
	# there is enough for the spawner to start rolling it.
	var variants: Array = NPC.variants_for(npc_type)
	if variants.is_empty():
		return "default"
	return variants[rng.randi() % variants.size()]

func _get_variant_for_role(npc_type: MainGameState.NpcType, role: String = "") -> String:
	# Helper to select appropriate variants based on role/context
	# You can expand this later with more sophisticated logic
	match npc_type:
		MainGameState.NpcType.SOLDIER:
			if role == "guard":
				return "default"
			elif role == "elite":
				return "knight"
			else:
				return _get_random_variant_for_type(npc_type)
		MainGameState.NpcType.PEASANT:
			if role == "worker":
				var workers = ["farmer", "blacksmith", "baker"]
				return workers[rng.randi() % workers.size()]
			else:
				return _get_random_variant_for_type(npc_type)
		_:
			return _get_random_variant_for_type(npc_type)
