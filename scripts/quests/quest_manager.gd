extends Node

## Quest state (autoload QuestManager). Definitions come from QuestLibrary and
## are never mutated; everything that changes lives in `_progress` and is saved
## through to_dict() / from_dict(), so checkpoints roll quests back with the world.
##
## Game systems report what happened through the on_* hooks; timelines drive
## quests through the Dialogic Quest event and test them in conditions, e.g.
##     if QuestManager.ready_to_turn_in("deliver_to_rogsby"):

signal quest_state_changed(quest_id: String, old_state: int, new_state: int)
signal objective_progressed(quest_id: String, objective_id: String, count: int, required: int)
signal objective_completed(quest_id: String, objective_id: String)
## Anything visible about quests changed — the log, tracker and NPC markers refresh on this.
signal quests_changed
signal reward_custom(quest_id: String, reward: QuestReward)

const VERSION := 1
const STATE_NAMES: Array[String] = ["inactive", "active", "completed", "failed"]

## quest id -> QuestData
var quests: Dictionary = {}
## quest id -> { "state": int, "objectives": {objective_id: count}, "started_hour": float, "order": int }
var _progress: Dictionary = {}
var tracked_quest_id: String = ""
## The NPC the player is talking to, for timelines that need to know.
var current_npc: Node = null
## Tests swap in their own inventory; in play this stays null and the Player's is used.
var inventory_override: Inventory = null
var _start_order: int = 0


func _ready() -> void:
	quests = QuestLibrary.load_all()
	WorldClock.hour_changed.connect(_on_hour_changed)
	print("[QuestManager] Loaded %d quest(s)" % quests.size())


func reset() -> void:
	_progress.clear()
	tracked_quest_id = ""
	current_npc = null
	_start_order = 0
	quests_changed.emit()


# ─── Queries (safe to call from Dialogic conditions) ──────────────────────────

func get_quest(quest_id: String) -> QuestData:
	return quests.get(quest_id)


func get_state(quest_id: String) -> int:
	return int(_progress.get(quest_id, {}).get("state", QuestData.State.INACTIVE))


func state_of(quest_id: String) -> String:
	return STATE_NAMES[get_state(quest_id)]


func is_active(quest_id: String) -> bool:
	return get_state(quest_id) == QuestData.State.ACTIVE


func is_completed(quest_id: String) -> bool:
	return get_state(quest_id) == QuestData.State.COMPLETED


func is_failed(quest_id: String) -> bool:
	return get_state(quest_id) == QuestData.State.FAILED


func can_start(quest_id: String) -> bool:
	var quest := get_quest(quest_id)
	if quest == null:
		return false
	var state := get_state(quest_id)
	if state == QuestData.State.ACTIVE:
		return false
	if state != QuestData.State.INACTIVE and not quest.repeatable:
		return false
	for prerequisite in quest.prerequisites:
		if not is_completed(prerequisite):
			return false
	return true


func objective_count(quest_id: String, objective_id: String) -> int:
	return int(_progress.get(quest_id, {}).get("objectives", {}).get(objective_id, 0))


func objective_done(quest_id: String, objective_id: String) -> bool:
	var quest := get_quest(quest_id)
	if quest == null:
		return false
	var objective := quest.get_objective(objective_id)
	return objective != null and objective_count(quest_id, objective_id) >= objective.required_count


## Its `requires` are all done, so it can progress and is shown even if hidden.
func objective_unlocked(quest_id: String, objective_id: String) -> bool:
	var objective := _objective(quest_id, objective_id)
	if objective == null:
		return false
	for required in objective.requires:
		if not objective_done(quest_id, required):
			return false
	return true


func all_required_done(quest_id: String) -> bool:
	var quest := get_quest(quest_id)
	if quest == null:
		return false
	for objective in quest.objectives:
		if not objective.optional and not objective_done(quest_id, objective.id):
			return false
	return true


## Active, every required objective done, and waiting on a timeline to complete it.
func ready_to_turn_in(quest_id: String) -> bool:
	return is_active(quest_id) and all_required_done(quest_id)


## Quest ids in `state`, most recently started first.
func quests_in_state(state: int) -> Array[String]:
	var ids: Array[String] = []
	for quest_id: String in _progress:
		if get_state(quest_id) == state and quests.has(quest_id):
			ids.append(quest_id)
	ids.sort_custom(func(a, b): return int(_progress[a].get("order", 0)) > int(_progress[b].get("order", 0)))
	return ids


## What an NPC means to the player's quests right now:
## "available" — quests it gives that can start; "turn_in" — active quests ready
## to hand in to it; "target" — active quests with an open TALK_TO objective on it.
func quests_for_npc(npc: Node) -> Dictionary:
	var result := {"available": [], "turn_in": [], "target": []}
	var npc_id := str(npc.get("npc_id")) if npc else ""
	var tags := npc_tags(npc)
	for quest: QuestData in quests.values():
		if npc_id != "" and quest.giver_id == npc_id and can_start(quest.id):
			result["available"].append(quest.id)
		if not is_active(quest.id):
			continue
		if npc_id != "" and quest.turn_in_npc() == npc_id and ready_to_turn_in(quest.id):
			result["turn_in"].append(quest.id)
		for objective in _open_objectives(quest, QuestObjective.Type.TALK_TO):
			if _matches(objective, npc_id, tags):
				result["target"].append(quest.id)
				break
	return result


## The quest conversation `npc` should play right now, as a timeline path, or ""
## to fall back on the NPC's own timeline. Each quest offers at most one stage:
## turn_in, then an unfinished objective, then a finished one, then active,
## offer, failed, completed. Across quests the more urgent stage wins, then the
## more recently started quest.
func dialogue_for(npc: Node) -> String:
	var npc_id := str(npc.get("npc_id")) if npc else ""
	var best_path := ""
	var best_rank := 999
	var best_order := -1
	for quest: QuestData in quests.values():
		var stages: Dictionary = quest.dialogue.get(npc_id, {})
		if stages.is_empty():
			continue
		var pick := _dialogue_stage(quest, stages)
		if pick.is_empty():
			continue
		var order := int(_progress.get(quest.id, {}).get("order", 0))
		if pick["rank"] < best_rank or (pick["rank"] == best_rank and order > best_order):
			best_rank = pick["rank"]
			best_order = order
			best_path = stages[pick["stage"]]
	return best_path


## { "stage", "rank" } of the most urgent stage in `stages` that applies now.
func _dialogue_stage(quest: QuestData, stages: Dictionary) -> Dictionary:
	var candidates: Array = []
	if is_active(quest.id):
		if ready_to_turn_in(quest.id):
			candidates.append(["turn_in", 0])
		for i in range(quest.objectives.size() - 1, -1, -1):
			var objective := quest.objectives[i]
			if objective_unlocked(quest.id, objective.id):
				candidates.append([objective.id, 2 if objective_done(quest.id, objective.id) else 1])
		candidates.append(["active", 3])
	elif can_start(quest.id):
		candidates.append(["offer", 4])
	if is_failed(quest.id):
		candidates.append(["failed", 5])
	if is_completed(quest.id):
		candidates.append(["completed", 6])
	candidates.sort_custom(func(a, b): return a[1] < b[1])
	for candidate in candidates:
		if stages.has(candidate[0]):
			return {"stage": candidate[0], "rank": candidate[1]}
	return {}


# ─── Actions (the Dialogic Quest event calls these) ───────────────────────────

func start(quest_id: String) -> bool:
	if not can_start(quest_id):
		if get_quest(quest_id) == null:
			push_warning("[QuestManager] start: unknown quest '%s'" % quest_id)
		return false
	var quest := get_quest(quest_id)
	var old_state := get_state(quest_id)
	_start_order += 1
	var counts := {}
	for objective in quest.objectives:
		counts[objective.id] = 0
	_progress[quest_id] = {
		"state": QuestData.State.ACTIVE,
		"objectives": counts,
		"started_hour": WorldClock.total_hours(),
		"order": _start_order,
	}
	tracked_quest_id = quest_id
	TurnManager.log_message("Quest started: %s" % quest.title, "quest")
	quest_state_changed.emit(quest_id, old_state, QuestData.State.ACTIVE)
	var inventory := _inventory()
	for item_id in quest.start_items:
		var item: Item = ItemDatabase.get_item(item_id)
		if item and inventory:
			inventory.add_item(item)
			TurnManager.log_message("You receive %s." % item.get_display_name(), "quest")
	# Items already in the pack count toward COLLECT objectives straight away.
	_recount(quest_id)
	_check_auto_complete(quest_id)
	quests_changed.emit()
	return true


## Ends an active quest in success and pays out. Doesn't insist the objectives
## are done — the timeline calling it has the last word.
func complete(quest_id: String) -> bool:
	if not is_active(quest_id):
		return false
	var quest := get_quest(quest_id)
	# State first: taking COLLECT items triggers a recount, which only touches
	# active quests, so the finished counts stay as they were.
	_set_state(quest_id, QuestData.State.COMPLETED)
	TurnManager.log_message("Quest complete: %s" % quest.title, "quest")
	var inventory := _inventory()
	for objective in quest.objectives:
		if objective.type == QuestObjective.Type.COLLECT and objective.consume_on_complete and inventory:
			_take_matching_items(inventory, objective, objective.required_count)
	_grant_rewards(quest)
	quests_changed.emit()
	return true


func fail(quest_id: String) -> bool:
	if not is_active(quest_id):
		return false
	_set_state(quest_id, QuestData.State.FAILED)
	TurnManager.log_message("Quest failed: %s" % get_quest(quest_id).title, "quest")
	quests_changed.emit()
	return true


func progress(quest_id: String, objective_id: String, amount: int = 1) -> void:
	if not is_active(quest_id) or not objective_unlocked(quest_id, objective_id):
		return
	_add_progress(quest_id, objective_id, amount)


## Marks an objective done whether or not its `requires` are — for timelines.
func set_objective_done(quest_id: String, objective_id: String) -> void:
	var objective := _objective(quest_id, objective_id)
	if objective == null or not is_active(quest_id):
		push_warning("[QuestManager] set_objective_done: no active quest objective %s/%s" % [quest_id, objective_id])
		return
	_add_progress(quest_id, objective_id, objective.required_count)


func track(quest_id: String) -> void:
	tracked_quest_id = quest_id
	quests_changed.emit()


# ─── Game hooks ───────────────────────────────────────────────────────────────

func on_npc_killed(npc: Node) -> void:
	_report_npc(npc, QuestObjective.Type.KILL)


func on_talked_to(npc: Node) -> void:
	current_npc = npc
	_report_npc(npc, QuestObjective.Type.TALK_TO)


func on_place_entered(place: Place) -> void:
	if place == null:
		return
	for quest_id in quests_in_state(QuestData.State.ACTIVE):
		for objective in _open_objectives(get_quest(quest_id), QuestObjective.Type.REACH):
			if _matches(objective, place.place_id, place.tags):
				progress(quest_id, objective.id, 1)


## COLLECT progress is whatever the pack holds, so it's recounted from scratch
## on every change rather than counting pickups.
func recount_items(_item: Item = null, _quantity: int = 0) -> void:
	var changed := false
	for quest_id in quests_in_state(QuestData.State.ACTIVE):
		changed = _recount(quest_id) or changed
		_check_auto_complete(quest_id)
	if changed:
		quests_changed.emit()


## Tags an objective's target_tags are matched against: npc.<id>, faction.<f>,
## role.<r> / creature.<kind>, type.<npc type>, variant.<v>, entry.<encounter id>.
func npc_tags(npc: Node) -> Array[String]:
	var tags: Array[String] = []
	if npc == null:
		return tags
	var npc_id := str(npc.get("npc_id"))
	if npc_id != "" and npc_id != "<null>":
		tags.append("npc." + npc_id)
	var faction := str(npc.get("faction"))
	if faction != "" and faction != "<null>":
		tags.append("faction." + faction.to_lower())
	var role := str(npc.get("role"))
	if NPC.ROLE_TAGS.has(role):
		tags.append(NPC.ROLE_TAGS[role])
	var npc_type = npc.get("npc_type")
	if npc_type is int and npc_type >= 0 and npc_type < MainGameState.NpcType.size():
		tags.append("type." + str(MainGameState.NpcType.keys()[npc_type]).to_lower())
	var variant := str(npc.get("npc_variant"))
	if variant != "" and variant != "<null>" and variant != "default":
		tags.append("variant." + variant)
	if npc.has_meta("spawn"):
		var entry_id := str(npc.get_meta("spawn").get("entry_id", ""))
		if entry_id != "":
			tags.append("entry." + entry_id)
	return tags


# ─── Save / load ──────────────────────────────────────────────────────────────

func to_dict() -> Dictionary:
	return {
		"version": VERSION,
		"progress": _progress.duplicate(true),
		"tracked": tracked_quest_id,
		"order": _start_order,
	}


## An empty or unknown-version dict means no quests started.
func from_dict(data: Dictionary) -> void:
	_progress.clear()
	tracked_quest_id = ""
	current_npc = null
	_start_order = 0
	if not data.is_empty():
		if int(data.get("version", 0)) != VERSION:
			push_warning("[QuestManager] Unknown quest_state version %s; quests reset" % data.get("version"))
		else:
			_progress = (data.get("progress", {}) as Dictionary).duplicate(true)
			tracked_quest_id = str(data.get("tracked", ""))
			_start_order = int(data.get("order", 0))
			for quest_id: String in _progress.keys():
				if not quests.has(quest_id):
					push_warning("[QuestManager] Saved quest '%s' no longer exists; dropped" % quest_id)
					_progress.erase(quest_id)
	quests_changed.emit()


# ─── Internals ────────────────────────────────────────────────────────────────

func _objective(quest_id: String, objective_id: String) -> QuestObjective:
	var quest := get_quest(quest_id)
	return quest.get_objective(objective_id) if quest else null


func _set_state(quest_id: String, new_state: int) -> void:
	var old_state := get_state(quest_id)
	_progress[quest_id]["state"] = new_state
	if tracked_quest_id == quest_id:
		var active := quests_in_state(QuestData.State.ACTIVE)
		tracked_quest_id = active[0] if not active.is_empty() else ""
	quest_state_changed.emit(quest_id, old_state, new_state)


func _add_progress(quest_id: String, objective_id: String, amount: int) -> void:
	var objective := _objective(quest_id, objective_id)
	if objective == null:
		push_warning("[QuestManager] Quest '%s' has no objective '%s'" % [quest_id, objective_id])
		return
	var before := objective_count(quest_id, objective_id)
	if before >= objective.required_count:
		return
	_set_count(quest_id, objective, mini(before + amount, objective.required_count))
	_check_auto_complete(quest_id)
	quests_changed.emit()


## Returns whether the count changed.
func _set_count(quest_id: String, objective: QuestObjective, count: int) -> bool:
	var before := objective_count(quest_id, objective.id)
	if count == before:
		return false
	_progress[quest_id]["objectives"][objective.id] = count
	objective_progressed.emit(quest_id, objective.id, count, objective.required_count)
	if before < objective.required_count and count >= objective.required_count:
		objective_completed.emit(quest_id, objective.id)
		if not objective.hidden or objective_unlocked(quest_id, objective.id):
			TurnManager.log_message("Objective complete: %s" % objective.description, "quest")
	return true


func _check_auto_complete(quest_id: String) -> void:
	var quest := get_quest(quest_id)
	if quest and quest.auto_complete and is_active(quest_id) and all_required_done(quest_id):
		complete(quest_id)


func _recount(quest_id: String) -> bool:
	var inventory := _inventory()
	if inventory == null:
		return false
	var changed := false
	for objective in get_quest(quest_id).objectives:
		if objective.type == QuestObjective.Type.COLLECT:
			var held := mini(_count_matching_items(inventory, objective), objective.required_count)
			changed = _set_count(quest_id, objective, held) or changed
	return changed


func _report_npc(npc: Node, type: int) -> void:
	if npc == null:
		return
	var npc_id := str(npc.get("npc_id"))
	var tags := npc_tags(npc)
	var inventory := _inventory()
	for quest_id in quests_in_state(QuestData.State.ACTIVE):
		for objective in _open_objectives(get_quest(quest_id), type):
			if not _matches(objective, npc_id, tags):
				continue
			if objective.hand_over_item != "":
				if inventory == null or not inventory.has_item(objective.hand_over_item):
					continue
				inventory.remove_item(objective.hand_over_item)
				var item: Item = ItemDatabase.all_items.get(objective.hand_over_item)
				var item_name: String = item.get_display_name() if item else objective.hand_over_item
				TurnManager.log_message("You hand over %s." % item_name, "quest")
			progress(quest_id, objective.id, 1)


## Unlocked, unfinished objectives of `type`.
func _open_objectives(quest: QuestData, type: int) -> Array[QuestObjective]:
	var open: Array[QuestObjective] = []
	for objective in quest.objectives:
		if objective.type == type and not objective_done(quest.id, objective.id) and objective_unlocked(quest.id, objective.id):
			open.append(objective)
	return open


func _matches(objective: QuestObjective, target_id: String, tags: Array) -> bool:
	if objective.target_id != "":
		return objective.target_id == target_id
	if objective.target_tags.is_empty():
		return false
	for tag in objective.target_tags:
		if not tag in tags:
			return false
	return true


func _count_matching_items(inventory: Inventory, objective: QuestObjective) -> int:
	if objective.target_id != "":
		return inventory.get_item_count(objective.target_id)
	var total := 0
	for slot in inventory.get_all_items():
		if _matches(objective, "", slot.item.tags):
			total += int(slot.quantity)
	return total


func _take_matching_items(inventory: Inventory, objective: QuestObjective, amount: int) -> void:
	if objective.target_id != "":
		inventory.remove_item(objective.target_id, amount)
		return
	var ids: Array[String] = []
	for slot in inventory.get_all_items():
		if _matches(objective, "", slot.item.tags) and not slot.item.id in ids:
			ids.append(slot.item.id)
	for item_id in ids:
		if amount <= 0:
			break
		amount -= inventory.remove_item(item_id, amount)


func _grant_rewards(quest: QuestData) -> void:
	var inventory := _inventory()
	for reward in quest.rewards:
		match reward.type:
			QuestReward.Type.ITEM:
				var item: Item = ItemDatabase.get_item(reward.reward_id)
				if item and inventory:
					inventory.add_item(item, reward.quantity)
					TurnManager.log_message("You receive %s%s." % [item.get_display_name(),
						" x%d" % reward.quantity if reward.quantity > 1 else ""], "quest")
			QuestReward.Type.GOLD:
				var player := _player()
				if player:
					player.gold += reward.quantity
				TurnManager.log_message("You receive %d gold." % reward.quantity, "quest")
			QuestReward.Type.FLAG:
				_set_dialogic_flag(reward.reward_id)
			QuestReward.Type.CUSTOM:
				reward_custom.emit(quest.id, reward)


## Sets a Dialogic variable to true, creating its folders if the variable
## wasn't declared in Dialogic's Variables editor.
func _set_dialogic_flag(path: String) -> void:
	if Dialogic.VAR.has(path):
		Dialogic.VAR.set_variable(path, true)
		return
	var folder: Dictionary = Dialogic.current_state_info.get_or_add("variables", {})
	var parts := path.split(".")
	for i in parts.size() - 1:
		if not folder.get(parts[i]) is Dictionary:
			folder[parts[i]] = {}
		folder = folder[parts[i]]
	folder[parts[-1]] = true


func _on_hour_changed(_hour: int) -> void:
	var now := WorldClock.total_hours()
	for quest_id in quests_in_state(QuestData.State.ACTIVE):
		var limit := get_quest(quest_id).time_limit_hours
		if limit > 0 and now - float(_progress[quest_id].get("started_hour", now)) >= limit:
			fail(quest_id)


func _player() -> Node:
	return get_tree().get_first_node_in_group("Player") if is_inside_tree() else null


func _inventory() -> Inventory:
	if inventory_override:
		return inventory_override
	var player := _player()
	if player and player.has_method("get_inventory"):
		return player.get_inventory()
	return null
