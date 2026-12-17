@tool
class_name QuestLibrary
extends RefCounted

## Loads and validates quest definitions. Static so the Dialogic Quest event can
## list quests in the editor, where the QuestManager autoload isn't running.

const QUEST_DIR := "res://resources/quests/"


## quest id -> QuestData. Invalid quests are reported and left out.
static func load_all(dir: String = QUEST_DIR) -> Dictionary:
	var found: Array[QuestData] = []
	_collect(dir, found)
	var quests := {}
	for quest in found:
		if quests.has(quest.id):
			push_warning("[QuestLibrary] Duplicate quest id '%s' in %s; skipped" % [quest.id, quest.resource_path])
			continue
		quests[quest.id] = quest
	for quest_id: String in quests.keys():
		var problems := validate(quests[quest_id], quests)
		if not problems.is_empty():
			push_warning("[QuestLibrary] %s dropped: %s" % [quests[quest_id].resource_path, "; ".join(problems)])
			quests.erase(quest_id)
	return quests


## Empty when `quest` is usable. `known` is every loaded quest, for prerequisites.
static func validate(quest: QuestData, known: Dictionary) -> Array[String]:
	var problems: Array[String] = []
	if quest.id.is_empty():
		problems.append("no id")
	if quest.objectives.is_empty():
		problems.append("no objectives")
	var objective_ids := {}
	for objective in quest.objectives:
		if objective == null:
			problems.append("empty objective slot")
			continue
		if objective.id.is_empty():
			problems.append("objective with no id")
		elif objective_ids.has(objective.id):
			problems.append("duplicate objective '%s'" % objective.id)
		objective_ids[objective.id] = true
		if objective.required_count < 1:
			problems.append("objective '%s' needs required_count >= 1" % objective.id)
		if objective.type != QuestObjective.Type.CUSTOM and objective.target_id.is_empty() and objective.target_tags.is_empty():
			problems.append("objective '%s' has no target" % objective.id)
	for objective in quest.objectives:
		if objective == null:
			continue
		for required in objective.requires:
			if not objective_ids.has(required):
				problems.append("objective '%s' requires unknown '%s'" % [objective.id, required])
	for prerequisite in quest.prerequisites:
		if prerequisite == quest.id or not known.has(prerequisite):
			problems.append("bad prerequisite '%s'" % prerequisite)
	for reward in quest.rewards:
		if reward == null:
			problems.append("empty reward slot")
		elif reward.type in [QuestReward.Type.ITEM, QuestReward.Type.FLAG] and reward.reward_id.is_empty():
			problems.append("reward with no reward_id")
	for npc_id in quest.dialogue:
		for stage in quest.dialogue[npc_id]:
			if not is_dialogue_stage(quest, stage):
				problems.append("dialogue for '%s' has unknown stage '%s'" % [npc_id, stage])
			elif not ResourceLoader.exists(quest.dialogue[npc_id][stage]):
				problems.append("dialogue timeline %s is missing" % quest.dialogue[npc_id][stage])
	return problems


static func is_dialogue_stage(quest: QuestData, stage: String) -> bool:
	return stage in QuestData.DIALOGUE_STAGES or quest.get_objective(stage) != null


static func _collect(dir: String, out: Array[QuestData]) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for entry in ResourceLoader.list_directory(dir):
		if entry.ends_with("/"):
			_collect(dir.path_join(entry), out)
		elif entry.ends_with(".tres") or entry.ends_with(".res"):
			var res := load(dir.path_join(entry))
			if res is QuestData:
				out.append(res)
