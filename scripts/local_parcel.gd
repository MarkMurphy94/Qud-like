class_name LocalParcel

## Every overworld tile holds a GRID × GRID block of local maps ("parcels").
## The centre parcel is the tile's own map — its settlement, castle, camp or
## authored scene, generated from the tile seed exactly as before. The ring
## around it is plain wilderness of the same land, with the tile's roads
## running through it to the edges.

const GRID := 3
const CENTER := Vector2i(1, 1)


static func is_center(parcel: Vector2i) -> bool:
	return parcel == CENTER


static func is_valid(parcel: Vector2i) -> bool:
	return parcel.x >= 0 and parcel.y >= 0 and parcel.x < GRID and parcel.y < GRID


## The parcel's own map seed. The centre keeps the tile seed so maps visited
## before parcels existed come back unchanged.
static func seed_for(tile_seed: int, parcel: Vector2i) -> int:
	if is_center(parcel):
		return tile_seed
	return absi(hash([tile_seed, "parcel", parcel.x, parcel.y]))


## Suffix that makes per-map keys (place ids, encounter keys) distinct per
## parcel. Empty for the centre, so existing save records keep matching.
static func suffix(parcel: Vector2i) -> String:
	if is_center(parcel):
		return ""
	return "_p%d%d" % [parcel.x, parcel.y]


## A parcel's road exits, given the exits of its whole tile. Each tile road runs
## from the tile centre straight out to that edge's midpoint, so it crosses the
## centre parcel and the middle parcel on that side; corners carry none.
static func road_exits_for(tile_exits: int, parcel: Vector2i) -> int:
	if is_center(parcel):
		return tile_exits
	var exits := 0
	if parcel == Vector2i(1, 0) and tile_exits & MapConfig.RoadExit.NORTH:
		exits = MapConfig.RoadExit.NORTH | MapConfig.RoadExit.SOUTH
	elif parcel == Vector2i(1, 2) and tile_exits & MapConfig.RoadExit.SOUTH:
		exits = MapConfig.RoadExit.NORTH | MapConfig.RoadExit.SOUTH
	elif parcel == Vector2i(0, 1) and tile_exits & MapConfig.RoadExit.WEST:
		exits = MapConfig.RoadExit.EAST | MapConfig.RoadExit.WEST
	elif parcel == Vector2i(2, 1) and tile_exits & MapConfig.RoadExit.EAST:
		exits = MapConfig.RoadExit.EAST | MapConfig.RoadExit.WEST
	return exits


## Step one parcel in `dir`, spilling onto the neighbouring overworld tile at
## the block's edge. Returns {"tile", "parcel"}.
static func step(tile: Vector2i, parcel: Vector2i, dir: Vector2i) -> Dictionary:
	var p := parcel + dir
	var t := tile
	if p.x < 0:
		p.x += GRID
		t.x -= 1
	elif p.x >= GRID:
		p.x -= GRID
		t.x += 1
	if p.y < 0:
		p.y += GRID
		t.y -= 1
	elif p.y >= GRID:
		p.y -= GRID
		t.y += 1
	return {"tile": t, "parcel": p}


static func direction_name(dir: Vector2i) -> String:
	match dir:
		Vector2i.UP:
			return "north"
		Vector2i.DOWN:
			return "south"
		Vector2i.LEFT:
			return "west"
		Vector2i.RIGHT:
			return "east"
	return ""
