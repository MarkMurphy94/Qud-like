@tool
extends Resource
class_name QuestReward

## ITEM: `reward_id` is an ItemDatabase id. GOLD: `quantity` coins.
## FLAG: sets the Dialogic variable `reward_id` (e.g. "quests_done.groff") to true.
## CUSTOM: QuestManager emits `reward_custom` for game code to handle.
enum Type { ITEM, GOLD, FLAG, CUSTOM }

@export var type: Type = Type.ITEM
@export var reward_id: String = ""
@export var quantity: int = 1
## Shown in the quest log; falls back to the item's name or "<n> gold".
@export var display_name: String = ""
