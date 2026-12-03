extends TwitcherTest
## Unit tests for [TwitchProperty].

const KEY: String = "twitcher/gut/property_probe"


func after_each() -> void:
	if ProjectSettings.has_setting(KEY):
		ProjectSettings.clear(KEY)
	super()


func test_registers_a_missing_setting_on_the_main_thread() -> void:
	var property: TwitchProperty = TwitchProperty.new(KEY, "off").as_select(["off", "on"])

	assert_true(ProjectSettings.has_setting(KEY))
	assert_eq(property.get_val(), "off")


func test_leaves_the_settings_alone_on_a_worker_thread() -> void:
	var thread: Thread = Thread.new()
	thread.start(_read_property)

	assert_eq(thread.wait_to_finish(), "off")
	assert_false(ProjectSettings.has_setting(KEY))


func test_reads_an_existing_setting_on_a_worker_thread() -> void:
	ProjectSettings.set_setting(KEY, "on")
	var thread: Thread = Thread.new()
	thread.start(_read_property)

	assert_eq(thread.wait_to_finish(), "on")


func _read_property() -> Variant:
	return TwitchProperty.new(KEY, "off").as_select(["off", "on"]).basic().get_val()
