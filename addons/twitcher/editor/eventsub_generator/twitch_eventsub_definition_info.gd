@tool
extends RefCounted

## Holds one subscription type from the twitch-eventsub-swagger and its reference page -
## everything TwitchEventsubDefinition needs a static var for.
class_name TwitchEventsubDefinitionInfo

var enum_name: String
var value: String
var version: String
var conditions: Array[String] = []
var scopes: Array[String] = []
var documentation_link: String
## The swagger schema holding this type's condition, e.g. "ShieldModeBeginCondition". The
## generated_eventsub script carrying the type is named after it.
var condition_component: String
## The generated_eventsub script this definition's response is loaded from, e.g. "channel_ad_break_begin".
## Filled in by TwitchEventsubDefinitionGenerator, not the parser.
var script_name: String
