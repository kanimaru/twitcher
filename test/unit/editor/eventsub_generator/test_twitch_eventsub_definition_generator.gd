## Tests for [TwitchEventsubDefinitionGenerator].
##
## Only the parts that don't need the parsed Twitch documentation are covered
## here, the generated code itself is pinned by the golden files in
## [code]test/generator/[/code].
extends TwitcherTest


func _make_generator() -> TwitchEventsubDefinitionGenerator:
	return autofree(TwitchEventsubDefinitionGenerator.new())


## The checked-in definitions are generated, a hand edit to their header that
## the generator doesn't know about would be reverted by the next run.
func test_the_header_matches_the_checked_in_definitions() -> void:
	var checked_in: String = FileAccess.get_file_as_string(
			TwitchEventsubDefinitionGenerator.OUTPUT_PATH)

	assert_true(checked_in.begins_with(_make_generator()._header_code()),
			"twitch_eventsub_definition.gd has to start with the generated header")


func test_generated_definitions_are_reference_counted() -> void:
	assert_string_contains(_make_generator()._header_code(), "\nextends RefCounted\n")


## The response script is the one TwitchEventsubGenerator groups the condition schema into.
func test_the_response_script_follows_the_condition_schema() -> void:
	var generator: TwitchEventsubDefinitionGenerator = _make_generator()

	assert_eq(generator._script_class_name("ShieldModeBeginCondition"), "TwitchESShieldModeBegin")
	assert_eq(generator._resolve_script_name("ShieldModeBeginCondition"), "shield_mode_begin")
	assert_eq(generator._script_class_name("ChannelModerateV2Condition"),
			"TwitchESChannelModerate", "every version of a type shares one script")
	assert_eq(generator._resolve_script_name("ChannelPointsCustomRewardAddCondition"),
			"channel_points_custom_reward_add")


## Every checked-in definition points at a script with an Event class to parse payloads with.
func test_every_checked_in_definition_has_an_event_class() -> void:
	for definition: TwitchEventsubDefinition in TwitchEventsubDefinition.ALL.values():
		assert_not_null(definition.get_event_class(), "%s has no Event class" % definition.value)
