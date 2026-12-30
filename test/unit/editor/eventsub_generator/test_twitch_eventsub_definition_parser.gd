## Tests for [TwitchEventsubDefinitionParser].
##
## Covers the pure parts: reading the subscription types out of the swagger and the scopes out
## of a reference page. Fetching the pages is left to the editor's generate button.
extends TwitcherTest

const REFERENCE_PAGE: String = """# Channel Moderation

## Channel Moderate {#channel-moderate}

### Authorization

Requires one of the following:

- A user access token that includes all of the following:
  - **moderator:read:blocked_terms** or **moderator:manage:blocked_terms**
- An app access token.
  - The **moderator:read:blocked_terms** scope for the user.

### Subscription Request Body

- `type` — String, **Required**. Not a scope: **broadcaster:read:fake**

## Channel Moderate V2 {#channel-moderate-v2}

### Authorization

Requires a user access token that includes the **moderator:read:warnings** scope.

## User Update {#user-update}

### Authorization

No authorization required.

### Subscription Request Body
"""


func _make_parser() -> TwitchEventsubDefinitionParser:
	return autofree(TwitchEventsubDefinitionParser.new())


func _condition_schema(type: String, version: String, fields: Array[String]) -> Dictionary:
	var properties: Dictionary = {}
	for field: String in fields:
		properties[field] = {"type": "string"}
	return {
		"type": "object",
		"x-subscription-type": type,
		"x-subscription-version": version,
		"x-docs-url": "https://dev.twitch.tv/docs/eventsub/reference/channel#%s" % type,
		"properties": properties,
	}


func _swagger() -> Dictionary:
	return {"components": {"schemas": {
		"ChannelModerateCondition": _condition_schema("channel.moderate", "1",
				["broadcaster_user_id", "moderator_user_id"]),
		"ChannelModerateEvent": {"type": "object", "x-subscription-type": "channel.moderate",
				"properties": {}},
		"ChannelModerateV2Condition": _condition_schema("channel.moderate", "2",
				["broadcaster_user_id", "moderator_user_id"]),
		"ChannelFollowCondition": _condition_schema("channel.follow", "2",
				["broadcaster_user_id", "moderator_user_id"]),
		"ChannelGuestStarSessionBeginCondition": _condition_schema(
				"channel.guest_star_session.begin", "beta", ["broadcaster_user_id"]),
		"Message": {"type": "object", "properties": {"text": {"type": "string"}}},
	}}}


func _by_value_and_version(definitions: Array[TwitchEventsubDefinitionInfo]
		) -> Dictionary[String, TwitchEventsubDefinitionInfo]:
	var result: Dictionary[String, TwitchEventsubDefinitionInfo] = {}
	for info: TwitchEventsubDefinitionInfo in definitions:
		result["%s@%s" % [info.value, info.version]] = info
	return result


func test_one_definition_per_marked_condition_schema() -> void:
	var definitions: Array[TwitchEventsubDefinitionInfo] = _make_parser().parse_definitions(
			_swagger())

	assert_eq(definitions.size(), 4, "events and unmarked schemas aren't subscription types")


func test_conditions_are_the_condition_schema_properties() -> void:
	var definitions: Dictionary[String, TwitchEventsubDefinitionInfo] = _by_value_and_version(
			_make_parser().parse_definitions(_swagger()))

	assert_eq(definitions["channel.moderate@1"].conditions,
			["broadcaster_user_id", "moderator_user_id"] as Array[String])
	assert_eq(definitions["channel.moderate@1"].condition_component, "ChannelModerateCondition")
	assert_eq(definitions["channel.moderate@1"].documentation_link,
			"https://dev.twitch.tv/docs/eventsub/reference/channel#channel.moderate")


func test_only_a_later_version_of_a_type_gets_a_version_suffix() -> void:
	var definitions: Dictionary[String, TwitchEventsubDefinitionInfo] = _by_value_and_version(
			_make_parser().parse_definitions(_swagger()))

	assert_eq(definitions["channel.moderate@1"].enum_name, "ChannelModerate")
	assert_eq(definitions["channel.moderate@2"].enum_name, "ChannelModerateV2")
	assert_eq(definitions["channel.follow@2"].enum_name, "ChannelFollow",
			"a type that only exists at version 2 keeps its plain name")
	assert_eq(definitions["channel.guest_star_session.begin@beta"].enum_name,
			"ChannelGuestStarSessionBegin")


func test_scopes_come_from_the_authorization_section_only() -> void:
	var scopes: Array[String] = _make_parser().parse_scopes(REFERENCE_PAGE, "channel-moderate")

	var expected: Array[String] = [
		"moderator:read:blocked_terms",
		"moderator:manage:blocked_terms",
	]
	assert_eq(scopes, expected,
			"each scope once, nothing from the request body after the Authorization section")


func test_scopes_stay_within_their_own_type_section() -> void:
	var scopes: Array[String] = _make_parser().parse_scopes(REFERENCE_PAGE, "channel-moderate-v2")

	assert_eq(scopes, ["moderator:read:warnings"] as Array[String])


func test_no_scopes_when_no_authorization_is_required() -> void:
	assert_eq(_make_parser().parse_scopes(REFERENCE_PAGE, "user-update"), [] as Array[String])


func test_an_unknown_section_has_no_scopes() -> void:
	assert_eq(_make_parser().parse_scopes(REFERENCE_PAGE, "channel-ban"), [] as Array[String])
