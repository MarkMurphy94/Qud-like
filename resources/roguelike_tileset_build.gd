@tool
extends RefCounted
class_name RoguelikeTilesetBuild

## Builds MapGenerator's tile_catalog from a TileSet, indexed as
## tile_catalog[category][type].
##
## This is the mechanical half of the tileset layer: which atlas source each
## coordinate should be drawn from, and how to narrow the resulting pools. What
## a tile MEANS — its band, its route into the catalog, the coords called out by
## name — is authored in resources/tileset_catalog.gd.
##
## Every entry carries its `theme` ("medieval_fantasy", "far_east", …) so one catalog
## covers the whole sheet and callers filter down at pick time.

const Catalog := preload("res://resources/tileset_catalog.gd")


## Build the full catalog for every atlas source in `ts` whose texture the band
## table describes. Returns tile_catalog[category][type] = Array[entry], where
## an entry matches the shape MapGenerator's paint code already expects.
##
## The sheet is present twice — an opaque cut and a transparent one — at
## identical atlas coordinates. A band's `use_alpha` decides which cut it is
## drawn from, and each coordinate is emitted exactly once so a pool never
## contains both versions of the same tile.
static func build(ts: TileSet) -> Dictionary:
	var catalog: Dictionary = {}
	if ts == null:
		return catalog

	var opaque_id := opaque_source_id(ts)
	var alpha_id := alpha_source_id(ts)

	for i in ts.get_source_count():
		var source_id := ts.get_source_id(i)
		var source := ts.get_source(source_id)
		if not source is TileSetAtlasSource:
			continue
		var atlas := source as TileSetAtlasSource

		for t in atlas.get_tiles_count():
			var coords := atlas.get_tile_id(t)
			var meta := Catalog.resolve(coords)
			if meta.is_empty():
				continue
			# Entity/item sprites are spawned as scenes, never painted; world-only
			# art (mountains, whole-building glyphs) must not land in a local map.
			if not meta.get("is_map_tile", false) or not meta.get("local_gen", false):
				continue
			var route: Dictionary = Catalog.category_route(meta.category)
			if route.is_empty():
				continue

			# Let the preferred cut claim this coordinate. Skipping only when it
			# actually holds the tile means a gap in one sheet falls back to the
			# other rather than dropping the tile from the catalog entirely.
			var preferred := alpha_id if meta.get("use_alpha", false) else opaque_id
			if source_id != preferred and _source_has(ts, preferred, coords):
				continue

			var category: String = route.category
			var tile_type: String = route.type
			if not catalog.has(category):
				catalog[category] = {}
			if not catalog[category].has(tile_type):
				catalog[category][tile_type] = []
			catalog[category][tile_type].append({
				"source_id": source_id,
				"atlas": coords,
				"size": atlas.get_tile_size_in_atlas(coords),
				"theme": meta.theme,
				# "" for tiles that look the same in every environment.
				"biome": meta.get("biome", ""),
				"walkable": meta.walkable,
				"placement": meta.get("placement", "both"),
				# How strongly this tile is favoured when a prop pool is sampled.
				"weight": meta.get("weight", Catalog.DEFAULT_PROP_WEIGHT),
				# What the prop is ("table", "chest", …), for interiors furnished
				# by role rather than from the whole prop pool.
				"role": meta.get("role", Catalog.NO_ROLE),
				# How an exterior prop is laid out; see tileset_catalog.gd.
				"spread": meta.get("spread", Catalog.SPREAD_SCATTER),
				# Non-empty for props that stand in for a lootable container.
				# MapGenerator records where these land so a container can be
				# spawned on the cell; see tileset_catalog.gd for the fields.
				"container": meta.get("container", Catalog.NO_CONTAINER),
				"loot_table": meta.get("loot_table", ""),
				"open_atlas": meta.get("open_atlas", coords),
				"locked_chance": meta.get("locked_chance", 0.0),
				# Kept so entries stay shape-compatible with the custom-data
				# catalog MapGenerator builds for the older tilesets.
				"subtype": "",
				"building_id": "",
				"tags": [],
				"interior": false,
				"associated_buildings": [],
				"affiliations": [],
				"classes": [],
				"cultures": [],
				"climates": [],
				"biomes": [],
			})
	return catalog


## Atlas source drawing the transparent cut of the sheet, or -1 if the tileset
## has no such source.
static func alpha_source_id(ts: TileSet) -> int:
	return _find_source(ts, true)


## Atlas source drawing the opaque cut of the sheet, or -1 if there is none.
static func opaque_source_id(ts: TileSet) -> int:
	return _find_source(ts, false)


static func _find_source(ts: TileSet, want_alpha: bool) -> int:
	if ts == null:
		return -1
	for i in ts.get_source_count():
		var source_id := ts.get_source_id(i)
		var source := ts.get_source(source_id)
		if not source is TileSetAtlasSource:
			continue
		var texture: Texture2D = (source as TileSetAtlasSource).texture
		if texture == null:
			continue
		if Catalog.is_alpha_texture(texture.resource_path.get_file()) == want_alpha:
			return source_id
	return -1


## Does atlas source `source_id` actually define a tile at `coords`?
static func _source_has(ts: TileSet, source_id: int, coords: Vector2i) -> bool:
	if source_id == -1:
		return false
	var source := ts.get_source(source_id)
	if not source is TileSetAtlasSource:
		return false
	return (source as TileSetAtlasSource).has_tile(coords)


## Narrow a pool to one theme. Falls back to the unfiltered pool when the theme
## has no art for that tile type, so a missing column never leaves a map blank.
static func of_theme(entries: Array, theme: String = Catalog.DEFAULT_THEME) -> Array:
	var matched: Array = []
	for entry in entries:
		if entry.get("theme", "") == theme:
			matched.append(entry)
	return matched if not matched.is_empty() else entries


## Narrow a pool to one biome, keeping biome-neutral tiles (walls, doors, props)
## since those are correct everywhere. Falls back to the unfiltered pool when the
## biome has no art for that tile type. An empty `biome` disables the filter.
static func of_biome(entries: Array, biome: String) -> Array:
	if biome.is_empty():
		return entries
	var matched: Array = []
	for entry in entries:
		var entry_biome: String = entry.get("biome", "")
		if entry_biome == biome or entry_biome.is_empty():
			matched.append(entry)
	return matched if not matched.is_empty() else entries


## Resolve Catalog.DEFAULT_WALL_TILES against a wall pool: role ("nw", "n", …) →
## catalog entry. A role whose atlas coord is missing from the pool falls back
## to the pool's first entry so a wall ring is never left with holes; returns
## {} only when the pool itself is empty.
static func default_wall_entries(entries: Array) -> Dictionary:
	if entries.is_empty():
		return {}
	var out: Dictionary = {}
	for role in Catalog.DEFAULT_WALL_TILES:
		var entry := entry_at(entries, Catalog.DEFAULT_WALL_TILES[role])
		if entry.is_empty():
			push_warning("RoguelikeTileCatalog: default wall tile %s for '%s' not in catalog"
				% [Catalog.DEFAULT_WALL_TILES[role], role])
			entry = entries[0]
		out[role] = entry
	return out


## The entries of a door pool named in Catalog.DEFAULT_DOOR_TILES. Empty when
## none of them are in the pool, so callers fall back to a doorless gap.
static func default_door_entries(entries: Array) -> Array:
	var out: Array = []
	for door_name in Catalog.DEFAULT_DOOR_TILES:
		var entry := entry_at(entries, Catalog.DEFAULT_DOOR_TILES[door_name])
		if entry.is_empty():
			push_warning("RoguelikeTileCatalog: default door tile %s for '%s' not in catalog"
				% [Catalog.DEFAULT_DOOR_TILES[door_name], door_name])
			continue
		out.append(entry)
	return out


## The entry in `entries` at atlas coordinate `coords`, or {} if absent.
static func entry_at(entries: Array, coords: Vector2i) -> Dictionary:
	for entry in entries:
		if entry.get("atlas", Vector2i(-1, -1)) == coords:
			return entry
	return {}


## True when `ts` describes the roguelike master sheet, i.e. when at least one
## atlas source uses a texture the band table was written against. This is what
## MapGenerator switches on to pick a catalog strategy.
static func describes(ts: TileSet) -> bool:
	if ts == null:
		return false
	for i in ts.get_source_count():
		var source := ts.get_source(ts.get_source_id(i))
		if not source is TileSetAtlasSource:
			continue
		var texture: Texture2D = (source as TileSetAtlasSource).texture
		if texture == null:
			continue
		# Every cut of the sheet — opaque, alpha, edited, or the merged overworld
		# version with extra rows appended — shares the same 109-column band
		# layout, so any of them means the band table applies.
		if "roguelike" in texture.resource_path.get_file().to_lower():
			return true
	return false
