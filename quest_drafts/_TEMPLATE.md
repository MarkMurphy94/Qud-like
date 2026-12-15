# Quest Title

id: quest_id_in_snake_case
category: side
giver: npc_id_of_quest_giver
turn_in:
prerequisites:
start_items:
repeatable: no
auto_complete: no
time_limit_hours: 0

## Description

What the player reads in the quest log. Write it in the giver's world: who asked, what they want, why it matters.

## Objectives

| id | type | description | target | tags | count | requires | optional | hidden | hand_over | consume |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| first_step | talk_to | Speak to someone | npc_id |  | 1 |  |  |  |  |  |

## Rewards

| type | id | quantity | display_name |
| --- | --- | --- | --- |
| gold |  | 10 |  |

## Notes

Anything in a section other than Description, Objectives and Rewards is ignored by the importer. Use it for dialogue drafts, plot notes and open questions.

## How to fill this in

Header lines. Everything above the first section heading is read as key and value.
- id. Unique, lowercase, underscores. Becomes resources/quests/<id>.tres and is what timelines use, as in [quest id="..."].
- category. Free text, such as main or side.
- giver. The npc_id of the NPC who offers the quest. Their marker shows the quest is available.
- turn_in. The npc_id to return to. Leave it blank to return to the giver.
- prerequisites. Quest ids that must be completed first, separated by commas.
- start_items. Item ids handed to the player on accepting, separated by commas.
- repeatable and auto_complete. yes or no. Auto complete finishes the quest the moment every required objective is done. Leave it at no when the giver's timeline should hand out the reward.
- time_limit_hours. Game hours before the quest fails. 0 means no limit.

Objective columns. One row per objective. Blank cells take the default.
- type. One of kill, collect, talk_to, reach, persuade, custom.
- target. An npc_id for kill, talk_to and persuade, a place_id for reach, an item id for collect. Leave it blank and use tags to match by kind instead.
- tags. Every tag must match, separated by commas. NPC tags look like role.bandit, faction.<id>, type.soldier, variant.<v>, npc.<id> and entry.<encounter>. Place tags look like place.ruins and biome.temperate. Item tags look like kind.quest.
- count. How many, 1 by default.
- requires. Objective ids in this quest that must be done first.
- optional and hidden. yes to mark it. Hidden objectives appear once their requires are done.
- hand_over. An item id the player must carry, taken when this objective counts. This makes a delivery.
- consume. For collect objectives, yes takes the items when the quest completes.

Reward columns.
- type. One of item, gold, flag, custom.
- id. The item id for item. The Dialogic variable path for flag, such as quests_done.groff, which gets set to true. Leave it blank for gold.
- quantity. Number of items or gold, 1 by default.
- display_name. Optional text shown in the quest log.
