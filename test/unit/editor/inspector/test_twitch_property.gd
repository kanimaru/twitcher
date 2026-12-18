extends TwitcherTest
## Unit tests for [TwitchProperty].

const KEY: String = "twitcher/gut/property_probe"


func after_each() -> void:
	if ProjectSettings.has_setting(KEY):
		ProjectSettings.clear(KEY)
	super()


func test_registers_a_missing_setting() -> void:
	var property: TwitchProperty = TwitchProperty.new(KEY, "off").as_select(["off", "on"])

	assert_true(ProjectSettings.has_setting(KEY))
	assert_eq(property.get_val(), "off")
