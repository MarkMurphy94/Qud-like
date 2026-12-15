@tool
extends EditorScript

## Imports quest drafts written in Notion into QuestData resources.
##
## HOW TO RUN
##   1. Export the Notion quest pages as Markdown (or copy a page as Markdown)
##      into res://quest_drafts/, one .md per quest. See _TEMPLATE.md there.
##   2. Open this file in the Godot script editor and File > Run (Ctrl+Shift+X).
##   3. Read the report in the Output panel. Each draft becomes
##      res://resources/quests/<id>.tres, replacing any quest with that id.
##
## Re-running is safe: the .tres is rebuilt from the draft every time, so keep
## editing in Notion rather than in the inspector, or the next import overwrites it.


func _run() -> void:
	print("[ImportQuests] Importing from %s" % QuestImporter.DRAFT_DIR)
	for line in QuestImporter.import_folder():
		print("  " + line)
	EditorInterface.get_resource_filesystem().scan()
