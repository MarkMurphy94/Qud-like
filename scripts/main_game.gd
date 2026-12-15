extends Node
## The stripped-back world runs on `world_map` (scenes/alternate_mode) with no
## local areas. OverworldMap is looked up optionally for compatibility with
## older scene layouts.
@onready var world_map = get_node_or_null("world_map")
@onready var overworld_map = get_node_or_null("OverworldMap")
@onready var player: CharacterBody2D = $Player
@onready var pause: Control = $CanvasLayer/pause
## MapGenerator instance that hosts the current tile's local map.
@onready var local_scene = get_node_or_null("local_scene")
## Populates the current local map with NPCs. Lives inside local_scene.tscn so
## its NPCs share the map's lifetime.
@onready var npc_spawner = local_scene.get_node_or_null("npc_spawner") if local_scene else null
## Stands lootable containers on the cells the generator marked for them. Also
## lives inside local_scene.tscn, for the same lifetime reason.
@onready var container_spawner = local_scene.get_node_or_null("container_spawner") if local_scene else null

var _save := SaveGameResource.new()
var world_tile_data: Dictionary = {}
## Key = Vector2i tile.  Value = int seed used to generate that tile's local
## map scene. Rolled once per land tile when the world is created, then owned
## by the save file so local maps regenerate identically for a whole save.
var overworld_tile_seeds: Dictionary = {}
## Key = place_id.  Value = Array of WorldItem spawn_ids already picked up.
## Persisted through save/load to prevent re-spawning. Pre-v3 saves keyed this
## by tile ("x,y") with position-based item keys; those are still honoured.
var area_picked_up_items: Dictionary = {}
## Key = place_id.  Value = { container_id -> container dict }.
## Only containers the player has actually looted are recorded — everything
## else re-rolls from the map seed, so an untouched chest costs nothing.
var area_container_state: Dictionary = {}
## The Place describing the local map the player is in; null on the overworld.
var current_place: Place = null
## Which of the overworld tile's LocalParcel.GRID² local maps the player is in.
var current_parcel: Vector2i = LocalParcel.CENTER
## True while the player is in the Dev Room (see DevRoom).
var in_dev_room := false
## Where the player stood before the Dev Room: {in_local, tile, parcel, cell, overworld_pos}.
var _dev_return: Dictionary = {}
var _play_timer: float = 0.0        ## Accumulated play-time for the current session
var _current_slot: int = -1          ## Slot we last loaded / saved into (-1 = none)
## Province the player was last known to be standing in, so entering a new one
## can be announced once instead of every turn. See _announce_province_change().
var _last_province: int = -1
## Same, for the people whose land the player is walking through.
var _last_culture: int = -1
## Same, for whoever's writ runs where the player is standing.
var _last_faction: int = -1

# ═══════════════════════════════════════════════════════════════════════
#  LIFECYCLE
# ═══════════════════════════════════════════════════════════════════════

func _ready() -> void:
	# The local-map host starts empty and hidden — any content painted into the
	# scene in the editor is test data, and its collision would bleed through
	# into the overworld (tile collision ignores visibility).
	if local_scene:
		local_scene.clear_all_layers()
		local_scene.visible = false
	_spawn_message_log()
	EncounterState.world = self
	create_or_load_save()
	TurnManager.turn_resolved.connect(_on_turn_resolved)
	player.died.connect(_on_player_died)
	# Check if the main menu requested we load a specific slot
	if MainGameState.has_meta("pending_load_slot"):
		var slot: int = MainGameState.get_meta("pending_load_slot")
		MainGameState.remove_meta("pending_load_slot")
		# Defer so the scene tree is fully set up first
		call_deferred("load_game_from_slot", slot)
	else:
		# Deferred behind the player's own grid snap, so the start position is final.
		_checkpoint_here.call_deferred()
		if MainGameState.has_meta("pending_dev_room"):
			MainGameState.remove_meta("pending_dev_room")
			enter_dev_room.call_deferred()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("toggle_provinces"):
		_toggle_province_overlay()
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("toggle_cultures"):
		_toggle_culture_overlay()
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed("toggle_factions"):
		_toggle_faction_overlay()
		get_viewport().set_input_as_handled()

## The turn log lives with the game scene rather than as an autoload so it dies
## with the run and never overlaps the main menu.
func _spawn_message_log() -> void:
	var scene: PackedScene = load("res://scenes/message_log.tscn")
	if scene == null:
		push_warning("[MainGame] message_log.tscn not found")
		return
	add_child(scene.instantiate())

func _process(delta: float) -> void:
	_play_timer += delta

# ═══════════════════════════════════════════════════════════════════════
#  PROVINCES, CULTURES AND FACTIONS
# ═══════════════════════════════════════════════════════════════════════

## The overworld's political map, or null in scene layouts that have none.
func province_map():
	return world_map.get_node_or_null("provinces") if world_map else null


## The overworld's map of peoples, or null in scene layouts that have none.
func culture_map():
	return world_map.get_node_or_null("cultures") if world_map else null


## The overworld's map of organisations, or null in scene layouts that have none.
func faction_map():
	return world_map.get_node_or_null("factions") if world_map else null


func _toggle_province_overlay() -> void:
	var provinces = province_map()
	if provinces == null:
		return
	var shown := bool(provinces.toggle_overlay())
	TurnManager.log_message("Political map %s." % ("shown" if shown else "hidden"), "info")


func _toggle_culture_overlay() -> void:
	var cultures = culture_map()
	if cultures == null:
		return
	var shown := bool(cultures.toggle_overlay())
	TurnManager.log_message("Culture map %s." % ("shown" if shown else "hidden"), "info")


func _toggle_faction_overlay() -> void:
	var factions = faction_map()
	if factions == null:
		return
	var shown := bool(factions.toggle_overlay())
	TurnManager.log_message("Faction map %s." % ("shown" if shown else "hidden"), "info")


## Name the territory the player walks into. Driven off resolved turns rather
## than a per-frame position check, because that is the only time the player's
## tile can have changed.
func _on_turn_resolved(_world_time: int) -> void:
	_announce_province_change()
	_announce_culture_change()
	_announce_faction_change()


func _announce_province_change() -> void:
	var provinces = province_map()
	if provinces == null or player == null or player.in_local_area:
		return
	var current := int(provinces.province_at(world_map.world_to_tile(player.global_position)))
	if current == _last_province:
		return
	_last_province = current
	var province = provinces.get_province(current)
	if province == null:
		return
	var holder: String = "" if province.ruling_faction == "unclaimed" else " (%s)" % province.ruling_faction
	TurnManager.log_message("You enter %s%s." % [province.display_name, holder], "info")


## Name the people whose land the player crosses into. Separate from the
## province announcement because the two borders deliberately do not line up.
func _announce_culture_change() -> void:
	var cultures = culture_map()
	if cultures == null or player == null or player.in_local_area:
		return
	var current := int(cultures.culture_at(world_map.world_to_tile(player.global_position)))
	if current == _last_culture:
		return
	_last_culture = current
	var culture = cultures.get_culture(current)
	if culture == null:
		return
	TurnManager.log_message("This is %s country." % culture.display_name, "info")


## Name whoever's writ runs here. Ruled land names its holder and the liege
## behind them; land that is only influenced says so in weaker words, because
## that difference is the whole point of the faction map.
func _announce_faction_change() -> void:
	var factions = faction_map()
	if factions == null or player == null or player.in_local_area:
		return
	var tile: Vector2i = world_map.world_to_tile(player.global_position)
	var current := int(factions.faction_at(tile))
	if current == _last_faction:
		return
	_last_faction = current
	var faction = factions.get_faction(current)
	if faction == null:
		return
	if int(factions.ruler_at(tile)) != current:
		TurnManager.log_message("%s hold sway here." % faction.display_name, "info")
		return
	var liege = factions.liege_of(faction.faction_id)
	var sworn: String = "" if liege == null else ", sworn to %s" % liege.display_name
	var failed: String = " \u2014 or claims to" if faction.causes_failed_state() else ""
	TurnManager.log_message("%s rules here%s%s." % [faction.display_name, sworn, failed], "info")

# ═══════════════════════════════════════════════════════════════════════
#  DETERMINISTIC SEED
# ═══════════════════════════════════════════════════════════════════════

func _deterministic_seed(settlement_type: int, pos: Vector2i) -> int:
	var v := int(settlement_type) * 83492791 ^ (pos.x * 73856093) ^ (pos.y * 19349663)
	return abs(v) # stable across runs

func create_or_load_save():
	# On a fresh "New Game" there is no slot yet — just initialise defaults.
	# When the player explicitly picks "Load Game" from the menu / pause screen
	# load_game_slot(slot) is called instead.
	_save = SaveGameResource.new()
	_save.player_overworld_position = player.global_position
	_save.player_current_scene_path = get_tree().current_scene.scene_file_path
	area_picked_up_items.clear()  # fresh world — nothing picked up yet
	area_container_state.clear()  # …and nothing looted
	MainGameState.spawn_records.clear()  # …and nothing rolled
	TurnManager.world_time = 0
	WorldClock.sync()
	EncounterState.reset()  # …and every population at its starting size
	QuestManager.reset()  # …and no quests taken
	Dialogic.VAR.reset()
	generate_world_metadata()
	generate_overworld_tile_seeds()

## Roll a permanent local-map seed for every land tile of the overworld.
## Called once on "New Game"; on "Load Game" the seeds come back from the save
## file instead. Existing entries are never re-rolled, so calling this on a
## loaded world only fills in tiles that gained land since the save was made.
func generate_overworld_tile_seeds() -> void:
	if world_map == null:
		return
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var bounds: Rect2i = world_map.bounds
	var added := 0
	for y in range(bounds.position.y, bounds.end.y):
		for x in range(bounds.position.x, bounds.end.x):
			var tile := Vector2i(x, y)
			if overworld_tile_seeds.has(tile):
				continue
			if not world_map.is_land(tile):
				continue
			overworld_tile_seeds[tile] = rng.randi()
			added += 1
	if added > 0:
		print("[MainGame] Rolled local-map seeds for %d land tiles (%d total)"
			% [added, overworld_tile_seeds.size()])

## The permanent local-map seed for an overworld tile, or -1 for water /
## off-map tiles that have no local map.
func get_tile_seed(tile: Vector2i) -> int:
	return overworld_tile_seeds.get(tile, -1)

func _terrain_for_tile(tile: Vector2i) -> int:
	if local_scene == null:
		return 0
	if world_map and world_map.mountains.get_cell_source_id(tile) != -1:
		return local_scene.OverworldTile.MOUNTAIN
	return local_scene.OverworldTile.GRASS

func _settlement_density_for_tile(tile: Vector2i) -> int:
	if world_map == null or not world_map.has_method("settlement_density_at"):
		return -1
	return int(world_map.settlement_density_at(tile))

func _tile_has_settlement(tile: Vector2i) -> bool:
	return _settlement_density_for_tile(tile) >= 0

func _tile_is_forest(tile: Vector2i) -> bool:
	if world_map == null:
		return false
	var forests_layer: TileMapLayer = world_map.get_node_or_null("forests")
	return forests_layer != null and forests_layer.get_cell_source_id(tile) != -1

func _build_local_map_metadata(tile: Vector2i, seed_value: int, base_metadata: Dictionary = {}) -> Dictionary:
	var meta: Dictionary = base_metadata.duplicate(true)
	var terrain: int = _terrain_for_tile(tile)
	meta["coords"] = tile
	meta["seed"] = seed_value
	meta["terrain"] = terrain
	meta["biome"] = world_map.biome_at(tile) if world_map else "temperate"

	var overworld_data: Dictionary = {}
	var existing_overworld = meta.get("overworld", {})
	if existing_overworld is Dictionary:
		overworld_data = (existing_overworld as Dictionary).duplicate(true)
	var settlement_density := _settlement_density_for_tile(tile)
	overworld_data["settlement_density"] = settlement_density
	overworld_data["has_settlement"] = settlement_density >= 0
	overworld_data["is_forest"] = _tile_is_forest(tile)
	overworld_data["terrain"] = terrain
	overworld_data["biome"] = meta["biome"]
	meta["overworld"] = overworld_data

	# Resolve the tile's people here, once, rather than handing the culture map
	# down to every system that names something.
	var cultures = culture_map()
	var culture = cultures.culture_for_tile(tile) if cultures else null
	meta["culture_id"] = culture.culture_id if culture else ""
	meta["name_profiles"] = {
		"place": Culture.profile_for(culture, "place"),
		"npc": Culture.profile_for(culture, "npc"),
	}

	# Whoever holds this ground. Lawful locals are spawned into it, so it is the
	# ruler rather than whoever merely has influence here — a house's writ is
	# what makes a guard its guard, not its reputation.
	var factions = faction_map()
	var ruler = factions.ruler_for_tile(tile) if factions else null
	meta["ruling_faction"] = ruler.faction_id if ruler else ""

	_add_encounter_metadata(meta, tile, settlement_density >= 0)

	# Keep top-level aliases for backward-compatible readers.
	meta["settlement_density"] = settlement_density
	meta["has_settlement"] = overworld_data["has_settlement"]
	meta["is_forest"] = overworld_data["is_forest"]
	return meta

## Metadata for one parcel of a tile's local-map block. The centre is the tile's
## map as it always was; the ring keeps the tile's land, people and roads but
## drops what stands in the centre — settlement, castle, camp, dungeon, farm.
func _build_parcel_metadata(tile: Vector2i, parcel: Vector2i, base_metadata: Dictionary = {}) -> Dictionary:
	var meta := _build_local_map_metadata(tile, get_tile_seed(tile), base_metadata)
	meta["parcel"] = parcel
	if not meta.has("road_exits"):
		meta["road_exits"] = _road_exits_into_settlement(tile)
	if LocalParcel.is_center(parcel):
		return meta
	meta["seed"] = LocalParcel.seed_for(int(meta["seed"]), parcel)
	meta["road_exits"] = LocalParcel.road_exits_for(int(meta["road_exits"]), parcel)
	if bool(meta.get("has_settlement", false)):
		meta["near_settlement"] = true
	meta["settlement_density"] = -1
	meta["has_settlement"] = false
	meta["overworld"]["settlement_density"] = -1
	meta["overworld"]["has_settlement"] = false
	meta.erase("name")
	for feature: String in ["camp", "dungeon_entrance", "farm_plot", "ruins"]:
		var data = meta.get(feature)
		if data is Dictionary:
			data = (data as Dictionary).duplicate()
			data["exists"] = false
			meta[feature] = data
	return meta

## A settlement tile's exits: toward every neighbouring road or settlement, so
## the roads crossing its outer parcels run on into the town.
func _road_exits_into_settlement(tile: Vector2i) -> int:
	if not _tile_has_settlement(tile):
		return 0
	var exits := 0
	var dirs := {
		MapConfig.RoadExit.NORTH: Vector2i.UP,
		MapConfig.RoadExit.EAST: Vector2i.RIGHT,
		MapConfig.RoadExit.SOUTH: Vector2i.DOWN,
		MapConfig.RoadExit.WEST: Vector2i.LEFT,
	}
	for bit: int in dirs:
		var n: Vector2i = tile + dirs[bit]
		if _is_road(n) or _tile_has_settlement(n):
			exits |= bit
	return exits

# ═══════════════════════════════════════════════════════════════════════
#  ENCOUNTER METADATA AND REGIONS
# ═══════════════════════════════════════════════════════════════════════

const CAMP_CHANCE := 0.04
const DUNGEON_CHANCE := 0.03
## Who pitches camp in which biome; biomes not listed use "default".
const CAMP_OWNERS := {
	"default": ["bandit", "wolf_den"],
	"boreal": ["wolf_den", "wolf_den", "bandit"],
	"arctic": ["wolf_den"],
	"desert": ["bandit"],
	"savannah": ["bandit"],
}
const CAMP_SIZES: Array[String] = ["small", "small", "medium", "large"]
## Overworld tiles per side of a region cell, for land no province holds.
const REGION_CELL := 8

## region_id -> Array[Vector2i] of land tiles; built on first use.
var _region_tiles: Dictionary = {}
## region_id -> Array[String] of regions sharing a tile edge with it.
var _region_neighbours: Dictionary = {}
## region_id -> its most common biome; built on first use.
var _region_biomes: Dictionary = {}


## Stamp what the encounter spawner reads but the stripped-back world has no
## stored data for: region, roads, camp, dungeon and difficulty. Keys already in
## `meta` win, so a saved tile record is never overridden. Every roll is drawn
## whether used or not, so one key being present never shifts the others.
func _add_encounter_metadata(meta: Dictionary, tile: Vector2i, has_settlement: bool) -> void:
	if not meta.has("region_id") or str(meta["region_id"]).is_empty():
		meta["region_id"] = region_for_tile(tile)
	meta["near_road"] = _is_road(tile) or _any_neighbour(tile, _is_road)
	meta["near_settlement"] = _any_neighbour(tile, _tile_has_settlement)

	var rng := RandomNumberGenerator.new()
	rng.seed = hash([int(meta.get("seed", 0)), "encounter_meta"])
	var camp_roll := rng.randf()
	var owner_roll := rng.randi()
	var size_roll := rng.randi()
	var dungeon_roll := rng.randf()
	var depth_roll := rng.randi()
	var difficulty_roll := rng.randi()
	if has_settlement:
		return

	if not meta.has("road_exits"):
		meta["road_exits"] = _road_exits_for_tile(tile)
	if not meta.has("camp"):
		var owners: Array = CAMP_OWNERS.get(str(meta.get("biome", "")), CAMP_OWNERS["default"])
		meta["camp"] = {
			"exists": camp_roll < CAMP_CHANCE,
			"owner": owners[owner_roll % owners.size()],
			"size": CAMP_SIZES[size_roll % CAMP_SIZES.size()],
			"permanence": 0.25,
		}
	if not meta.has("dungeon_entrance"):
		meta["dungeon_entrance"] = {"exists": dungeon_roll < DUNGEON_CHANCE, "depth_hint": 1 + depth_roll % 3, "theme": "ruins"}
	if not meta.has("encounter_difficulty"):
		meta["encounter_difficulty"] = 1 + difficulty_roll % 3


## A road marker: anything on the locations layer that is not a settlement.
func _is_road(tile: Vector2i) -> bool:
	return world_map != null and world_map.has_location(tile) and not _tile_has_settlement(tile)


func _any_neighbour(tile: Vector2i, test: Callable) -> bool:
	for dir: Vector2i in [Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT]:
		if test.call(tile + dir):
			return true
	return false


## Exits toward every road or settlement next to a road tile. Off-road tiles
## get none, even beside a road, so a road only runs where it is painted.
func _road_exits_for_tile(tile: Vector2i) -> int:
	if not _is_road(tile):
		return 0
	var exits := 0
	var dirs := {
		MapConfig.RoadExit.NORTH: Vector2i.UP,
		MapConfig.RoadExit.EAST: Vector2i.RIGHT,
		MapConfig.RoadExit.SOUTH: Vector2i.DOWN,
		MapConfig.RoadExit.WEST: Vector2i.LEFT,
	}
	for bit: int in dirs:
		var n: Vector2i = tile + dirs[bit]
		if _is_road(n) or _tile_has_settlement(n):
			exits |= bit
	return exits


## The population region a tile belongs to: its province, or for land no
## province holds, a coarse REGION_CELL grid cell.
func region_for_tile(tile: Vector2i) -> String:
	var provinces = province_map()
	var id := int(provinces.province_at(tile)) if provinces else -1
	if id >= 0:
		return "prov_%d" % id
	return "wild_%d_%d" % [floori(tile.x / float(REGION_CELL)), floori(tile.y / float(REGION_CELL))]


func region_tiles(region_id: String) -> Array:
	_ensure_region_index()
	return _region_tiles.get(region_id, [])


func region_neighbours(region_id: String) -> Array:
	_ensure_region_index()
	return _region_neighbours.get(region_id, [])


## The biome most of a region's tiles share, or "" if none has art for one.
func region_biome(region_id: String) -> String:
	if _region_biomes.has(region_id):
		return _region_biomes[region_id]
	var tally := {}
	for tile: Vector2i in region_tiles(region_id):
		var biome: String = world_map.biome_at(tile)
		if not biome.is_empty():
			tally[biome] = int(tally.get(biome, 0)) + 1
	var best := ""
	for biome: String in tally:
		if best.is_empty() or tally[biome] > tally[best]:
			best = biome
	_region_biomes[region_id] = best
	return best


func _ensure_region_index() -> void:
	if not _region_tiles.is_empty() or world_map == null:
		return
	var bounds: Rect2i = world_map.bounds
	for y in range(bounds.position.y, bounds.end.y):
		for x in range(bounds.position.x, bounds.end.x):
			var tile := Vector2i(x, y)
			if not world_map.is_land(tile):
				continue
			var region := region_for_tile(tile)
			if not _region_tiles.has(region):
				_region_tiles[region] = []
				_region_neighbours[region] = []
			_region_tiles[region].append(tile)
			for n: Vector2i in [tile + Vector2i.LEFT, tile + Vector2i.UP]:
				if not world_map.is_land(n):
					continue
				var other := region_for_tile(n)
				if other != region and _region_neighbours.has(other) and not other in _region_neighbours[region]:
					_region_neighbours[region].append(other)
					_region_neighbours[other].append(region)

# ═════════════════════════════════════════════════════════════════════
#  LOCAL MAP ENTER / EXIT
# ═════════════════════════════════════════════════════════════════════

## Descend into the centre parcel of the overworld tile the player is standing
## on. No-op for tiles without a seed (water/off-map).
func enter_local_map() -> void:
	if local_scene == null or world_map == null or player.in_local_area:
		return
	var tile: Vector2i = player.get_current_tile()
	if get_tile_seed(tile) == -1:
		print("[MainGame] No local map for tile %s" % tile)
		return
	player.cancel_navigation()
	world_map.visible = false
	var parcel := LocalParcel.CENTER
	var cell := Vector2i(local_scene.WIDTH / 2, local_scene.HEIGHT / 2)
	# Going straight back down where you came up resumes where you left off.
	if _last_local_exit.has("tile") and _last_local_exit["tile"] == tile:
		parcel = _last_local_exit["parcel"]
		cell = _last_local_exit["cell"]
	_last_local_exit = {}
	await _load_local_map(tile, parcel, cell)

## Where the player last surfaced from a local map: {tile, parcel, cell}, or {}.
## Consumed by the next descent.
var _last_local_exit: Dictionary = {}

## Guards travel_to_adjacent_map while a map is being swapped in.
var _travelling := false

## Walk off the edge of the current local map onto the neighbouring parcel,
## which may belong to the next overworld tile. The player keeps their row or
## column and arrives on the facing edge.
func travel_to_adjacent_map(dir: Vector2i) -> void:
	if in_dev_room:
		exit_dev_room()
		return
	if local_scene == null or not player.in_local_area or _travelling:
		return
	var dest := LocalParcel.step(player.overworld_tile, current_parcel, dir)
	var tile: Vector2i = dest["tile"]
	if get_tile_seed(tile) == -1:
		TurnManager.log_message("There is no way %s from here." % LocalParcel.direction_name(dir), "info")
		return

	var arrival: Vector2i = player.get_current_tile()
	if dir.x > 0:
		arrival.x = 0
	elif dir.x < 0:
		arrival.x = local_scene.WIDTH - 1
	if dir.y > 0:
		arrival.y = 0
	elif dir.y < 0:
		arrival.y = local_scene.HEIGHT - 1

	_travelling = true
	player.cancel_navigation()
	# Hostiles at the player's side give chase across the edge.
	var pursuers: Array = npc_spawner.take_pursuers(player) if npc_spawner else []
	_unload_local_map()
	await _load_local_map(tile, dest["parcel"], arrival)
	if npc_spawner and not pursuers.is_empty():
		npc_spawner.receive_pursuers(pursuers, player.get_current_tile())
	_travelling = false
	TurnManager.take_player_action()

## Generate and populate one parcel's local map and put the player on the
## walkable cell nearest `arrival`. The previous map must already be unloaded.
func _load_local_map(tile: Vector2i, parcel: Vector2i, arrival: Vector2i) -> void:
	var crossed_tile = player.in_local_area and tile != player.overworld_tile
	player.overworld_tile = tile
	# Resurfacing lands on whichever overworld tile the player has walked into.
	player.overworld_tile_pos = world_map.tile_to_world(tile)
	current_parcel = parcel

	var meta := _build_parcel_metadata(tile, parcel)
	local_scene.generate_local_map(meta)
	local_scene.clear_around_doors()
	current_place = local_scene.build_place()
	print("[MainGame] Place:\n%s" % current_place.describe())
	QuestManager.on_place_entered(current_place)

	local_scene.visible = true
	player.in_local_area = true
	player.world_map = local_scene

	# Freshly painted tile collision registers on the next physics step — wait
	# for it so spawn placement and the nav grid see the real geometry.
	await get_tree().physics_frame
	var spawn: Vector2i = local_scene.player_arrival_cell(arrival)
	if local_scene.clear_blocking_around(spawn, true) > 0:
		# Erased tiles drop their collision on the next physics step; the nav
		# grid built below has to see the cleared ground.
		await get_tree().physics_frame
	player.global_position = local_scene.tile_to_world(spawn)
	player.snap_to_grid()
	player.update_camera_limits()
	player.rebuild_nav_grid()
	if npc_spawner:
		npc_spawner.populate_local_map(meta, current_place)
	if container_spawner:
		container_spawner.populate_local_map(current_place, _container_state_for_place(current_place))
	_apply_area_pickup_records(current_place, local_scene)
	if LocalParcel.is_center(parcel):
		_record_settlement_visit(tile)
	if crossed_tile:
		var town := settlement_name_at(tile)
		if town != "":
			TurnManager.log_message("You approach %s." % town, "info")
	print("[MainGame] Entered local map for tile %s parcel %s (seed %d)" % [tile, parcel, int(meta["seed"])])

## Return to the overworld tile the player descended from.
func exit_local_map() -> void:
	if in_dev_room:
		await exit_dev_room()
		return
	if world_map == null or not player.in_local_area:
		return
	_last_local_exit = {
		"tile": player.overworld_tile,
		"parcel": current_parcel,
		"cell": player.get_current_tile(),
	}
	_teardown_local_area()
	player.cancel_navigation()
	player.global_position = player.overworld_tile_pos

	await get_tree().physics_frame
	player.snap_to_grid()
	player.update_camera_limits()
	player.rebuild_nav_grid()
	print("[MainGame] Returned to overworld tile %s" % player.overworld_tile)

## Drop the current local map and put the overworld back, leaving the player's
## position to the caller.
func _teardown_local_area() -> void:
	_unload_local_map()
	if world_map:
		world_map.visible = true
	player.in_local_area = false
	player.world_map = world_map
	current_parcel = LocalParcel.CENTER

## Drop the current local map's NPCs, containers and tiles, keeping the records
## of what was looted and who survived.
func _unload_local_map() -> void:
	if npc_spawner:
		# NPCs belong to the map that is being torn down; leaving them alive would
		# strand them under a hidden local_scene.
		npc_spawner.clear()
	# Harvest looted containers before the spawner drops them, or the record of
	# what the player emptied dies with the map.
	_store_container_state()
	if container_spawner:
		container_spawner.clear()
	current_place = null
	if local_scene:
		# Wiping the layers also drops their collision, which would otherwise
		# keep blocking overworld tiles while the local map sits hidden.
		local_scene.clear_all_layers()
		local_scene.visible = false

func toggle_dev_room() -> void:
	if in_dev_room:
		await exit_dev_room()
	else:
		await enter_dev_room()

## Swap whatever map the player is on for the Dev Room, remembering where to
## put them back.
func enter_dev_room() -> void:
	if local_scene == null or in_dev_room or _travelling:
		return
	_travelling = true
	player.cancel_navigation()
	var was_local: bool = player.in_local_area
	_dev_return = {
		"in_local": was_local,
		"tile": _player_overworld_tile(),
		"parcel": current_parcel,
		"cell": player.get_current_tile(),
		"overworld_pos": player.overworld_tile_pos if was_local else player.global_position,
	}
	if was_local:
		_unload_local_map()
	else:
		player.overworld_tile = _dev_return["tile"]
		player.overworld_tile_pos = _dev_return["overworld_pos"]
	in_dev_room = true
	if world_map:
		world_map.visible = false

	var arrival: Vector2i = local_scene.generate_dev_room()
	current_place = local_scene.build_place()
	local_scene.visible = true
	player.in_local_area = true
	player.world_map = local_scene

	# Same wait as _load_local_map: the painted collision lands next physics step.
	await get_tree().physics_frame
	var spawn: Vector2i = local_scene.player_arrival_cell(arrival)
	player.global_position = local_scene.tile_to_world(spawn)
	player.snap_to_grid()
	player.update_camera_limits()
	player.rebuild_nav_grid()
	if container_spawner:
		container_spawner.populate_local_map(current_place)
	_travelling = false
	TurnManager.log_message("You enter the Dev Room. Walk off any edge to leave.", "info")

## Leave the Dev Room for wherever the player entered it from.
func exit_dev_room() -> void:
	if not in_dev_room or _travelling:
		return
	_travelling = true
	player.cancel_navigation()
	var back := _dev_return
	_dev_return = {}
	in_dev_room = false
	if back.get("in_local", false):
		_unload_local_map()
		await _load_local_map(back["tile"], back["parcel"], back["cell"])
	else:
		_teardown_local_area()
		player.global_position = back.get("overworld_pos", player.overworld_tile_pos)
		await get_tree().physics_frame
		player.snap_to_grid()
		player.update_camera_limits()
		player.rebuild_nav_grid()
	_travelling = false
	TurnManager.log_message("You leave the Dev Room.", "info")

## First-visit hook for procedural wilderness tiles. Rolls the tile's
## permanent seed on the first descent (replacing the derived placeholder from
## generate_world_metadata) and stamps discovery state. Rolled seeds are saved
## with discovered tiles and restored on load, so an already-visited area
## survives future changes to worldgen formulas or the overworld map.
func prepare_tile_visit(tile: Vector2i) -> TileMetadata:
	var meta: TileMetadata = world_tile_data.get(tile)
	if meta == null:
		return null
	var now := int(Time.get_unix_time_from_system())
	if not meta.discovered:
		meta.seed = randi()
		meta.discovered = true
		meta.generated_at = now
	meta.last_visited = now
	return meta

# ═══════════════════════════════════════════════════════════════════════
#  SAVE / LOAD — MULTI-SLOT
# ═══════════════════════════════════════════════════════════════════════

## Gather *all* game state into a SaveGameResource and write it to the given slot.
func save_game_to_slot(slot: int, slot_name: String = "") -> void:
	if in_dev_room:
		TurnManager.log_message("You can't save in the Dev Room.", "info")
		return
	_save.slot_index = slot
	if slot_name != "":
		_save.slot_name = slot_name
	elif _save.slot_name == "":
		_save.slot_name = "Save %d" % (slot + 1)

	_capture_world_state(_save)
	_save.checkpoint = _checkpoint

	# ── Play time ──────────────────────────────────────────────
	_save.play_time_seconds += _play_timer
	_play_timer = 0.0

	_save.write_to_slot(slot)
	_current_slot = slot
	print("[SaveSystem] Saved to slot %d  (%s)" % [slot, _save.slot_name])

## Copy the live world into `res`. Shared by slot saves and respawn checkpoints;
## slot metadata and play time are the caller's business.
func _capture_world_state(res: SaveGameResource) -> void:
	# ── Player position ────────────────────────────────────────
	res.player_overworld_position = player.overworld_tile_pos if player.in_local_area else player.global_position
	res.player_in_local_area = player.in_local_area
	res.player_overworld_tile = player.overworld_tile
	if player.in_local_area:
		res.player_local_position = player.global_position
	else:
		res.player_local_position = Vector2.ZERO
	res.player_current_scene_path = get_tree().current_scene.scene_file_path

	# ── Player stats ───────────────────────────────────────────
	res.player_health = player.current_health
	res.player_max_health = player.max_health
	res.player_mana = player.current_mana
	res.player_max_mana = player.max_mana
	res.player_stamina = player.current_stamina
	res.player_max_stamina = player.max_stamina
	res.player_gold = player.gold

	# ── Inventory ──────────────────────────────────────────────
	if player.inventory:
		res.inventory_data = player.inventory.to_dict()

	# ── Spells ─────────────────────────────────────────────────
	var paths := PackedStringArray()
	for spell in player.learned_spells:
		if spell.resource_path != "":
			paths.append(spell.resource_path)
	res.learned_spell_paths = paths

	# ── World tile metadata (only discovered / visited tiles) ──
	res.world_tile_data.clear()
	for pos_key in world_tile_data:
		var meta: TileMetadata = world_tile_data[pos_key]
		if meta.discovered:
			var key_str := "%d,%d" % [pos_key.x, pos_key.y]
			res.world_tile_data[key_str] = meta.to_dict()

	# ── Settlements ────────────────────────────────────────────
	res.settlements_data = MainGameState.settlements.duplicate(true)
	# ── Province ownership ─────────────────────────────────────
	# Only who holds what: the borders themselves are regrown on load.
	var provinces = province_map()
	if provinces:
		res.province_ownership = provinces.ownership_dict()
	# ── Overworld tile seeds ─────────────────────────────────
	res.overworld_tile_seeds.clear()
	for tile: Vector2i in overworld_tile_seeds:
		res.overworld_tile_seeds["%d,%d" % [tile.x, tile.y]] = overworld_tile_seeds[tile]
	# ── Item pickup records ─────────────────────────────────────
	res.area_picked_up_items = area_picked_up_items.duplicate(true)
	# ── Container records ───────────────────────────────────────
	# The live map's containers are only in memory until now.
	if player.in_local_area:
		_store_container_state()
	res.area_container_state = area_container_state.duplicate(true)
	res.spawn_records = MainGameState.spawn_records.duplicate(true)
	res.world_time = TurnManager.world_time
	if player.in_local_area and npc_spawner:
		npc_spawner.store_snapshot()
	res.spawn_state = EncounterState.to_dict()
	res.quest_state = QuestManager.to_dict()
	res.dialogic_vars = Dialogic.current_state_info.get("variables", {}).duplicate(true)

	# ── Local-area bookmark (so we can re-enter on load) ───────
	res.local_area_settlement_path = ""
	res.player_local_parcel = current_parcel if player.in_local_area else LocalParcel.CENTER
	res.last_local_exit = _last_local_exit.duplicate()
	if player.in_local_area and local_scene:
		var meta: TileMetadata = world_tile_data.get(player.overworld_tile)
		res.local_area_metadata = _build_parcel_metadata(
			player.overworld_tile, current_parcel, meta.to_dict() if meta else {})
	else:
		res.local_area_metadata = {}

## Load all state from a specific slot and apply it.
func load_game_from_slot(slot: int) -> bool:
	var loaded := SaveGameResource.load_slot(slot)
	if loaded == null:
		push_warning("[SaveSystem] Slot %d does not exist." % slot)
		return false

	_save = loaded
	_current_slot = slot
	_play_timer = 0.0
	if _save.version < SaveGameResource.SAVE_VERSION:
		push_warning("[SaveSystem] Slot %d is a v%d save; tile-keyed pickup and container records will be migrated as areas are revisited" % [slot, _save.version])

	await _apply_world_state(_save)
	_checkpoint = _save.checkpoint.deep_copy() if _save.checkpoint else null
	if _checkpoint == null:
		# Saved before respawning existed: the load point is the best haven there is.
		_checkpoint_here()
	print("[SaveSystem] Loaded slot %d  (%s)" % [slot, _save.slot_name])
	return true

## Variables declared in Dialogic since the save was made get their defaults.
func _restore_dialogic_vars(saved: Dictionary) -> void:
	if saved.is_empty():
		Dialogic.VAR.reset()
		return
	var defaults: Dictionary = ProjectSettings.get_setting("dialogic/variables", {}).duplicate(true)
	Dialogic.current_state_info["variables"] = Dialogic.VAR.merge_folder(saved.duplicate(true), defaults)

## Replace the live world with the one recorded in `res`. Used by slot loads
## and by respawning; nothing here touches slot metadata or play time.
func _apply_world_state(res: SaveGameResource) -> void:
	# The current local map goes first, while its own records are still the
	# live ones — tearing it down later would fold its state into the restored
	# records, and spawning on top of it would leave its NPCs standing.
	in_dev_room = false
	_dev_return = {}
	if player.in_local_area:
		_teardown_local_area()
	_last_local_exit = res.last_local_exit.duplicate()

	# ── Settlements ────────────────────────────────────────────
	if not res.settlements_data.is_empty():
		MainGameState.load_settlements(res.settlements_data)

	# ── Province ownership ─────────────────────────────────────
	# The provinces were already grown from the map when world_map entered the
	# tree; this only hands them back to their owners.
	var provinces = province_map()
	if provinces and not res.province_ownership.is_empty():
		provinces.apply_ownership(res.province_ownership)
	_last_province = -1

	# ── Item pickup records ─────────────────────────────────────
	area_picked_up_items = res.area_picked_up_items.duplicate(true)
	area_container_state = res.area_container_state.duplicate(true)
	MainGameState.spawn_records = res.spawn_records.duplicate(true)
	TurnManager.world_time = res.world_time
	WorldClock.sync()
	EncounterState.from_dict(res.spawn_state)
	QuestManager.from_dict(res.quest_state)
	_restore_dialogic_vars(res.dialogic_vars)
	# ── Overworld tile seeds ─────────────────────────────────
	overworld_tile_seeds.clear()
	for key_str in res.overworld_tile_seeds:
		var parts := (key_str as String).split(",")
		if parts.size() == 2:
			overworld_tile_seeds[Vector2i(int(parts[0]), int(parts[1]))] = int(res.overworld_tile_seeds[key_str])
	# Older saves (or map edits) may leave land tiles unseeded — top them up
	# without touching the seeds that were restored above.
	generate_overworld_tile_seeds()
	# ── World metadata ─────────────────────────────────────────
	generate_world_metadata()
	# Overlay saved discovered-tile state on top of the freshly-generated metadata
	for key_str in res.world_tile_data:
		var parts := (key_str as String).split(",")
		if parts.size() == 2:
			var pos := Vector2i(int(parts[0]), int(parts[1]))
			if world_tile_data.has(pos):
				var saved_meta: Dictionary = res.world_tile_data[key_str]
				var meta: TileMetadata = world_tile_data[pos]
				meta.discovered = saved_meta.get("discovered", false)
				meta.last_visited = saved_meta.get("last_visited", 0)
				meta.dynamic_state = saved_meta.get("dynamic_state", meta.dynamic_state)
				meta.flags = saved_meta.get("flags", meta.flags)
				# Restore the seed rolled on first visit so already-explored
				# areas regenerate identically in this save, even if worldgen
				# formulas or the overworld map change between game versions.
				meta.seed = saved_meta.get("seed", meta.seed)
				meta.generated_at = saved_meta.get("generated_at", meta.generated_at)

	# ── Player stats ───────────────────────────────────────────
	player.current_health = res.player_health
	player.max_health = res.player_max_health
	player.current_mana = res.player_mana
	player.max_mana = res.player_max_mana
	player.current_stamina = res.player_stamina
	player.max_stamina = res.player_max_stamina
	player.gold = res.player_gold

	player.hud.update_hp(player.current_health, player.max_health)
	player.hud.update_mp(player.current_mana, player.max_mana)
	player.hud.update_sp(player.current_stamina, player.max_stamina)
	player.hud.refresh_clock()

	# ── Inventory ──────────────────────────────────────────────
	if not res.inventory_data.is_empty() and player.inventory:
		player.inventory.from_dict(res.inventory_data)

	# ── Spells ─────────────────────────────────────────────────
	player.learned_spells.clear()
	for path in res.learned_spell_paths:
		var spell: Spell = load(path) as Spell
		if spell:
			player.learned_spells.append(spell)

	# ── Position & local-area re-entry ─────────────────────────
	player.cancel_navigation()
	if res.player_in_local_area and local_scene and world_map:
		# Put the player on the overworld tile first, then descend
		player.global_position = res.player_overworld_position
		player.overworld_tile = res.player_overworld_tile
		player.overworld_tile_pos = res.player_overworld_position

		# Re-enter the local map. Everything a parcel derives from its tile is
		# rebuilt rather than read back, since the tile seeds are saved anyway.
		var parcel: Vector2i = res.player_local_parcel
		if not LocalParcel.is_valid(parcel):
			parcel = LocalParcel.CENTER
		var base: Dictionary = res.local_area_metadata.duplicate(true)
		for derived: String in ["seed", "parcel", "road_exits", "settlement_density", "has_settlement",
				"overworld", "near_settlement", "name", "camp", "dungeon_entrance", "farm_plot", "ruins"]:
			base.erase(derived)
		var meta_dict := _build_parcel_metadata(player.overworld_tile, parcel, base)
		current_parcel = parcel

		local_scene.generate_local_map(meta_dict)
		current_place = local_scene.build_place()
		world_map.visible = false
		local_scene.visible = true
		await get_tree().physics_frame
		player.map_rect = local_scene.bounds
		player.global_position = res.player_local_position
		player.in_local_area = true
		player.world_map = local_scene
		player.snap_to_grid()
		player.rebuild_nav_grid()
		player.update_camera_limits()
		if npc_spawner:
			npc_spawner.populate_local_map(meta_dict, current_place)
		if container_spawner:
			container_spawner.populate_local_map(current_place, _container_state_for_place(current_place))
		_apply_area_pickup_records(current_place, local_scene)
	else:
		# Overworld. A save taken inside a local area lands the player back on
		# the overworld tile they descended from.
		player.global_position = res.player_overworld_position
		player.snap_to_grid()
		player.rebuild_nav_grid()
		player.update_camera_limits()

# ═══════════════════════════════════════════════════════════════════════
#  DEATH AND RESPAWN
# ═══════════════════════════════════════════════════════════════════════

const DeathScreenUI := preload("res://scripts/death_screen.gd")

## The last settlement the player descended into, as the whole world stood at
## that moment. Death restores it. Never null once the game is running: a new
## game starts with one at the starting position.
var _checkpoint: SaveGameResource = null


## Every settlement is a province capital, so a town is named after its province.
func settlement_name_at(tile: Vector2i) -> String:
	if not _tile_has_settlement(tile):
		return ""
	var provinces = province_map()
	var province = provinces.province_for_tile(tile) if provinces else null
	if province != null and province.capital_tile == tile:
		return province.display_name
	return "the settlement at %d,%d" % [tile.x, tile.y]


## A place name for the death screen and checkpoint labels.
func describe_location(tile: Vector2i) -> String:
	var town := settlement_name_at(tile)
	if town != "":
		return town
	var provinces = province_map()
	var province = provinces.province_for_tile(tile) if provinces else null
	return "the wilds of %s" % province.display_name if province != null else "the wilds"


func _player_overworld_tile() -> Vector2i:
	if player.in_local_area:
		return player.overworld_tile
	return world_map.world_to_tile(player.global_position) if world_map else Vector2i.ZERO


func _take_checkpoint(place_name: String) -> void:
	var snapshot := SaveGameResource.new()
	_capture_world_state(snapshot)
	snapshot.checkpoint_place = place_name
	_checkpoint = snapshot.deep_copy()


## A checkpoint where the player stands, for when no settlement has been
## visited yet: the start of a new game, or a save older than respawning.
func _checkpoint_here() -> void:
	_take_checkpoint(describe_location(_player_overworld_tile()))


## Called on every local-map entry. Any settlement moves the respawn point;
## the log says so only when it actually moves.
func _record_settlement_visit(tile: Vector2i) -> void:
	if not _tile_has_settlement(tile):
		return
	var town := settlement_name_at(tile)
	var moved := _checkpoint == null or _checkpoint.checkpoint_place != town
	_take_checkpoint(town)
	if moved:
		TurnManager.log_message("Should you fall, you will wake in %s." % town, "info")


func _on_player_died(killer: Node) -> void:
	var report := {
		"killer": _killer_label(killer),
		"place": describe_location(_player_overworld_tile()),
		"when": _describe_now(),
		"respawn": _checkpoint.checkpoint_place if _checkpoint else "",
	}
	# The blow usually lands inside TurnManager's actor loop; let it finish
	# before the tree pauses.
	_open_death_screen.call_deferred(report)


func _open_death_screen(report: Dictionary) -> void:
	var screen: CanvasLayer = DeathScreenUI.new()
	add_child(screen)
	screen.show_report(report)
	screen.continue_pressed.connect(_respawn)


func _respawn() -> void:
	if _checkpoint == null:
		_checkpoint_here()
	# Restore from a copy: the checkpoint has to survive the next death too.
	await _apply_world_state(_checkpoint.deep_copy())
	player.revive()
	TurnManager.log_message("You wake in %s." % _checkpoint.checkpoint_place, "info")


func _killer_label(killer: Node) -> String:
	if killer == null or not is_instance_valid(killer):
		return "unknown causes"
	if killer is NPC:
		var npc := killer as NPC
		if npc.npc_name != "":
			return npc.npc_name
		var kind := npc.get_display_name().to_lower()
		return ("an " if kind.left(1) in ["a", "e", "i", "o", "u"] else "a ") + kind
	return String(killer.name)


func _describe_now() -> String:
	return "day %d, %02d:%02d (%s, %s)" % [WorldClock.day() + 1, WorldClock.hour(),
		WorldClock.minute(), WorldClock.time_of_day(), WorldClock.season()]

## Legacy wrappers (called from old pause.gd flow) ─────────────────────
func save_game() -> void:
	if _current_slot < 0:
		_current_slot = SaveGameResource.next_free_slot()
		if _current_slot < 0:
			_current_slot = 0 # overwrite first slot as last resort
	save_game_to_slot(_current_slot)

func load_game() -> void:
	var slot := SaveGameResource.most_recent_slot()
	if slot >= 0:
		load_game_from_slot(slot)

func generate_world_metadata() -> void:
	world_tile_data.clear()
	# Per-tile wilderness metadata describes local maps, which the stripped-back
	# world does not generate yet. Nothing to build without the old OverworldMap.
	if overworld_map == null:
		return
	var width = int(overworld_map.WIDTH)
	var height = int(overworld_map.HEIGHT)
	print("Creating local maps for %d tiles" % (width * height))
	for y in range(height):
		for x in range(width):
			var pos = Vector2i(x, y)
			# Ensure map data is initialized
			if y >= overworld_map.map_data.size() or x >= overworld_map.map_data[y].size():
				continue
				
			var tile_data = overworld_map.map_data[y][x]
			if tile_data == null:
				continue
			
			# Skip if settlement
			if tile_data.settlement != overworld_map.Settlement.NONE or tile_data.terrain == overworld_map.Terrain.WATER:
				continue
				
			var terrain = tile_data.terrain
			var seed_val = _deterministic_seed(terrain, pos)
			var rng = RandomNumberGenerator.new()
			rng.seed = seed_val

			# Build TileMetadata Resource for non-settlement tiles
			var meta := TileMetadata.new()
			meta.coords = pos
			meta.seed = seed_val
			meta.terrain = terrain
			meta.climate = _get_climate(terrain, y)
			# Simple biome derivation from climate
			# meta.biome = meta.climate == "temperate" ? "temperate_forest" : (meta.climate == "cold" ? "boreal" : (meta.climate == "arid" ? "steppe" : "unknown"))
			meta.elevation = float(y) / float(height)
			# Suggested features
			meta.water_features = {"river": rng.randf() < 0.1, "lake": rng.randf() < 0.05, "spring": false, "marsh": false}
			meta.dungeon_entrance = {"exists": rng.randf() < 0.03, "depth_hint": 1 + (rng.randi() % 3), "theme": "ruins"}
			# meta.camp = {"exists": rng.randf() < 0.04, "owner": "", "size": (rng.randf() < 0.5 ? "small" : "medium"), "permanence": 0.25}
			meta.farm_plot = {"exists": (terrain == overworld_map.Terrain.GRASS) and (rng.randf() < 0.05), "crop": "wheat", "size": 1 + (rng.randi() % 3), "owner": ""}
			meta.feature_weights = {"lake": 0.2, "river": 0.1, "meadow": 0.6, "boulder_field": 0.3}
			meta.foliage_profile = _get_foliage_profile(terrain, meta.climate, rng)
			meta.encounter_difficulty = 1 + (rng.randi() % 3)
			meta.discovered = false
			world_tile_data[pos] = meta
	print("Created local maps for %d tiles" % world_tile_data.size())

	# Second pass: assign road exits so that adjacent tiles always have matching
	# exits (e.g. tile A EAST ↔ tile B WEST).  Each shared edge is evaluated once
	# using a deterministic hash of the "left/upper" tile's position so the result
	# is the same no matter which side triggers the query.
	_assign_road_exits()

	# { "seed": 6904785133, "terrain": 1, "climate": "cold", "farm": false, "hamlet": false, "dungeon_entrance": false, "camp": false, "coords": (92, 10) }

func _get_climate(terrain: int, y: int) -> String:
	if terrain == overworld_map.Terrain.MOUNTAIN:
		return "alpine"
	# Map height is roughly 81 tiles
	if y < 15:
		return "cold"
	elif y > 65:
		return "arid"
	else:
		return "temperate"

## Returns a foliage_profile Dictionary appropriate for the given terrain and climate.
## Values are kept deliberately low so that open plains feel open.
func _get_foliage_profile(terrain: int, climate: String, tile_rng: RandomNumberGenerator) -> Dictionary:
	match terrain:
		overworld_map.Terrain.GRASS:
			match climate:
				"cold":
					return {
						"tree_density": tile_rng.randf_range(0.02, 0.10),
						"bush_density": tile_rng.randf_range(0.02, 0.06),
						"rock_density": tile_rng.randf_range(0.03, 0.07)
					}
				"arid":
					return {
						"tree_density": tile_rng.randf_range(0.0, 0.04),
						"bush_density": tile_rng.randf_range(0.02, 0.05),
						"rock_density": tile_rng.randf_range(0.06, 0.14)
					}
				_: # temperate
					return {
						"tree_density": tile_rng.randf_range(0.03, 0.15),
						"bush_density": tile_rng.randf_range(0.04, 0.10),
						"rock_density": tile_rng.randf_range(0.02, 0.05)
					}
		overworld_map.Terrain.MOUNTAIN:
			return {
				"tree_density": tile_rng.randf_range(0.0, 0.06),
				"bush_density": tile_rng.randf_range(0.01, 0.04),
				"rock_density": tile_rng.randf_range(0.18, 0.30)
			}
		_:
			return {"tree_density": 0.0, "bush_density": 0.0, "rock_density": 0.0}

# ═══════════════════════════════════════════════════════════════════════
#  ROAD EXIT ASSIGNMENT
# ═══════════════════════════════════════════════════════════════════════

## Probability (0–100) that a shared edge between two non-settlement tiles
## gets a road.  Roughly 18 % of edges, tunable here.
const ROAD_EDGE_PROBABILITY := 18

## Deterministic hash for a single shared edge.
## 'canonical' is always the left (east-check) or upper (south-check) tile.
## 'axis' 0 = east edge, 1 = south edge.
func _edge_has_road(canonical: Vector2i, axis: int) -> bool:
	var h: int = abs(canonical.x * 73856093 ^ canonical.y * 19349663 ^ axis * 16777619)
	return (h % 100) < ROAD_EDGE_PROBABILITY

## Iterate all generated tiles and assign their road_exits bitmask so that
## every pair of adjacent tiles has matching exits on their shared edge.
func _assign_road_exits() -> void:
	for pos: Vector2i in world_tile_data:
		var meta: TileMetadata = world_tile_data[pos]
		var exits := 0

		# East edge — canonical tile is the current one (left of the pair)
		var east := pos + Vector2i(1, 0)
		if world_tile_data.has(east) and _edge_has_road(pos, 0):
			exits |= MapConfig.RoadExit.EAST

		# South edge — canonical tile is the current one (upper of the pair)
		var south := pos + Vector2i(0, 1)
		if world_tile_data.has(south) and _edge_has_road(pos, 1):
			exits |= MapConfig.RoadExit.SOUTH

		# West edge — canonical tile is the neighbour to the left
		var west := pos + Vector2i(-1, 0)
		if world_tile_data.has(west) and _edge_has_road(west, 0):
			exits |= MapConfig.RoadExit.WEST

		# North edge — canonical tile is the neighbour above
		var north := pos + Vector2i(0, -1)
		if world_tile_data.has(north) and _edge_has_road(north, 1):
			exits |= MapConfig.RoadExit.NORTH

		meta.road_exits = exits

# ═══════════════════════════════════════════════════════════════════════
#  WORLD ITEM PICKUP TRACKING
# ═══════════════════════════════════════════════════════════════════════

func _area_key_from_tile(tile: Vector2i) -> String:
	return "%d,%d" % [tile.x, tile.y]

## Saved state for the containers of a Place, or {} if the player has never
## looted anything there. Folds in a pre-v3 record keyed by tile, whose entries
## are keyed by cell; ContainerSpawner matches those by cell once.
func _container_state_for_place(place: Place) -> Dictionary:
	var state: Dictionary = area_container_state.get(place.place_id, {}).duplicate()
	state.merge(area_container_state.get(_area_key_from_tile(place.coords), {}))
	return state

## Fold the live map's looted containers back into the persistent record.
## Called before the containers are freed, since their state only exists on
## the nodes themselves. A restored pre-v3 record is looted by definition, so
## it comes back here re-keyed and the tile-keyed copy can go.
func _store_container_state() -> void:
	if container_spawner == null or current_place == null:
		return
	var dirty: Dictionary = container_spawner.get_dirty_state()
	if dirty.is_empty():
		return
	var existing: Dictionary = area_container_state.get(current_place.place_id, {})
	existing.merge(dirty, true)
	area_container_state[current_place.place_id] = existing
	area_container_state.erase(_area_key_from_tile(current_place.coords))

## Removes already-collected WorldItems from a freshly populated local area
## and records future pickups by spawn_id. Run after every spawner, so items
## they placed are covered too.
func _apply_area_pickup_records(place: Place, area_root: Node) -> void:
	if place == null or not is_instance_valid(area_root):
		return

	var place_id := place.place_id
	var recorded: Array = area_picked_up_items.get(place_id, [])
	var legacy: Array = area_picked_up_items.get(_area_key_from_tile(place.coords), [])

	for wi: WorldItem in area_root.find_children("*", "WorldItem", true, false):
		if not is_instance_valid(wi) or not wi.item_resource:
			continue
		if wi.spawn_id.is_empty():
			push_warning("[MainGame] WorldItem %s has no spawn_id; its pickup will not persist" % wi.get_path())
			continue
		if wi.spawn_id in recorded:
			wi.queue_free()
			continue
		if not legacy.is_empty() and _make_item_key(wi.item_resource, wi.global_position) in legacy:
			push_warning("[MainGame] Matched %s against a pre-v3 position-keyed pickup record" % wi.spawn_id)
			_record_item_pickup(wi.spawn_id, place_id)
			wi.queue_free()
			continue
		wi.picked_up.connect(
			func(_item: Item, _qty: int, spawn_id: String) -> void:
				_record_item_pickup(spawn_id, place_id)
		)

func _record_item_pickup(spawn_id: String, place_id: String) -> void:
	if not area_picked_up_items.has(place_id):
		area_picked_up_items[place_id] = []
	if spawn_id not in area_picked_up_items[place_id]:
		area_picked_up_items[place_id].append(spawn_id)

## The pre-v3 pickup key, "item_id@tile_x,tile_y" at the old 16px grid. Only
## used to honour records in saves made before spawn ids existed.
func _make_item_key(item: Item, pos: Vector2) -> String:
	var item_id: String
	if item.id != "":
		item_id = item.id
	elif item.resource_path != "":
		item_id = item.resource_path.get_file().get_basename()
	else:
		item_id = item.display_name.to_lower().replace(" ", "_")
	var tile_x := int(round(pos.x / 16.0))
	var tile_y := int(round(pos.y / 16.0))
	return "%s@%d,%d" % [item_id, tile_x, tile_y]
