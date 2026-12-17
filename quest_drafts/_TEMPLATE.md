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

## Dialogue

### npc_id | offer

```
Speaker_Character: What the giver says when the player can take the quest.
- I'll do it.
	[start]
	Speaker_Character: Thank you!
- Not now.
	Speaker_Character: Another time, then.
```

### npc_id | active

```
Speaker_Character: How goes it?
```

### target_npc_id | first_step

```
Target_Character: What this NPC says while the objective first_step is in play.
```

### npc_id | turn_in

```
Speaker_Character: You did it! Here is your reward.
```

### npc_id | completed

```
Speaker_Character: Thank you again, friend.
```

## Notes

Anything in a section other than Description, Objectives, Rewards and Dialogue is ignored by the importer. Use it for plot notes and open questions.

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

Dialogue. One block per conversation, headed with a level 3 heading in the form npc_id | stage. Delete the blocks you don't need.
- npc_id. Who says it. Several blocks can share an NPC.
- stage. When it plays.
  - offer. The quest can be started. It must contain [start] where the player accepts.
  - active. The quest is in progress.
  - An objective id. That objective is in play: its requires are done. Use it for what a target says, such as the delivery, the persuasion or the threat before a fight.
  - turn_in. Every required objective is done. If you leave out [complete], the importer adds it at the end, which pays the rewards.
  - completed and failed. After the quest ends.
- When several stages fit, the NPC plays the most urgent: turn_in, then an unfinished objective, then a finished one, then active, offer, failed, completed. With no quest conversation that fits, the NPC uses their normal dialogue.
- The body is Dialogic timeline text. Write it inside a code block, which keeps the indentation exact. A line reads Character: text, where Character is the name of a Dialogic character. A line starting with - is a player choice, and the lines under it, indented with a tab or 4 spaces, are what follows that choice. [end_timeline] ends the conversation. Conditions such as if QuestManager.objective_done("quest_id", "objective_id"): also work.
- Shorthands for this quest. [start], [complete] and [fail]. [progress objective_id] or [progress objective_id 2] to count an objective. [done objective_id] to mark one done. Use these for persuade and custom objectives.

Reward columns.
- type. One of item, gold, flag, custom.
- id. The item id for item. The Dialogic variable path for flag, such as quests_done.groff, which gets set to true. Leave it blank for gold.
- quantity. Number of items or gold, 1 by default.
- display_name. Optional text shown in the quest log.
