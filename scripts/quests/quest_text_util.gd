class_name QuestTextUtil
extends RefCounted

## Shared wording for the quest tracker and quest log.


## { "text", "done" } per objective the player can see, plus a "Return to …"
## line once a quest is ready to hand in.
static func objective_lines(quest: QuestData) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var finished := QuestManager.get_state(quest.id) != QuestData.State.ACTIVE
	for objective in quest.objectives:
		var done := QuestManager.objective_done(quest.id, objective.id)
		if objective.hidden and not done and not QuestManager.objective_unlocked(quest.id, objective.id):
			continue
		var text := objective.description
		if objective.required_count > 1:
			text += " (%d/%d)" % [QuestManager.objective_count(quest.id, objective.id), objective.required_count]
		if objective.optional:
			text += " [optional]"
		out.append({"text": ("[x] " if done else "[ ] ") + text, "done": done or finished})
	if QuestManager.ready_to_turn_in(quest.id):
		out.append({"text": "[ ] Return to %s" % npc_label(quest.turn_in_npc()), "done": false})
	return out


static func reward_lines(quest: QuestData) -> Array[String]:
	var out: Array[String] = []
	for reward in quest.rewards:
		if reward.display_name != "":
			out.append(reward.display_name)
			continue
		match reward.type:
			QuestReward.Type.ITEM:
				var item: Item = ItemDatabase.all_items.get(reward.reward_id)
				var item_name: String = item.get_display_name() if item else reward.reward_id
				out.append(item_name + (" x%d" % reward.quantity if reward.quantity > 1 else ""))
			QuestReward.Type.GOLD:
				out.append("%d gold" % reward.quantity)
	return out


## "groff_the_giver" -> "Groff The Giver". NPC ids are the only name a quest has
## for someone who may not be loaded.
static func npc_label(npc_id: String) -> String:
	return npc_id.replace("_", " ").capitalize() if npc_id != "" else "the quest giver"
