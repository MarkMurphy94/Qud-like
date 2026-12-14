extends CanvasLayer

## HUD panel for QuestManager.tracked_quest_id: title plus its visible
## objectives. Hidden while nothing is tracked.

const C_TITLE := Color(0.95, 0.80, 0.40)
const C_OPEN := Color(0.80, 0.80, 0.85)
const C_DONE := Color(0.50, 0.70, 0.50)

@onready var panel: PanelContainer = $Panel
@onready var lines: VBoxContainer = $Panel/MarginContainer/Lines


func _ready() -> void:
	QuestManager.quests_changed.connect(refresh)
	refresh()


func refresh() -> void:
	for child in lines.get_children():
		lines.remove_child(child)
		child.queue_free()
	var quest_id := QuestManager.tracked_quest_id
	var quest := QuestManager.get_quest(quest_id)
	if quest == null or not QuestManager.is_active(quest_id):
		panel.visible = false
		return
	panel.visible = true
	_add_line(quest.title, C_TITLE)
	for line in QuestTextUtil.objective_lines(quest):
		_add_line(line["text"], C_DONE if line["done"] else C_OPEN)


func _add_line(text: String, colour: Color) -> void:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", 11)
	label.add_theme_color_override("font_color", colour)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = 264
	lines.add_child(label)
