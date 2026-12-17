@tool
class_name QuestImporter
extends RefCounted

## Turns a quest written as Markdown (a Notion page exported or copied as
## Markdown, laid out like quest_drafts/_TEMPLATE.md) into a QuestData resource.
##
## Layout: "# Title", then "key: value" lines, then "## Description",
## "## Objectives" and "## Rewards" sections, the last two as pipe tables, and
## "## Dialogue", whose "### npc_id | stage" blocks are Dialogic timeline text.
## Any other "##" section (notes) is ignored. Keys and column names are
## case-insensitive, and spaces count as underscores, so "Turn in:" ==
## "turn_in:". Lists are comma-separated.

const DRAFT_DIR := "res://quest_drafts/"
## Each quest's conversations are written to <TIMELINE_DIR>/<quest id>/.
const TIMELINE_DIR := "res://dialogic/timelines/quests/"

const _TRUE_WORDS := ["yes", "y", "true", "x", "1", "✓", "✔", "✅", "[x]"]


## { "quest": QuestData, "errors": Array[String],
##   "dialogue": { npc_id: { stage: timeline text } } }
static func parse(text: String) -> Dictionary:
	var errors: Array[String] = []
	var quest := QuestData.new()
	var fields := {}
	var description: Array[String] = []
	var tables := {"objectives": [], "rewards": []}
	var section := ""
	var table_columns: Array[String] = []
	var dialogue_lines := {}
	var dialogue_key: Array = []
	var in_fence := false

	for raw_line in text.replace("\r", "").split("\n"):
		var line := raw_line.strip_edges()
		if section == "dialogue" and line.begins_with("```"):
			in_fence = not in_fence
			continue
		if in_fence:
			_add_dialogue_line(dialogue_lines, dialogue_key, raw_line, true)
			continue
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
			"dialogue":
				if line.begins_with("### "):
					var parts := line.substr(4).split("|")
					if parts.size() != 2:
						errors.append("dialogue heading '%s' should read 'npc_id | stage'" % _clean(line.substr(4)))
						dialogue_key = []
						continue
					dialogue_key = [_clean(parts[0]), _key(parts[1])]
					(dialogue_lines.get_or_add(dialogue_key[0], {}) as Dictionary).get_or_add(dialogue_key[1], [])
				else:
					_add_dialogue_line(dialogue_lines, dialogue_key, raw_line, false)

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
	var dialogue := _build_dialogue(quest, dialogue_lines, errors)
	return {"quest": quest, "errors": errors, "dialogue": dialogue}


## Imports every .md in `draft_dir` (skipping names that start with "_") into
## `out_dir/<id>.tres`. Nothing is written when any draft has errors, so a
## batch whose quests depend on each other lands together or not at all.
static func import_folder(draft_dir: String = DRAFT_DIR, out_dir: String = QuestLibrary.QUEST_DIR) -> Array[String]:
	var report: Array[String] = []
	var parsed: Array[QuestData] = []
	var dialogue_by_id := {}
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
			dialogue_by_id[quest.id] = result["dialogue"]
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
		var written := _write_dialogue(quest, dialogue_by_id[quest.id])
		if written > 0:
			report.append("%s: %d conversation(s) -> %s" % [quest.id, written, TIMELINE_DIR.path_join(quest.id)])
		var path := out_dir.path_join(quest.id + ".tres")
		quest.take_over_path(path)
		var err := ResourceSaver.save(quest, path)
		report.append("%s -> %s%s" % [quest.id, path, "" if err == OK else " FAILED (%s)" % error_string(err)])
	if parsed.is_empty():
		report.append("No drafts found in %s" % draft_dir)
	return report


## Indentation becomes tabs (Dialogic nests choices by tab; Notion exports
## nested bullets as spaces). Blank lines are dropped.
static func _add_dialogue_line(lines: Dictionary, key: Array, raw_line: String, fenced: bool) -> void:
	if key.is_empty():
		return
	var content := raw_line.strip_edges()
	if content.is_empty():
		return
	if not fenced:
		content = _unescape(content)
	var columns := 0
	for c in raw_line:
		if c == "\t":
			columns += 4
		elif c == " ":
			columns += 1
		else:
			break
	lines[key[0]][key[1]].append("\t".repeat((columns + 2) / 4) + content)


## Checks each conversation, expands the shorthand quest events and returns
## { npc_id: { stage: timeline text } }.
static func _build_dialogue(quest: QuestData, lines: Dictionary, errors: Array[String]) -> Dictionary:
	var out := {}
	for npc_id: String in lines:
		for stage: String in lines[npc_id]:
			var label := "dialogue '%s | %s'" % [npc_id, stage]
			if npc_id.is_empty():
				errors.append("%s has no npc_id" % label)
				continue
			if not QuestLibrary.is_dialogue_stage(quest, stage):
				errors.append("%s: stage must be an objective id or one of %s" % [label, ", ".join(PackedStringArray(QuestData.DIALOGUE_STAGES))])
				continue
			var body: Array[String] = []
			for line: String in lines[npc_id][stage]:
				body.append(_expand_shorthand(line, quest.id))
			if body.is_empty():
				errors.append("%s is empty" % label)
				continue
			var text := "\n".join(PackedStringArray(body))
			if stage == "offer" and not ('[quest id="%s"' % quest.id in text or 'action="start"' in text):
				errors.append("%s never starts the quest: add [start] where the player accepts" % label)
			if stage == "turn_in" and not 'action="complete"' in text:
				text += '\n[quest action="complete" id="%s"]' % quest.id
			(out.get_or_add(npc_id, {}) as Dictionary)[stage] = text + "\n"
	return out


## [start], [complete], [fail], [progress <objective> <n>] and [done <objective>]
## stand for the full Quest event on this quest.
static func _expand_shorthand(line: String, quest_id: String) -> String:
	var indent := line.substr(0, line.length() - line.strip_edges(true, false).length())
	var content := line.strip_edges()
	var regex := RegEx.create_from_string("^\\[(start|complete|fail|progress|done)(?:\\s+(\\w+))?(?:\\s+(\\d+))?\\]$")
	var found := regex.search(content)
	if found == null:
		return line
	match found.get_string(1):
		"start":
			return indent + '[quest id="%s"]' % quest_id
		"complete":
			return indent + '[quest action="complete" id="%s"]' % quest_id
		"fail":
			return indent + '[quest action="fail" id="%s"]' % quest_id
		"progress":
			var amount := found.get_string(3) if found.get_string(3) != "" else "1"
			return indent + '[quest action="progress" id="%s" objective="%s" amount="%s"]' % [quest_id, found.get_string(2), amount]
		"done":
			return indent + '[quest action="objective_done" id="%s" objective="%s"]' % [quest_id, found.get_string(2)]
	return line


## Replaces the quest's generated timelines and points quest.dialogue at them.
static func _write_dialogue(quest: QuestData, dialogue: Dictionary) -> int:
	var folder := TIMELINE_DIR.path_join(quest.id)
	if DirAccess.dir_exists_absolute(folder):
		for old_file in DirAccess.get_files_at(folder):
			if old_file.ends_with(".dtl") or old_file.ends_with(".dtl.uid"):
				DirAccess.remove_absolute(folder.path_join(old_file))
	quest.dialogue = {}
	var written := 0
	for npc_id: String in dialogue:
		for stage: String in dialogue[npc_id]:
			DirAccess.make_dir_recursive_absolute(folder)
			var path := folder.path_join("%s__%s.dtl" % [npc_id.validate_filename(), stage])
			var file := FileAccess.open(path, FileAccess.WRITE)
			if file == null:
				push_error("[QuestImporter] Can't write %s (%s)" % [path, error_string(FileAccess.get_open_error())])
				continue
			file.store_string(dialogue[npc_id][stage])
			file.close()
			(quest.dialogue.get_or_add(npc_id, {}) as Dictionary)[stage] = path
			written += 1
	return written


static func _unescape(value: String) -> String:
	for escaped in ["\\[", "\\]", "\\_", "\\*", "\\-", "\\#", "\\>", "\\!", "\\(", "\\)", "\\{", "\\}"]:
		value = value.replace(escaped, escaped.substr(1))
	return value.replace("**", "")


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
