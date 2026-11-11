@tool
class_name TwitchEventsubDefinitionParser
extends Twitcher

## Builds the flat list of subscription types (name, version, required scopes, condition fields)
## TwitchEventsubDefinition is generated from.
##
## Everything but the scopes comes from the twitch-eventsub-swagger json api_parser already
## loaded: every subscription type has a [code]<Name>Condition[/code] schema there, marked with
## [code]x-subscription-type[/code], [code]x-subscription-version[/code] and
## [code]x-docs-url[/code], whose properties are the condition fields. The required scopes are only
## in the prose of the per-category reference pages, so those are fetched as Markdown (the docs
## serve every page with a [code].md[/code] suffix too) and read from each type's Authorization
## section.

const SUBSCRIPTION_TYPE_KEY: String = "x-subscription-type"
const SUBSCRIPTION_VERSION_KEY: String = "x-subscription-version"
const DOCS_URL_KEY: String = "x-docs-url"
const CONDITION_SUFFIX: String = "Condition"

## Already-loaded twitch-eventsub-swagger, read through its raw
## [member TwitchAPIParser.definition].
@export var api_parser: TwitchAPIParser

var definitions: Array[TwitchEventsubDefinitionInfo] = []

var _client: BufferedHTTPClient = BufferedHTTPClient.new()

# Scopes are always bold in the Authorization prose, e.g. **moderator:read:shield_mode**.
var _scope_regex: RegEx = RegEx.create_from_string("\\*\\*([a-z_]+(?::[a-z_]+){1,2})\\*\\*")
var _h2_regex: RegEx = RegEx.create_from_string("(?m)^## ")
var _h3_regex: RegEx = RegEx.create_from_string("(?m)^### ")
var _authorization_regex: RegEx = RegEx.create_from_string("(?m)^### Authorization\\s*$")


func parse_subscription_types() -> void:
	definitions = parse_definitions(api_parser.definition)

	var pages: Dictionary[String, String] = {}
	for info: TwitchEventsubDefinitionInfo in definitions:
		if not info.documentation_link.contains("#"):
			push_warning("%s has no %s, can't look up its scopes" % [info.value, DOCS_URL_KEY])
			continue
		var page_url: String = info.documentation_link.get_slice("#", 0)
		if not pages.has(page_url):
			pages[page_url] = await _fetch_markdown(page_url + ".md")
		if pages[page_url].is_empty():
			# Generating without the scopes would silently strip them from every definition on
			# that page; an empty list makes the generator keep the checked-in file instead.
			push_error("No scopes without %s.md, not regenerating the definitions." % page_url)
			definitions.clear()
			return
		var anchor: String = info.documentation_link.get_slice("#", 1)
		info.scopes = parse_scopes(pages[page_url], anchor)

	print("%s subscription type definitions parsed" % definitions.size())


## One definition per condition schema marked with x-subscription-type, in swagger order.
func parse_definitions(swagger: Dictionary) -> Array[TwitchEventsubDefinitionInfo]:
	var result: Array[TwitchEventsubDefinitionInfo] = []
	var schemas: Dictionary = swagger.get("components", {}).get("schemas", {})
	for schema_name: String in schemas:
		var schema: Dictionary = schemas[schema_name]
		if not schema.has(SUBSCRIPTION_TYPE_KEY) or not schema_name.ends_with(CONDITION_SUFFIX):
			continue

		var info: TwitchEventsubDefinitionInfo = TwitchEventsubDefinitionInfo.new()
		info.value = schema[SUBSCRIPTION_TYPE_KEY]
		info.version = schema.get(SUBSCRIPTION_VERSION_KEY, "1")
		info.documentation_link = schema.get(DOCS_URL_KEY, "")
		info.condition_component = schema_name
		for field_name: String in schema.get("properties", {}):
			info.conditions.append(field_name)
		result.append(info)

	for info: TwitchEventsubDefinitionInfo in result:
		info.enum_name = _to_enum_name(info.value) + _version_suffix(info, result)
	return result


## Scopes named in the Authorization section of the reference page section [param anchor], in
## the order they first show up there. Empty when the section says no authorization is required.
func parse_scopes(markdown: String, anchor: String) -> Array[String]:
	var section: String = _section(markdown, anchor)
	var scopes: Array[String] = []
	var authorization: RegExMatch = _authorization_regex.search(section)
	if authorization == null:
		push_warning("No Authorization section for '%s'" % anchor)
		return scopes

	var next_heading: RegExMatch = _h3_regex.search(section, authorization.get_end())
	var end: int = next_heading.get_start() if next_heading else section.length()
	var text: String = section.substr(authorization.get_end(), end - authorization.get_end())
	for scope_match: RegExMatch in _scope_regex.search_all(text):
		var scope: String = scope_match.get_string(1)
		if not scopes.has(scope):
			scopes.append(scope)
	return scopes


## The "## Title {#anchor}" section of a reference page, up to the next "## " heading.
func _section(markdown: String, anchor: String) -> String:
	var marker: String = "{#%s}" % anchor
	var heading_end: int = markdown.find(marker)
	if heading_end == -1:
		push_warning("No section '%s' in the reference page" % anchor)
		return ""
	heading_end += marker.length()
	var next_heading: RegExMatch = _h2_regex.search(markdown, heading_end)
	var end: int = next_heading.get_start() if next_heading else markdown.length()
	return markdown.substr(heading_end, end - heading_end)


## Later versions of a type that also exists at a lower version get a "V<n>" suffix
## (CHANNEL_MODERATE_V2). A type that only exists at version 2 keeps its plain name
## (CHANNEL_FOLLOW), and so do non-numeric versions like "beta".
func _version_suffix(
		info: TwitchEventsubDefinitionInfo,
		all: Array[TwitchEventsubDefinitionInfo]) -> String:
	if not info.version.is_valid_int():
		return ""
	for other: TwitchEventsubDefinitionInfo in all:
		if other.value != info.value or not other.version.is_valid_int():
			continue
		if other.version.to_int() < info.version.to_int():
			return "V" + info.version
	return ""


func _to_enum_name(dotted_value: String) -> String:
	var result: String = ""
	for word: String in dotted_value.replace(".", "_").split("_"):
		if word.is_empty():
			continue
		result += word.substr(0, 1).to_upper() + word.substr(1)
	return result


func _fetch_markdown(url: String) -> String:
	if _client.get_parent() == null:
		add_child(_client)
	_client.max_error_count = 3
	var request: BufferedHTTPClient.RequestData = _client.request(
			url, HTTPClient.METHOD_GET, {}, "")
	var response: BufferedHTTPClient.ResponseData = await _client.wait_for_request(request)

	if response.error:
		push_error("Could not fetch %s" % url)
		return ""
	return response.response_data.get_string_from_utf8()
