## Tests for the badge to permission mapping of [TwitchCommandBase].
extends TwitcherTest


func _message_with_badges(set_ids: Array[String]) -> TwitchChatMessage:
	var message: TwitchChatMessage = TwitchChatMessage.new()
	for set_id: String in set_ids:
		message.badges.append(TwitchChatMessage.Badge.from_json({"set_id": set_id}))
	return message


func _flags(set_ids: Array[String]) -> int:
	var command: TwitchCommand = autofree(TwitchCommand.new())
	return command._get_perm_flag_from_tags(_message_with_badges(set_ids))


func test_lead_moderator_counts_as_lead_moderator_and_moderator() -> void:
	var flags: int = _flags(["lead_moderator"])

	assert_eq(flags, TwitchCommand.PermissionFlag.LEAD_MOD | TwitchCommand.PermissionFlag.MOD)


func test_lead_moderator_passes_a_moderator_gated_command() -> void:
	var command: TwitchCommand = autofree(TwitchCommand.new())
	command.permission_level = TwitchCommand.PermissionFlag.MOD | TwitchCommand.PermissionFlag.STREAMER

	assert_true(command._has_permission("lead", _message_with_badges(["lead_moderator"])))


func test_a_moderator_does_not_pass_a_lead_moderator_gated_command() -> void:
	var command: TwitchCommand = autofree(TwitchCommand.new())
	command.permission_level = TwitchCommand.PermissionFlag.LEAD_MOD

	assert_false(command._has_permission("mod", _message_with_badges(["moderator"])))


func test_both_moderator_badges_do_not_add_up_twice() -> void:
	var flags: int = _flags(["moderator", "lead_moderator"])

	assert_eq(flags, TwitchCommand.PermissionFlag.LEAD_MOD | TwitchCommand.PermissionFlag.MOD)
