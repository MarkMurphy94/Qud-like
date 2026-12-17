extends Node

## Quest system checks. Open scenes/tests/quest_test.tscn and press F6; results
## go to the Output panel. Builds its own quests and inventory, and puts the
## real QuestManager state back when it's done.

class StubNpc extends Node:
	var npc_id := ""
	var faction := ""
	var role := "CIVILIAN"
	var npc_type := 0
	var npc_variant := "default"

var _failures: int = 0
var _saved_quests: Dictionary
var _saved_state: Dictionary
var _saved_time: int
var _inventory: Inventory


func _ready() -> void:
	_saved_quests = QuestManager.quests
	_saved_state = QuestManager.to_dict()
	_saved_time = TurnManager.world_time
	_inventory = Inventory.new()
	add_child(_inventory)
	_inventory.item_added.connect(QuestManager.recount_items)
	_inventory.item_removed.connect(QuestManager.recount_items)
	QuestManager.inventory_override = _inventory

	_check_shipped_quests()
	_check_validation()
	_check_start_rules()
	_check_objective_order()
	_check_matching()
	_check_collect()
	_check_rewards()
	_check_time_limit()
	_check_round_trip()
	_check_importer()
	_check_dialogue()

	QuestManager.inventory_override = null
	QuestManager.quests = _saved_quests
	QuestManager.from_dict(_saved_state)
	TurnManager.world_time = _saved_time
	WorldClock.sync()
	Dialogic.VAR.reset()
	print("[QuestTest] Done — %d failure(s)" % _failures)


func _check_shipped_quests() -> void:
	var loaded := QuestLibrary.load_all()
	_expect(loaded.has("deliver_to_rogsby"), "demo quest loads and validates")
	for quest: QuestData in loaded.values():
		for item_id in quest.start_items:
			_expect(ItemDatabase.has_item(item_id), "%s start item %s exists" % [quest.id, item_id])
		for objective in quest.objectives:
			if objective.hand_over_item != "":
				_expect(ItemDatabase.has_item(objective.hand_over_item), "%s hand_over item %s exists" % [quest.id, objective.hand_over_item])
		for reward in quest.rewards:
			if reward.type == QuestReward.Type.ITEM:
				_expect(ItemDatabase.has_item(reward.reward_id), "%s reward %s exists" % [quest.id, reward.reward_id])


func _check_validation() -> void:
	var empty := QuestData.new()
	_expect(not QuestLibrary.validate(empty, {}).is_empty(), "quest with no id or objectives is rejected")
	var bad := _quest("bad", [_objective("a", QuestObjective.Type.TALK_TO, "x"), _objective("a", QuestObjective.Type.CUSTOM)])
	bad.prerequisites = ["missing"]
	bad.objectives[1].requires = ["nope"]
	var problems := QuestLibrary.validate(bad, {"bad": bad})
	_expect(problems.size() >= 3, "duplicate objective, unknown requires and unknown prerequisite reported (%s)" % [problems])
	var untargeted := _quest("untargeted", [_objective("a", QuestObjective.Type.KILL)])
	_expect(not QuestLibrary.validate(untargeted, {}).is_empty(), "KILL objective without a target is rejected")
	var good := _quest("good", [_objective("a", QuestObjective.Type.TALK_TO, "x")])
	_expect(QuestLibrary.validate(good, {}).is_empty(), "valid quest passes")


func _check_start_rules() -> void:
	var first := _quest("first", [_objective("a", QuestObjective.Type.CUSTOM)])
	var second := _quest("second", [_objective("a", QuestObjective.Type.CUSTOM)])
	second.prerequisites = ["first"]
	var again := _quest("again", [_objective("a", QuestObjective.Type.CUSTOM)])
	again.repeatable = true
	_use([first, second, again])

	_expect(not QuestManager.can_start("second"), "prerequisite blocks start")
	_expect(not QuestManager.start("second"), "start refused while prerequisite open")
	_expect(QuestManager.start("first"), "first starts")
	_expect(not QuestManager.start("first"), "an active quest can't start twice")
	_expect(QuestManager.state_of("first") == "active", "state_of names the state")
	_expect(QuestManager.complete("first"), "first completes")
	_expect(not QuestManager.can_start("first"), "completed non-repeatable can't restart")
	_expect(QuestManager.can_start("second"), "prerequisite done unlocks second")

	QuestManager.start("again")
	QuestManager.set_objective_done("again", "a")
	QuestManager.fail("again")
	_expect(QuestManager.is_failed("again"), "fail sets FAILED")
	_expect(QuestManager.start("again"), "repeatable quest restarts after failing")
	_expect(QuestManager.objective_count("again", "a") == 0, "restart resets objective progress")
	_expect(QuestManager.tracked_quest_id == "again", "starting a quest tracks it")


func _check_objective_order() -> void:
	var first := _objective("first", QuestObjective.Type.CUSTOM)
	var second := _objective("second", QuestObjective.Type.CUSTOM)
	second.requires = ["first"]
	var optional := _objective("bonus", QuestObjective.Type.CUSTOM)
	optional.optional = true
	var quest := _quest("ordered", [first, second, optional])
	quest.auto_complete = true
	_use([quest])
	QuestManager.start("ordered")
	QuestManager.progress("ordered", "second")
	_expect(QuestManager.objective_count("ordered", "second") == 0, "locked objective doesn't progress")
	QuestManager.progress("ordered", "first")
	_expect(QuestManager.objective_done("ordered", "first"), "first objective done")
	QuestManager.progress("ordered", "second", 5)
	_expect(QuestManager.objective_count("ordered", "second") == 1, "progress clamps to required_count")
	_expect(QuestManager.is_completed("ordered"), "auto_complete fires without optional objectives")

	var manual := _quest("manual", [_objective("a", QuestObjective.Type.CUSTOM)])
	_use([manual])
	QuestManager.start("manual")
	QuestManager.progress("manual", "a")
	_expect(QuestManager.ready_to_turn_in("manual"), "finished quest without auto_complete waits for turn-in")
	_expect(QuestManager.is_active("manual"), "…and stays active")


func _check_matching() -> void:
	var kill := _objective("bandits", QuestObjective.Type.KILL)
	kill.target_tags = ["role.bandit"]
	kill.required_count = 2
	var talk := _objective("elder", QuestObjective.Type.TALK_TO, "elder")
	var deliver := _objective("deliver", QuestObjective.Type.TALK_TO, "smith")
	deliver.hand_over_item = "health_potion"
	var reach := _objective("ruins", QuestObjective.Type.REACH)
	reach.target_tags = ["place.ruins"]
	var giver_quest := _quest("matching", [kill, talk, deliver, reach])
	giver_quest.giver_id = "elder"
	var offered := _quest("offered", [_objective("a", QuestObjective.Type.CUSTOM)])
	offered.giver_id = "elder"
	_use([giver_quest, offered])

	var elder := _npc("elder")
	_expect(QuestManager.quests_for_npc(elder)["available"].size() == 2, "giver offers both its quests")
	QuestManager.start("matching")
	_expect(QuestManager.quests_for_npc(elder)["target"] == ["matching"], "elder is a TALK_TO target")

	var bandit := _npc("", "OUTLAW")
	var villager := _npc("", "CIVILIAN")
	QuestManager.on_npc_killed(villager)
	_expect(QuestManager.objective_count("matching", "bandits") == 0, "killing a villager doesn't count")
	QuestManager.on_npc_killed(bandit)
	QuestManager.on_npc_killed(bandit)
	_expect(QuestManager.objective_done("matching", "bandits"), "two bandit kills finish the objective")

	QuestManager.on_talked_to(elder)
	_expect(QuestManager.objective_done("matching", "elder"), "talking to the elder counts")
	_expect(QuestManager.current_npc == elder, "on_talked_to records the speaker")

	var smith := _npc("smith")
	QuestManager.on_talked_to(smith)
	_expect(not QuestManager.objective_done("matching", "deliver"), "delivery needs the item in the pack")
	_inventory.add_item(ItemDatabase.get_item("health_potion"))
	QuestManager.on_talked_to(smith)
	_expect(QuestManager.objective_done("matching", "deliver"), "delivery counts with the item")
	_expect(not _inventory.has_item("health_potion"), "delivered item is handed over")

	var town := Place.new()
	town.place_id = "test_town"
	town.tags = ["place.town"]
	QuestManager.on_place_entered(town)
	_expect(not QuestManager.objective_done("matching", "ruins"), "wrong place doesn't count")
	var ruins := Place.new()
	ruins.place_id = "test_ruins"
	ruins.tags = ["place.ruins", "biome.temperate"]
	QuestManager.on_place_entered(ruins)
	_expect(QuestManager.ready_to_turn_in("matching"), "every objective done after reaching the ruins")
	_expect(QuestManager.quests_for_npc(elder)["turn_in"] == ["matching"], "giver takes the turn-in")
	for npc in [elder, bandit, villager, smith]:
		npc.free()


func _check_collect() -> void:
	_inventory.clear()
	var collect := _objective("potions", QuestObjective.Type.COLLECT, "health_potion")
	collect.required_count = 3
	collect.consume_on_complete = true
	var quest := _quest("collect", [collect])
	_use([quest])
	_inventory.add_item(ItemDatabase.get_item("health_potion"), 1)
	QuestManager.start("collect")
	_expect(QuestManager.objective_count("collect", "potions") == 1, "items held before starting count")
	_inventory.add_item(ItemDatabase.get_item("health_potion"), 3)
	_expect(QuestManager.objective_done("collect", "potions"), "collecting enough finishes the objective")
	_inventory.remove_item("health_potion", 2)
	_expect(QuestManager.objective_count("collect", "potions") == 2, "dropping items undoes progress")
	_inventory.add_item(ItemDatabase.get_item("health_potion"), 2)
	QuestManager.complete("collect")
	_expect(_inventory.get_item_count("health_potion") == 1, "consume_on_complete takes required_count items")
	_inventory.clear()


func _check_rewards() -> void:
	var quest := _quest("rewarded", [_objective("a", QuestObjective.Type.CUSTOM)])
	quest.start_items = ["health_potion"]
	var item_reward := QuestReward.new()
	item_reward.reward_id = "health_potion"
	item_reward.quantity = 2
	var flag_reward := QuestReward.new()
	flag_reward.type = QuestReward.Type.FLAG
	flag_reward.reward_id = "quest_test.flag"
	quest.rewards = [item_reward, flag_reward]
	_use([quest])
	QuestManager.start("rewarded")
	_expect(_inventory.get_item_count("health_potion") == 1, "start_items are handed over")
	QuestManager.complete("rewarded")
	_expect(_inventory.get_item_count("health_potion") == 3, "ITEM reward granted")
	_expect(Dialogic.VAR.get_variable("quest_test.flag", false, true) == true, "FLAG reward sets the Dialogic variable")
	_inventory.clear()


func _check_time_limit() -> void:
	var quest := _quest("timed", [_objective("a", QuestObjective.Type.CUSTOM)])
	quest.time_limit_hours = 3
	_use([quest])
	TurnManager.world_time = 0
	WorldClock.sync()
	QuestManager.start("timed")
	var ticks_per_hour := TurnManager.TICKS_PER_ACTION * TurnManager.TURNS_PER_GAME_HOUR
	TurnManager.world_time = ticks_per_hour * 2
	QuestManager._on_hour_changed(2)
	_expect(QuestManager.is_active("timed"), "still active inside the limit")
	TurnManager.world_time = ticks_per_hour * 3
	QuestManager._on_hour_changed(3)
	_expect(QuestManager.is_failed("timed"), "fails once the limit passes")


func _check_round_trip() -> void:
	var counted := _objective("count", QuestObjective.Type.CUSTOM)
	counted.required_count = 5
	_use([_quest("saved", [counted]), _quest("done", [_objective("a", QuestObjective.Type.CUSTOM)])])
	QuestManager.start("done")
	QuestManager.complete("done")
	QuestManager.start("saved")
	QuestManager.progress("saved", "count", 2)

	var res := SaveGameResource.new()
	res.quest_state = QuestManager.to_dict()
	var checkpoint := res.deep_copy()
	QuestManager.progress("saved", "count", 2)
	_expect(int(checkpoint.quest_state["progress"]["saved"]["objectives"]["count"]) == 2, "checkpoint copy doesn't share live progress")

	QuestManager.from_dict(checkpoint.quest_state)
	_expect(QuestManager.objective_count("saved", "count") == 2, "round trip restores objective counts")
	_expect(QuestManager.is_completed("done"), "round trip restores states")
	_expect(QuestManager.tracked_quest_id == "saved", "round trip restores the tracked quest")
	QuestManager.from_dict({"version": 999})
	_expect(QuestManager.quests_in_state(QuestData.State.ACTIVE).is_empty(), "unknown version resets")


func _check_importer() -> void:
	var draft := FileAccess.get_file_as_string(QuestImporter.DRAFT_DIR.path_join("deliver_to_rogsby.md"))
	_expect(not draft.is_empty(), "example draft exists")
	var result := QuestImporter.parse(draft)
	var quest: QuestData = result["quest"]
	_expect((result["errors"] as Array).is_empty(), "example draft parses cleanly (%s)" % [result["errors"]])
	_expect(quest.id == "deliver_to_rogsby" and quest.title == "A Letter for Rogsby", "header and title read")
	_expect(quest.giver_id == "groff" and quest.start_items.size() == 1 and quest.start_items[0] == "groff_letter", "giver and start_items read")
	_expect(not quest.repeatable and not quest.auto_complete, "yes/no fields read")
	_expect(quest.objectives.size() == 1 and quest.objectives[0].type == QuestObjective.Type.TALK_TO, "objective row read")
	_expect(quest.objectives[0].hand_over_item == "groff_letter", "hand_over column read")
	_expect(quest.rewards.size() == 3 and quest.rewards[1].reward_id == "health_potion" and quest.rewards[1].quantity == 2, "reward rows read")
	_expect(quest.description.begins_with("Groff has too many"), "description read")
	_expect(QuestLibrary.validate(quest, {}).is_empty(), "imported quest validates")

	var notion := "# **Odd**\nID: odd\nTurn In: elder\n\n## Objectives\n| ID | Type | Count |\n|:---|:---:|---|\n| a | Talk To | 2 |\n| b | dance | 1 |\n| c | kill | x |\n"
	var odd := QuestImporter.parse(notion)
	_expect(odd["quest"].turn_in_id == "elder" and odd["quest"].title == "Odd", "keys are case- and space-insensitive")
	_expect(odd["quest"].objectives.size() == 2 and odd["quest"].objectives[0].required_count == 2, "Notion-style table read")
	_expect((odd["errors"] as Array).size() == 2, "unknown type and bad count reported (%s)" % [odd["errors"]])

	var talk: Dictionary = result["dialogue"]
	_expect(talk.has("groff") and talk.has("rogsby"), "dialogue blocks read per NPC")
	_expect(talk.get("groff", {}).keys().size() == 4 and talk.get("rogsby", {}).has("deliver"), "dialogue stages read")
	var offer: String = talk.get("groff", {}).get("offer", "")
	_expect('\t\t[quest id="deliver_to_rogsby"]' in offer, "[start] expands inside its choice, indentation kept")
	_expect('[quest action="complete" id="deliver_to_rogsby"]' in talk.get("groff", {}).get("turn_in", ""), "turn_in gets [complete] when it has none")

	var notion_talk := "ID: talky\n## Objectives\n| id | type | target |\n|---|---|---|\n| ask | persuade | elder |\n## Dialogue\n### elder | ask\nElder: Why should I?\n\\- Because.\n    \\[done ask\\]\n### elder | offer\nElder: No start here.\n### elder | nonsense\nElder: Hm.\n"
	var parsed_talk := QuestImporter.parse(notion_talk)
	var ask: String = parsed_talk["dialogue"].get("elder", {}).get("ask", "")
	_expect('- Because.\n\t[quest action="objective_done" id="talky" objective="ask"]' in ask, "Notion escapes and space indents become Dialogic text (%s)" % ask)
	_expect((parsed_talk["errors"] as Array).size() == 2, "offer without [start] and unknown stage reported (%s)" % [parsed_talk["errors"]])


func _check_dialogue() -> void:
	var first := _objective("first", QuestObjective.Type.CUSTOM)
	var second := _objective("second", QuestObjective.Type.CUSTOM)
	second.requires = ["first"]
	var quest := _quest("chatty", [first, second])
	quest.giver_id = "giver"
	quest.dialogue = {
		"giver": {"offer": "offer.dtl", "active": "active.dtl", "turn_in": "turn_in.dtl", "completed": "done.dtl"},
		"target": {"first": "first.dtl", "second": "second.dtl"},
	}
	var other := _quest("other", [_objective("a", QuestObjective.Type.CUSTOM)])
	other.dialogue = {"giver": {"active": "other_active.dtl"}}
	_use([quest, other])
	var giver := _npc("giver")
	var target := _npc("target")
	var stranger := _npc("stranger")

	_expect(QuestManager.dialogue_for(giver) == "offer.dtl", "offer plays before the quest starts")
	_expect(QuestManager.dialogue_for(target) == "", "no stage yet for the target")
	_expect(QuestManager.dialogue_for(stranger) == "", "NPC with no quest dialogue falls back")
	QuestManager.start("chatty")
	_expect(QuestManager.dialogue_for(giver) == "active.dtl", "active plays while in progress")
	_expect(QuestManager.dialogue_for(target) == "first.dtl", "open objective plays for its target")
	QuestManager.progress("chatty", "first")
	_expect(QuestManager.dialogue_for(target) == "second.dtl", "the unfinished objective outranks the finished one")
	QuestManager.start("other")
	_expect(QuestManager.dialogue_for(giver) == "other_active.dtl", "equal stages go to the most recent quest")
	QuestManager.progress("chatty", "second")
	_expect(QuestManager.dialogue_for(giver) == "turn_in.dtl", "turn_in outranks another quest's active")
	QuestManager.complete("chatty")
	_expect(QuestManager.dialogue_for(giver) == "other_active.dtl", "completed ranks below active")
	QuestManager.complete("other")
	_expect(QuestManager.dialogue_for(giver) == "done.dtl", "completed plays once nothing else does")
	for npc in [giver, target, stranger]:
		npc.free()


# ─── Helpers ──────────────────────────────────────────────────────────────────

func _use(quest_list: Array) -> void:
	var by_id := {}
	for quest: QuestData in quest_list:
		by_id[quest.id] = quest
	QuestManager.quests = by_id
	QuestManager.reset()


func _quest(id: String, objectives: Array) -> QuestData:
	var quest := QuestData.new()
	quest.id = id
	quest.title = id.capitalize()
	quest.objectives.assign(objectives)
	return quest


func _objective(id: String, type: int, target_id := "") -> QuestObjective:
	var objective := QuestObjective.new()
	objective.id = id
	objective.description = id
	objective.type = type
	objective.target_id = target_id
	return objective


func _npc(npc_id: String, role := "CIVILIAN") -> StubNpc:
	var npc := StubNpc.new()
	npc.npc_id = npc_id
	npc.role = role
	return npc


func _expect(condition: bool, label: String) -> void:
	if condition:
		return
	_failures += 1
	push_error("[QuestTest] FAIL: %s" % label)
