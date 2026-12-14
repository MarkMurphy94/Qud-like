@tool
extends Resource
class_name QuestObjective

## One step of a QuestData. A definition only — progress lives in QuestManager.

enum Type { KILL, COLLECT, TALK_TO, REACH, PERSUADE, CUSTOM }

@export var id: String = ""
@export_multiline var description: String = ""
@export var type: Type = Type.CUSTOM

## KILL / TALK_TO: an NPC `npc_id`. REACH: a Place `place_id`. COLLECT: an item id.
@export var target_id: String = ""
## Matches when the target carries every one of these tags, e.g. ["role.bandit"]
## for "kill bandits" or ["kind.quest"] for COLLECT. Used when target_id is empty.
@export var target_tags: Array[String] = []

@export var required_count: int = 1
@export var optional: bool = false
## Not shown in the log or tracker until its `requires` are done.
@export var hidden: bool = false
## Objective ids of the same quest that must be done before this one can progress.
@export var requires: Array[String] = []
## COLLECT only: take the items when the quest completes.
@export var consume_on_complete: bool = false
## KILL / TALK_TO: an item id the player must carry, taken when this objective
## progresses — a delivery. Without it in the pack the objective doesn't count.
@export var hand_over_item: String = ""
