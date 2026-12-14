extends CanvasLayer

## Quest log (J). Pauses the tree while open, like the inventory screen.

signal quest_log_closed

const TAB_STATES := [QuestData.State.ACTIVE, QuestData.State.COMPLETED, QuestData.State.FAILED]

@onready var tabs: TabBar = $Panel/Margin/VBox/Tabs
@onready var quest_list: ItemList = $Panel/Margin/VBox/Body/QuestList
@onready var details: RichTextLabel = $Panel/Margin/VBox/Body/Details
@onready var track_button: Button = $Panel/Margin/VBox/Buttons/TrackButton
@onready var close_button: Button = $Panel/Margin/VBox/Buttons/CloseButton

var _shown_ids: Array[String] = []


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	visible = false
	tabs.tab_changed.connect(func(_i): _rebuild_list())
	quest_list.item_selected.connect(func(_i): _show_selected())
	track_button.pressed.connect(_on_track_pressed)
	close_button.pressed.connect(close_log)
	QuestManager.quests_changed.connect(_on_quests_changed)


func _input(event: InputEvent) -> void:
	if not visible:
		return
	if event.is_action_pressed("ui_quest_log") or event.is_action_pressed("ui_cancel"):
		close_log()
		get_viewport().set_input_as_handled()


func open_log() -> void:
	visible = true
	get_tree().paused = true
	_rebuild_list()


func close_log() -> void:
	visible = false
	get_tree().paused = false
	quest_log_closed.emit()


func _rebuild_list() -> void:
	var selected_id := _selected_id()
	quest_list.clear()
	_shown_ids = QuestManager.quests_in_state(TAB_STATES[tabs.current_tab])
	for quest_id in _shown_ids:
		var title := QuestManager.get_quest(quest_id).title
		if quest_id == QuestManager.tracked_quest_id:
			title = "> " + title
		quest_list.add_item(title)
	if _shown_ids.is_empty():
		details.text = "[i]No quests here.[/i]"
		track_button.disabled = true
		return
	var index := maxi(0, _shown_ids.find(selected_id))
	quest_list.select(index)
	_show_selected()


func _show_selected() -> void:
	var quest_id := _selected_id()
	var quest := QuestManager.get_quest(quest_id)
	if quest == null:
		return
	track_button.disabled = not QuestManager.is_active(quest_id) or quest_id == QuestManager.tracked_quest_id
	var text := "[b]%s[/b]\n" % quest.title
	if quest.giver_id != "":
		text += "[color=#999]From %s[/color]\n" % QuestTextUtil.npc_label(quest.giver_id)
	text += "\n%s\n\n[b]Objectives[/b]\n" % quest.description
	for line in QuestTextUtil.objective_lines(quest):
		text += ("[color=#7a7]%s[/color]\n" if line["done"] else "%s\n") % line["text"]
	var rewards := QuestTextUtil.reward_lines(quest)
	if not rewards.is_empty():
		text += "\n[b]Rewards[/b]\n" + "\n".join(PackedStringArray(rewards))
	details.text = text


func _on_quests_changed() -> void:
	if visible:
		_rebuild_list()


func _selected_id() -> String:
	var selected := quest_list.get_selected_items()
	if selected.is_empty() or selected[0] >= _shown_ids.size():
		return ""
	return _shown_ids[selected[0]]


func _on_track_pressed() -> void:
	var quest_id := _selected_id()
	if quest_id != "":
		QuestManager.track(quest_id)
