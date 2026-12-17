# A Letter for Rogsby

id: deliver_to_rogsby
category: side
giver: groff
turn_in:
prerequisites:
start_items: groff_letter
repeatable: no
auto_complete: no
time_limit_hours: 0

## Description

Groff has too many things to do. He asked you to carry a letter to Rogsby the blacksmith in Dale, and promised a handsome reward on your return.

## Objectives

| id | type | description | target | tags | count | requires | optional | hidden | hand_over | consume |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| deliver | talk_to | Deliver Groff's letter to Rogsby the blacksmith | rogsby |  | 1 |  |  |  | groff_letter |  |

## Rewards

| type | id | quantity | display_name |
| --- | --- | --- | --- |
| gold |  | 25 |  |
| item | health_potion | 2 |  |
| flag | quests_done.groff | 1 | Groff's gratitude |

## Dialogue

### groff | offer

```
Groff_Giver_of_Tasks: Blessed be! Sir! I need your help!
- What do you need?
	Groff_Giver_of_Tasks: I simply have too many things to do! If you can find it in your heart, could you deliver this to Rogsby the blacksmith in Dale?
	- Fine.
		[start]
		Groff_Giver_of_Tasks: Bless you! Bless you sir! See me when you return, and I will reward you handsomely!
	- Friend, that is much too far.
		Groff_Giver_of_Tasks: Woe is me! I simply have too much to do!
- I don't have time for this.
```

### groff | active

```
Groff_Giver_of_Tasks: Have you taken my letter to Rogsby yet? He is in Dale!
```

### rogsby | deliver

```
Rogsby: A letter from Groff? About time. Tell that old worrier I have it.
```

### groff | turn_in

```
Groff_Giver_of_Tasks: You delivered it? Bless you, sir! Here, as I promised.
```

### groff | completed

```
Groff_Giver_of_Tasks: My saviour! Rogsby has already sent word back. Bless you again!
```

## Notes

Once imported, these conversations take over from Groff's and Rogsby's own timelines (demo_quest.dtl, rogsby.dtl) whenever one of these stages applies.
