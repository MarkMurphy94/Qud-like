@tool
class_name QuestImporter
extends RefCounted

## Turns a quest written as Markdown (a Notion page exported or copied as
## Markdown, laid out like quest_drafts/_TEMPLATE.md) into a QuestData resource.
##
## Layout: "# Title", then "key: value" lines, then "## Description",
## "## Objectives" and "## Rewards" sections, the last two as pipe tables. Any
## other "##" section (notes, dialogue drafts) is ignored. Keys and column
## names are case-insensitive, and spaces count as underscores, so
## "Turn in:" == "turn_in:". Lists are comma-separated.

const DRAFT_DIR := "res://quest_drafts/"

const _TRUE_WORDS := ["yes", "y", "true", "x", "1", "✓", "✔", "✅", "[x]"]


## { "quest": QuestData or null, "errors": Array[String] }
static func parse(text: String) -> Dictionary:
	var errors: Array[String] = []
	var quest := QuestData.new()
	var fields := {}
	var description: Array[String] = []
	var tables := {"objectives": [], "rewards": []}
	var section := ""
	var table_columns: Array[String] = []

	for raw_line in text.replace("\r", "").split("\n"):
		var line := raw_line.strip_edges()
		if line.begins_with("# ") and quest.title.is_empty():
			quest.title = _clean(line.substr(2))
			continue
		if line.begins_with("## "):
			section = _key(line.substr(3))
			table_columns = []
			continue
		match section:
			"":
				var colon := line.find(":")
				if colon > 0:
					fields[_key(line.substr(0, colon))] = _clean(line.substr(colon + 1))
			"description":
				description.append(raw_line.strip_edges(false, true))
			"objectives", "rewards":
				if not line.begins_with("|"):
					continue
				var cells := _cells(line)
				if table_columns.is_empty():
					for cell in cells:
						table_columns.append(_key(cell))
				elif not _is_separator(cells):
					var row := {}
					for i in mini(cells.size(), table_columns.size()):
						row[table_columns[i]] = cells[i]
					tables[section].append(row)

	quest.id = fields.get("id", "")
	if fields.get("category", "") != "":
		quest.category = fields["category"]
	quest.giver_id = fields.get("giver", fields.get("giver_id", ""))
	quest.turn_in_id = fields.get("turn_in", fields.get("turn_in_id", ""))
	quest.prerequisites.assign(_list(fields.get("prerequisites", "")))
	quest.start_items.assign(_list(fields.get("start_items", "")))
	quest.repeatable = _bool(fields.get("repeatable", ""))
	quest.auto_complete = _bool(fields.get("auto_complete", ""))
	quest.time_limit_hours = _int(fields.get("time_limit_hours", ""), 0, "time_limit_hours", errors)
	quest.description = "\n".join(PackedStringArray(description)).strip_edges()

	for row: Dictionary in tables["objectives"]:
		var objective := _objective(row, errors)
		if objective:
			quest.objectives.append(objective)
	for row: Dictionary in tables["rewards"]:
		var reward := _reward(row, errors)
		if reward:
			quest.rewards.append(reward)
	if quest.title.is_empty():
		quest.title = quest.id.capitalize()
	return {"quest": quest, "errors": errors}


## Imports every .md in `draft_dir` (skipping names that start with "_") into
## `out_dir/<id>.tres`. Nothing is written when any draft has errors, so a
## batch whose quests depend on each other lands together or not at all.
static func import_folder(draft_dir: String = DRAFT_DIR, out_dir: String = QuestLibrary.QUEST_DIR) -> Array[String]:
	var report: Array[String] = []
	var parsed: Array[QuestData] = []
	var failed := false
	var dir := DirAccess.open(draft_dir)
	if dir == null:
		return ["No draft folder at %s" % draft_dir]
	for file_name in dir.get_files():
		if not file_name.ends_with(".md") or file_name.begins_with("_"):
			continue
		var text := FileAccess.get_file_as_string(draft_dir.path_join(file_name))
		var result := parse(text)
		var quest: QuestData = result["quest"]
		var errors: Array[String] = result["errors"]
		if quest.id.is_empty():
			errors.append("no id")
		for other in parsed:
			if other.id == quest.id:
				errors.append("id '%s' is used by another draft" % quest.id)
		if errors.is_empty():
			parsed.append(quest)
		else:
			failed = true
			report.append("%s: %s" % [file_name, "; ".join(PackedStringArray(errors))])

	var known := QuestLibrary.load_all()
	for quest in parsed:
		known[quest.id] = quest
	for quest in parsed:
		var problems := QuestLibrary.validate(quest, known)
		if not problems.is_empty():
			failed = true
			report.append("%s: %s" % [quest.id, "; ".join(PackedStringArray(problems))])
	if failed:
		report.append("Nothing written: fix the drafts above and run again.")
		return report

	for quest in parsed:
		var path := out_dir.path_join(quest.id + ".tres")
		quest.take_over_path(path)
		var err := ResourceSaver.save(quest, path)
		report.append("%s -> %s%s" % [quest.id, path, "" if err == OK else " FAILED (%s)" % error_string(err)])
	if parsed.is_empty():
		report.append("No drafts found in %s" % draft_dir)
	return report


static func _objective(row: Dictionary, errors: Array[String]) -> QuestObjective:
	var objective := QuestObjective.new()
	objective.id = row.get("id", "")
	if objective.id.is_empty():
		errors.append("objective row with no id")
		return null
	var type_name: String = _key(row.get("type", "custom")).to_upper()
	if not QuestObjective.Type.has(type_name):
		errors.append("objective '%s': unknown type '%s' (use %s)" % [objective.id, row.get("type", ""), ", ".join(PackedStringArray(QuestObjective.Type.keys())).to_lower()])
		return null
	objective.type = QuestObjective.Type[type_name]
	objective.description = row.get("description", "")
	objective.target_id = row.get("target", row.get("target_id", ""))
	objective.target_tags.assign(_list(row.get("tags", row.get("target_tags", ""))))
	objective.required_count = _int(row.get("count", row.get("required_count", "")), 1, "objective '%s' count" % objective.id, errors)
	objective.requires.assign(_list(row.get("requires", "")))
	objective.optional = _bool(row.get("optional", ""))
	objective.hidden = _bool(row.get("hidden", ""))
	objective.consume_on_complete = _bool(row.get("consume", row.get("consume_on_complete", "")))
	objective.hand_over_item = row.get("hand_over", row.get("hand_over_item", ""))
	return objective


static func _reward(row: Dictionary, errors: Array[String]) -> QuestReward:
	var reward := QuestReward.new()
	var type_name: String = _key(row.get("type", "item")).to_upper()
	if not QuestReward.Type.has(type_name):
		errors.append("reward: unknown type '%s' (use %s)" % [row.get("type", ""), ", ".join(PackedStringArray(QuestReward.Type.keys())).to_lower()])
		return null
	reward.type = QuestReward.Type[type_name]
	reward.reward_id = row.get("id", row.get("reward_id", ""))
	reward.quantity = _int(row.get("quantity", ""), 1, "reward quantity", errors)
	reward.display_name = row.get("display_name", row.get("display", ""))
	return reward


## Notion wraps cells and values in **bold**, `code` or escapes.
static func _clean(value: String) -> String:
	return value.replace("\\_", "_").replace("**", "").replace("`", "").strip_edges()


static func _key(value: String) -> String:
	return _clean(value).to_lower().replace(" ", "_").replace("-", "_")


static func _cells(line: String) -> Array[String]:
	var inner := line.strip_edges().trim_prefix("|").trim_suffix("|")
	var cells: Array[String] = []
	for cell in inner.split("|"):
		cells.append(_clean(cell))
	return cells


static func _is_separator(cells: Array[String]) -> bool:
	for cell in cells:
		if not cell.replace("-", "").replace(":", "").strip_edges().is_empty():
			return false
	return true


static func _list(value: String) -> Array[String]:
	var out: Array[String] = []
	for part in value.split(","):
		var item := _clean(part)
		if not item.is_empty():
			out.append(item)
	return out


static func _bool(value: String) -> bool:
	return _clean(value).to_lower() in _TRUE_WORDS


static func _int(value: String, fallback: int, label: String, errors: Array[String]) -> int:
	var cleaned := _clean(value)
	if cleaned.is_empty():
		return fallback
	if not cleaned.is_valid_int():
		errors.append("%s: '%s' is not a whole number" % [label, cleaned])
		return fallback
	return cleaned.to_int()
