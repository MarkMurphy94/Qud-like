@tool
class_name CastleWFC
extends RefCounted

## Overlapping-model Wave Function Collapse (N = 3, all 8 rotations and
## reflections, non-periodic). Samples and output are grids of small ints.

const N := 3
const DX: Array[int] = [1, 0, -1, 0]
const DY: Array[int] = [0, 1, 0, -1]
const OPPOSITE: Array[int] = [2, 3, 0, 1]

static var _models: Dictionary = {}


## Fills a `size` grid from `samples` ([{size: Vector2i, cells: PackedByteArray}]).
## `preset` maps local Vector2i -> value for cells that must keep that value.
## Returns size.x * size.y values, row-major, or an empty array on contradiction.
static func solve(samples: Array, size: Vector2i, preset: Dictionary, seed_value: int) -> PackedByteArray:
	if size.x < N or size.y < N:
		return PackedByteArray()
	var key := samples.hash()
	if not _models.has(key):
		_models[key] = _build_model(samples)
	var model: Dictionary = _models[key]
	if model.is_empty():
		return PackedByteArray()
	var run := Run.new(model, size, seed_value)
	if not run.apply_preset(preset) or not run.run():
		return PackedByteArray()
	return run.decode()


static func _build_model(samples: Array) -> Dictionary:
	var index_of: Dictionary = {}
	var patterns: Array[PackedByteArray] = []
	var weights := PackedFloat64Array()
	for sample: Dictionary in samples:
		var sz: Vector2i = sample["size"]
		var src: PackedByteArray = sample["cells"]
		for y in sz.y - N + 1:
			for x in sz.x - N + 1:
				var p := PackedByteArray()
				p.resize(N * N)
				for dy in N:
					for dx in N:
						p[dx + dy * N] = src[(x + dx) + (y + dy) * sz.x]
				for _i in 4:
					for q in [p, _reflect(p)]:
						var code := _code(q)
						if index_of.has(code):
							weights[index_of[code]] += 1.0
						else:
							index_of[code] = patterns.size()
							patterns.append(q)
							weights.append(1.0)
					p = _rotate(p)
	var t := patterns.size()
	if t == 0:
		return {}

	# Patterns allowed at offset d from pattern a:
	# prop_data[prop_start[d * t + a] .. prop_start[d * t + a + 1])
	var prop_data := PackedInt32Array()
	var prop_start := PackedInt32Array()
	for d in 4:
		for a in t:
			prop_start.append(prop_data.size())
			for b in t:
				if _agrees(patterns[a], patterns[b], DX[d], DY[d]):
					prop_data.append(b)
	prop_start.append(prop_data.size())

	var wlogw := PackedFloat64Array()
	for w in weights:
		wlogw.append(w * log(w))
	return {"patterns": patterns, "weights": weights, "wlogw": wlogw,
		"prop_data": prop_data, "prop_start": prop_start, "count": t}


static func _rotate(p: PackedByteArray) -> PackedByteArray:
	var r := PackedByteArray()
	r.resize(N * N)
	for y in N:
		for x in N:
			r[x + y * N] = p[(N - 1 - y) + x * N]
	return r


static func _reflect(p: PackedByteArray) -> PackedByteArray:
	var r := PackedByteArray()
	r.resize(N * N)
	for y in N:
		for x in N:
			r[x + y * N] = p[(N - 1 - x) + y * N]
	return r


static func _code(p: PackedByteArray) -> int:
	var code := 0
	for v in p:
		code = code * 8 + v
	return code


static func _agrees(a: PackedByteArray, b: PackedByteArray, dx: int, dy: int) -> bool:
	for y in range(maxi(0, dy), mini(N, N + dy)):
		for x in range(maxi(0, dx), mini(N, N + dx)):
			if a[x + N * y] != b[(x - dx) + N * (y - dy)]:
				return false
	return true


class Run:
	var patterns: Array[PackedByteArray]
	var weights: PackedFloat64Array
	var wlogw: PackedFloat64Array
	var prop_data: PackedInt32Array
	var prop_start: PackedInt32Array
	var t: int
	var size: Vector2i
	var mx: int
	var my: int
	var rng := RandomNumberGenerator.new()

	# wave[i * t + p] == 1 while pattern p is still possible at cell i.
	var wave := PackedByteArray()
	# compatible[(i * t + p) * 4 + d]: how many patterns in direction d still support p at i.
	var compatible := PackedInt32Array()
	var remaining := PackedInt32Array()
	var sum_w := PackedFloat64Array()
	var sum_wlogw := PackedFloat64Array()
	var entropy := PackedFloat64Array()
	var stack := PackedInt32Array()
	var contradiction := false

	func _init(model: Dictionary, p_size: Vector2i, seed_value: int) -> void:
		patterns = model["patterns"]
		weights = model["weights"]
		wlogw = model["wlogw"]
		prop_data = model["prop_data"]
		prop_start = model["prop_start"]
		t = model["count"]
		size = p_size
		mx = size.x - CastleWFC.N + 1
		my = size.y - CastleWFC.N + 1
		rng.seed = seed_value

		var cells := mx * my
		wave.resize(cells * t)
		wave.fill(1)
		var per_cell := PackedInt32Array()
		per_cell.resize(t * 4)
		for p in t:
			for d in 4:
				var k: int = CastleWFC.OPPOSITE[d] * t + p
				per_cell[p * 4 + d] = prop_start[k + 1] - prop_start[k]
		for i in cells:
			compatible.append_array(per_cell)
		var total_w := 0.0
		var total_wlogw := 0.0
		for p in t:
			total_w += weights[p]
			total_wlogw += wlogw[p]
		remaining.resize(cells)
		remaining.fill(t)
		sum_w.resize(cells)
		sum_w.fill(total_w)
		sum_wlogw.resize(cells)
		sum_wlogw.fill(total_wlogw)
		entropy.resize(cells)
		entropy.fill(log(total_w) - total_wlogw / total_w)

	func apply_preset(preset: Dictionary) -> bool:
		for pos: Vector2i in preset:
			var v: int = preset[pos]
			# Every pattern window covering pos must have v at that offset.
			for py in range(maxi(0, pos.y - CastleWFC.N + 1), mini(my - 1, pos.y) + 1):
				for px in range(maxi(0, pos.x - CastleWFC.N + 1), mini(mx - 1, pos.x) + 1):
					var k := (pos.x - px) + (pos.y - py) * CastleWFC.N
					var i := px + py * mx
					for p in t:
						if wave[i * t + p] == 1 and patterns[p][k] != v:
							ban(i, p)
							if contradiction:
								return false
		propagate()
		return not contradiction

	func run() -> bool:
		while not contradiction:
			var cell := _lowest_entropy_cell()
			if cell < 0:
				return not contradiction
			_collapse(cell)
			propagate()
		return false

	func ban(i: int, p: int) -> void:
		var wi := i * t + p
		wave[wi] = 0
		for d in 4:
			compatible[wi * 4 + d] = 0
		stack.append(i)
		stack.append(p)
		remaining[i] -= 1
		if remaining[i] <= 0:
			contradiction = true
			return
		sum_w[i] -= weights[p]
		sum_wlogw[i] -= wlogw[p]
		entropy[i] = log(sum_w[i]) - sum_wlogw[i] / sum_w[i]

	func propagate() -> void:
		while not stack.is_empty() and not contradiction:
			var p1 := stack[stack.size() - 1]
			var i1 := stack[stack.size() - 2]
			stack.resize(stack.size() - 2)
			var x1 := i1 % mx
			var y1 := i1 / mx
			for d in 4:
				var x2 := x1 + CastleWFC.DX[d]
				var y2 := y1 + CastleWFC.DY[d]
				if x2 < 0 or y2 < 0 or x2 >= mx or y2 >= my:
					continue
				var i2 := x2 + y2 * mx
				var k := d * t + p1
				for j in range(prop_start[k], prop_start[k + 1]):
					var p2 := prop_data[j]
					var idx := (i2 * t + p2) * 4 + d
					compatible[idx] -= 1
					if compatible[idx] == 0:
						ban(i2, p2)
						if contradiction:
							return
		stack.clear()

	func _lowest_entropy_cell() -> int:
		var best := INF
		var argmin := -1
		for i in mx * my:
			if remaining[i] == 1:
				continue
			var e := entropy[i] + 1e-6 * rng.randf()
			if e < best:
				best = e
				argmin = i
		return argmin

	func _collapse(i: int) -> void:
		var r := rng.randf() * sum_w[i]
		var chosen := -1
		for p in t:
			if wave[i * t + p] == 1:
				chosen = p
				r -= weights[p]
				if r <= 0.0:
					break
		for p in t:
			if p != chosen and wave[i * t + p] == 1:
				ban(i, p)

	func decode() -> PackedByteArray:
		var out := PackedByteArray()
		out.resize(size.x * size.y)
		for y in size.y:
			var py := mini(y, my - 1)
			for x in size.x:
				var px := mini(x, mx - 1)
				var row := (px + py * mx) * t
				var chosen := 0
				for p in t:
					if wave[row + p] == 1:
						chosen = p
						break
				out[x + y * size.x] = patterns[chosen][(x - px) + (y - py) * CastleWFC.N]
		return out
