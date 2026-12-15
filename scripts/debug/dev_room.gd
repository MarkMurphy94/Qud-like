extends RefCounted
class_name DevRoom

## The Dev Room: a debug map with a row of chests per item category holding
## every item ItemDatabase loaded. Reached with `devroom` on the F3 console or
## the main menu's Dev Room button. Its chests refill on every entry and
## nothing about it is saved.

const PLACE_ID := "dev_room"
## Loot tables of the form "dev.<category>.<chest>" are filled from here
## instead of from a spawn table.
const LOOT_PREFIX := "dev."
## Matches ItemContainer.max_slots.
const CHEST_SLOTS := 12

## [label, ItemDatabase dictionary]. "Other" catches anything none of these hold.
const CATEGORIES := [
	["Weapons", "weapon_templates"],
	["Armor", "armor_templates"],
	["Consumables", "consumable_templates"],
	["Books", "book_templates"],
	["Materials", "material_templates"],
	["Unique", "unique_items"],
	["Other", ""],
]


static func category_label(category: int) -> String:
	return String(CATEGORIES[category][0])


static func item_ids(category: int) -> Array[String]:
	var ids: Array[String] = []
	var source: String = CATEGORIES[category][1]
	if source.is_empty():
		var listed: Dictionary = {}
		for entry in CATEGORIES:
			if not String(entry[1]).is_empty():
				listed.merge(ItemDatabase.get(entry[1]))
		for id in ItemDatabase.all_items:
			if not listed.has(id):
				ids.append(String(id))
	else:
		for id in ItemDatabase.get(source):
			ids.append(String(id))
	ids.sort()
	return ids


static func chests_for(category: int) -> int:
	return ceili(item_ids(category).size() / float(CHEST_SLOTS))


static func loot_table(category: int, chest: int) -> String:
	return "%s%d.%d" % [LOOT_PREFIX, category, chest]


## Fill `container` from a "dev.<category>.<chest>" loot table.
static func fill(container: ItemContainer, table: String) -> void:
	var parts := table.trim_prefix(LOOT_PREFIX).split(".")
	if parts.size() != 2:
		push_warning("[DevRoom] Bad loot table '%s'" % table)
		return
	var ids := item_ids(int(parts[0]))
	var start := int(parts[1]) * CHEST_SLOTS
	for i in range(start, mini(start + CHEST_SLOTS, ids.size())):
		var item := ItemDatabase.get_item(ids[i])
		if item:
			container.add_item(item, item.max_stack if item.stackable else 1)
