extends TwitcherTest
## Unit tests for the export plugin that packs the login flow's pages.

const TwitchExportPlugin = preload("res://addons/twitcher/editor/twitch_export_plugin.gd")


func test_packs_every_asset_the_login_flow_reads() -> void:
	var source: String = FileAccess.get_file_as_string("res://addons/twitcher/lib/oOuch/oauth.gd")
	var regex: RegEx = RegEx.create_from_string("res://addons/twitcher/assets/[\\w.\\-]+\\.html")
	var matches: Array[RegExMatch] = regex.search_all(source)

	assert_gt(matches.size(), 0, "the login flow reads its pages")
	for found: RegExMatch in matches:
		assert_has(TwitchExportPlugin.RUNTIME_FILES, found.get_string(), "packed into exports")


func test_every_packed_file_exists() -> void:
	for file: String in TwitchExportPlugin.RUNTIME_FILES:
		assert_true(FileAccess.file_exists(file), file)
