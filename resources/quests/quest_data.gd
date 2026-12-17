@tool
extends Resource
class_name QuestData

## A quest definition, loaded from resources/quests/**/*.tres by QuestLibrary.
## Never mutated at runtime — QuestManager keeps all progress.

enum State { INACTIVE, ACTIVE, UNKNOWN, KNOWN, COMPLETED, FAILED, UNAVAILABLE }

@export var id: String = ""
@export var title: String = ""
@export_multiline var description: String = ""
@export var category: String = "side"

## `npc_id` of the NPC who hands the quest out.
@export var giver_id: String = ""
## `npc_id` of the NPC to return to; empty means the giver.
@export var turn_in_id: String = ""

## Quest ids that must be COMPLETED before this one can start.
@export var prerequisites: Array[String] = []
@export var objectives: Array[QuestObjective] = []
@export var rewards: Array[QuestReward] = []
## ItemDatabase ids handed to the player when the quest starts.
@export var start_items: Array[String] = []

@export var repeatable: bool = false
## Complete as soon as every required objective is done, without a timeline
## calling QuestManager.complete().
@export var auto_complete: bool = false
## Fails this many game hours after starting; 0 = no limit.
@export var time_limit_hours: int = 0

## Conversations written with the quest: npc_id -> { stage -> Dialogic timeline
## path }. A stage is one of DIALOGUE_STAGES or an objective id. Written by
## QuestImporter; QuestManager.dialogue_for() picks which one an NPC plays.
@export var dialogue: Dictionary = {}

## Quest-wide stages, most urgent first. Objective stages rank between
## "turn_in" and "active".
const DIALOGUE_STAGES: Array[String] = ["turn_in", "active", "offer", "failed", "completed"]


func get_objective(objective_id: String) -> QuestObjective:
	for objective in objectives:
		if objective.id == objective_id:
			return objective
	return null


func turn_in_npc() -> String:
	return turn_in_id if turn_in_id != "" else giver_id
