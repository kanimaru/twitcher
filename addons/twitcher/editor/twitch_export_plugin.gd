@tool
extends EditorExportPlugin

## Packs the pages the login flow serves at runtime. They are no Godot resources, so an export
## leaves them out unless the project's non-resource filter names them.

const RUNTIME_FILES: Array[String] = [
	"res://addons/twitcher/assets/page_authorization.html",
	"res://addons/twitcher/assets/page_success.html",
	"res://addons/twitcher/assets/page_error.html",
]


func _get_name() -> String:
	return "Twitcher"


func _export_begin(features: PackedStringArray, is_debug: bool, path: String, flags: int) -> void:
	for file: String in RUNTIME_FILES:
		var data: PackedByteArray = FileAccess.get_file_as_bytes(file)
		if data.is_empty():
			push_error("Twitcher: '%s' is missing, the exported login page will be empty." % file)
			continue
		add_file(file, data, false)
