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


func test_registers_a_setting_from_a_worker_thread_on_the_main_thread() -> void:
	var thread: Thread = Thread.new()
	thread.start(_read_property)

	assert_eq(thread.wait_to_finish(), "off")
	assert_false(ProjectSettings.has_setting(KEY), "not from the worker thread itself")
	await wait_process_frames(2)
	assert_true(ProjectSettings.has_setting(KEY), "registered on the main thread")
	assert_eq(ProjectSettings.get_setting(KEY), "off")
	assert_true(_info_of(KEY).get("hint_string") == "off,on", "with its type")


func test_reads_an_existing_setting_on_a_worker_thread() -> void:
	ProjectSettings.set_setting(KEY, "on")
	var thread: Thread = Thread.new()
	thread.start(_read_property)

	assert_eq(thread.wait_to_finish(), "on")
	await wait_process_frames(2)


func _read_property() -> Variant:
	return TwitchProperty.new(KEY, "off").as_select(["off", "on"]).basic().get_val()


func _info_of(key: String) -> Dictionary:
	for info: Dictionary in ProjectSettings.get_property_list():
		if info.name == key:
			return info
	return {}
