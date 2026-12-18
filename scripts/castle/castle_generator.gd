@tool
class_name CastleGenerator
extends RefCounted

## A castle as a grid of cells. Code lays out the curtain wall, gate, keep and
## side ranges; WFC fills each building's interior from SAMPLES. The same seed
## always gives the same castle.

const VOID := 0 # outside the curtain wall
const WALL := 1
const FLOOR := 2
const DOOR := 3
const YARD := 4
const CHARS := " #.+,"

const WFC_ATTEMPTS := 5

## Building interiors WFC learns from: 
	# '#' wall, 
	# '.' floor, 
	# '+' door. 
## Keep a solid wall border, so the learned patterns include the building's edge, and
## put every door between two floor cells.
const SAMPLES := [
	[
		"##############",
		"#....#.......#",
		"#....+.......#",
		"#....#.......#",
		"##+###.......#",
		"#....#.......#",
		"#....+.......#",
		"#....####+####",
		"#....#.......#",
		"#....#.......#",
		"#....+.......#",
		"##############",
	],
	[
		"################",
		"#.....#..#.....#",
		"#.....#..#.....#",
		"#.....+..+.....#",
		"#.....#..#.....#",
		"###+###..###+###",
		"#.....#..#.....#",
		"#.....+..+.....#",
		"#.....#..#.....#",
		"################",
	],
	[
		"##############",
		"#............#",
		"#............#",
		"#............#",
		"#............#",
		"#............#",
		"#............#",
		"###+##########",
		"#.....#......#",
		"#.....+......#",
		"#.....#......#",
		"##############",
	],
]

static var _parsed_samples: Array = []

var size: Vector2i
var cells := PackedByteArray()
## Building footprints, walls included; the keep is first.
var buildings: Array[Rect2i] = []
## Each building's entrance, matching `buildings` by index.
var entrances: Array[Vector2i] = []
var curtain: Rect2i
## The open gateway in the south curtain wall.
var gate: Array[Vector2i] = []


static func generate(map_seed: int, map_size: Vector2i) -> CastleGenerator:
	var castle := CastleGenerator.new()
	castle._build(map_seed, map_size)
	return castle


func get_cell(pos: Vector2i) -> int:
	if pos.x < 0 or pos.y < 0 or pos.x >= size.x or pos.y >= size.y:
		return VOID
	return cells[pos.x + pos.y * size.x]


func set_cell(pos: Vector2i, cell: int) -> void:
	cells[pos.x + pos.y * size.x] = cell


static func is_walkable(cell: int) -> bool:
	return cell != WALL


## The rooms of building `index`: each a connected run of FLOOR cells (doors
## divide rooms), largest first, so rooms_in(0)[0] is the keep's great hall.
func rooms_in(index: int) -> Array:
	var rooms: Array = []
	if index < 0 or index >= buildings.size():
		return rooms
	var rect := buildings[index].grow(-1)
	var seen := {}
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var start := Vector2i(x, y)
			if seen.has(start) or get_cell(start) != FLOOR:
				continue
			var room: Array[Vector2i] = []
			var stack: Array[Vector2i] = [start]
			seen[start] = true
			while not stack.is_empty():
				var cell: Vector2i = stack.pop_back()
				room.append(cell)
				for step: Vector2i in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
					var next := cell + step
					if rect.has_point(next) and not seen.has(next) and get_cell(next) == FLOOR:
						seen[next] = true
						stack.append(next)
			rooms.append(room)
	rooms.sort_custom(func(a: Array, b: Array) -> bool: return a.size() > b.size())
	return rooms


## Every walkable cell inside the curtain wall: yard, floors and doors.
func inner_cells() -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for y in range(curtain.position.y + 1, curtain.end.y - 1):
		for x in range(curtain.position.x + 1, curtain.end.x - 1):
			var cell := Vector2i(x, y)
			if get_cell(cell) != WALL and get_cell(cell) != VOID:
				out.append(cell)
	return out


func to_ascii() -> String:
	var lines := PackedStringArray()
	for y in size.y:
		var row := ""
		for x in size.x:
			row += CHARS[get_cell(Vector2i(x, y))]
		lines.append(row)
	return "\n".join(lines)


func _build(map_seed: int, map_size: Vector2i) -> void:
	size = map_size
	cells.resize(size.x * size.y)
	cells.fill(VOID)
	var rng := RandomNumberGenerator.new()
	rng.seed = hash([map_seed, "castle"])

	curtain = Rect2i(6, 6, size.x - 12, size.y - 12)
	_box(curtain, YARD)
	var gate_x := curtain.get_center().x
	for dx in range(-1, 2):
		var cell := Vector2i(gate_x + dx, curtain.end.y - 1)
		set_cell(cell, YARD)
		gate.append(cell)

	# Buildings keep one yard cell clear of the curtain wall.
	var inner := curtain.grow(-2)
	var keep_w := rng.randi_range(mini(24, inner.size.x), mini(44, inner.size.x))
	var keep_h := rng.randi_range(14, 22)
	var keep := Rect2i(inner.position.x + (inner.size.x - keep_w) / 2, inner.position.y, keep_w, keep_h)
	_add_building(keep, Vector2i(keep.get_center().x, keep.end.y - 1))

	var range_top := keep.end.y + 2
	var range_h := inner.end.y - 6 - range_top
	if range_h >= 8:
		if rng.randf() < 0.8:
			var west := Rect2i(inner.position.x, range_top, rng.randi_range(10, 14), range_h)
			_add_building(west, Vector2i(west.end.x - 1, west.get_center().y))
		if rng.randf() < 0.8:
			var w := rng.randi_range(10, 14)
			var east := Rect2i(inner.end.x - w, range_top, w, range_h)
			_add_building(east, Vector2i(east.position.x, east.get_center().y))

	for i in buildings.size():
		_fill_building(i, map_seed)
	_repair(rng)


func _add_building(rect: Rect2i, entrance: Vector2i) -> void:
	buildings.append(rect)
	entrances.append(entrance)
	_box(rect, FLOOR)
	set_cell(entrance, DOOR)


func _fill_building(index: int, map_seed: int) -> void:
	var rect := buildings[index]
	var entrance := entrances[index]
	var preset: Dictionary = {}
	for y in rect.size.y:
		for x in rect.size.x:
			var local := Vector2i(x, y)
			if x == 0 or y == 0 or x == rect.size.x - 1 or y == rect.size.y - 1:
				preset[local] = get_cell(rect.position + local)
	# The cell inside the entrance stays floor so the door always leads somewhere.
	for d: Vector2i in [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]:
		if rect.grow(-1).has_point(entrance + d):
			preset[entrance + d - rect.position] = FLOOR

	for attempt in WFC_ATTEMPTS:
		var out := CastleWFC.solve(_samples(), rect.size, preset, hash([map_seed, "wfc", index, attempt]))
		if out.is_empty():
			continue
		for y in rect.size.y:
			for x in rect.size.x:
				set_cell(rect.position + Vector2i(x, y), out[x + y * rect.size.x])
		return
	push_warning("CastleGenerator: WFC failed for building %d after %d attempts — left as one hall" % [index, WFC_ATTEMPTS])


## Clears wall islands, turns doors that don't sit between two floors into
## wall, opens a door into every room that can't be reached from the gate, and
## walls off whatever still can't be. Each step can undo another, so they
## repeat until nothing changes.
func _repair(rng: RandomNumberGenerator) -> void:
	var changed := true
	while changed:
		changed = false
		for rect in buildings:
			if _clear_wall_islands(rect):
				changed = true
		for i in cells.size():
			if cells[i] == DOOR and not _door_ok(Vector2i(i % size.x, i / size.x)):
				cells[i] = WALL
				changed = true
		var reached := _flood_from(gate[1])
		var candidates := _door_candidates(reached)
		while not candidates.is_empty():
			set_cell(candidates[rng.randi() % candidates.size()], DOOR)
			changed = true
			reached = _flood_from(gate[1])
			candidates = _door_candidates(reached)
		for i in cells.size():
			if (cells[i] == FLOOR or cells[i] == DOOR) and reached[i] == 0:
				cells[i] = WALL
				changed = true


## Turns walls inside `rect` that don't connect to its outer ring (through
## walls or doors) into floor.
func _clear_wall_islands(rect: Rect2i) -> bool:
	var linked := {}
	var queue: Array[Vector2i] = []
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var pos := Vector2i(x, y)
			if not rect.grow(-1).has_point(pos) and get_cell(pos) != FLOOR:
				linked[pos] = true
				queue.append(pos)
	while not queue.is_empty():
		var pos: Vector2i = queue.pop_back()
		for d: Vector2i in [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]:
			var n := pos + d
			if rect.has_point(n) and not linked.has(n) and (get_cell(n) == WALL or get_cell(n) == DOOR):
				linked[n] = true
				queue.append(n)
	var cleared := false
	for y in range(rect.position.y + 1, rect.end.y - 1):
		for x in range(rect.position.x + 1, rect.end.x - 1):
			var pos := Vector2i(x, y)
			if get_cell(pos) == WALL and not linked.has(pos):
				set_cell(pos, FLOOR)
				cleared = true
	return cleared


## One-thick wall cells with a reached cell on one side and an unreached floor
## on the other, walled on the two remaining sides.
func _door_candidates(reached: PackedByteArray) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for y in range(1, size.y - 1):
		for x in range(1, size.x - 1):
			var pos := Vector2i(x, y)
			if get_cell(pos) != WALL:
				continue
			for d: Vector2i in [Vector2i.RIGHT, Vector2i.DOWN]:
				var a := pos + d
				var b := pos - d
				var side := Vector2i(d.y, d.x)
				if get_cell(pos + side) != WALL or get_cell(pos - side) != WALL:
					continue
				if not _is_ground(get_cell(a)) or not _is_ground(get_cell(b)):
					continue
				if reached[a.x + a.y * size.x] != reached[b.x + b.y * size.x]:
					out.append(pos)
					break
	return out


static func _is_ground(cell: int) -> bool:
	return cell == FLOOR or cell == YARD


func _door_ok(pos: Vector2i) -> bool:
	var n := get_cell(pos + Vector2i.UP)
	var s := get_cell(pos + Vector2i.DOWN)
	var e := get_cell(pos + Vector2i.RIGHT)
	var w := get_cell(pos + Vector2i.LEFT)
	var across := is_walkable(e) and is_walkable(w) and n == WALL and s == WALL
	var along := is_walkable(n) and is_walkable(s) and e == WALL and w == WALL
	return across or along


func _flood_from(start: Vector2i) -> PackedByteArray:
	var reached := PackedByteArray()
	reached.resize(cells.size())
	var queue: Array[Vector2i] = [start]
	reached[start.x + start.y * size.x] = 1
	while not queue.is_empty():
		var pos: Vector2i = queue.pop_back()
		for d: Vector2i in [Vector2i.UP, Vector2i.DOWN, Vector2i.LEFT, Vector2i.RIGHT]:
			var n := pos + d
			if n.x < 0 or n.y < 0 or n.x >= size.x or n.y >= size.y:
				continue
			var i := n.x + n.y * size.x
			if reached[i] == 0 and is_walkable(cells[i]):
				reached[i] = 1
				queue.append(n)
	return reached


## Perimeter of `rect` as WALL, inside as `inner`.
func _box(rect: Rect2i, inner: int) -> void:
	for y in range(rect.position.y, rect.end.y):
		for x in range(rect.position.x, rect.end.x):
			var edge := x == rect.position.x or y == rect.position.y or x == rect.end.x - 1 or y == rect.end.y - 1
			set_cell(Vector2i(x, y), WALL if edge else inner)


static func _samples() -> Array:
	if _parsed_samples.is_empty():
		for rows: Array in SAMPLES:
			var sample_cells := PackedByteArray()
			for row: String in rows:
				for ch in row:
					sample_cells.append(CHARS.find(ch))
			_parsed_samples.append({"size": Vector2i(rows[0].length(), rows.size()), "cells": sample_cells})
	return _parsed_samples
