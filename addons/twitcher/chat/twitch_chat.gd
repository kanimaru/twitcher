@icon("../assets/chat-icon.svg")
@tool
extends Twitcher

## Grants access to read and write to a chat
class_name TwitchChat

static var _log: TwitchLogger = TwitchLogger.new(&"TwitchChat")

static var instance: TwitchChat

@export var broadcaster_user: TwitchUser:
	set(val):
		broadcaster_user = val
		update_configuration_warnings()
## Can be null. Then the owner of the access token will be used to send message aka the current user.
@export var sender_user: TwitchUser
## Media loader it uses for emotes and badges. (Can be empty will automatically look for first [TwitchMediaLoader]
## in the scene tree)
@export var media_loader: TwitchMediaLoader
## Eventsub to listen for the chat messages. (Can be empty will automatically look for first [TwitchEventsub]
## in the scene tree)
@export var eventsub: TwitchEventsub
## API to send messages. (Can be empty will automatically look for first [TwitchAPI] in the scene tree)
@export var api: TwitchAPI

## Should it subscribe on ready
@export var subscribe_on_ready: bool = true


## Triggered when a chat message got received
signal message_received(message: TwitchChatMessage)

## Ends a wait for the token, true when it got authorized, false when the login failed
signal _authorization_ended(success: bool)


func _ready() -> void:
	_log.d("is ready")
	if media_loader == null: media_loader = TwitchMediaLoader.instance
	if api == null: api = TwitchAPI.instance
	if eventsub == null: eventsub = TwitchEventsub.instance

	if eventsub == null:
		_log.e("Eventsub missing can't connect TwitchChat!")
		return

	eventsub.event.connect(_on_event_received)
	if not Engine.is_editor_hint() && subscribe_on_ready:
		subscribe()


func _enter_tree() -> void:
	if instance == null: instance = self


func _exit_tree() -> void:
	if instance == self: instance = null


## Subscribe to eventsub and preload data if not happend yet
func subscribe() -> void:
	if not api.token.is_token_valid() and not await _wait_for_authorization():
		_log.e("The login failed, can't subscribe to chat.")
		return

	if broadcaster_user == null:
		printerr("BroadcasterUser is not set. Can't subscribe to chat.")
		return

	if is_instance_valid(media_loader):
		media_loader.preload_badges(broadcaster_user.id)
		media_loader.preload_emotes(broadcaster_user.id)

	for subscription: TwitchEventsubConfig in eventsub.get_subscriptions():
		if subscription.type == TwitchEventsubDefinition.Type.CHANNEL_CHAT_MESSAGE and \
			subscription.condition.broadcaster_user_id == broadcaster_user.id:
				# it is already subscribed
				return

	if sender_user == null:
		var current_user: TwitchGetUsers.Response = await api.get_users(null)
		sender_user = current_user.data[0]

	var config: TwitchEventsubConfig = TwitchEventsubConfig.new()
	config.type = TwitchEventsubDefinition.Type.CHANNEL_CHAT_MESSAGE
	config.condition = {
		"broadcaster_user_id": broadcaster_user.id,
		"user_id": sender_user.id
	}
	eventsub.subscribe(config)
	_log.i("Listen to Chat of %s (%s)" % [broadcaster_user.display_name, broadcaster_user.id])


func _on_event_received(type: StringName, data: Dictionary) -> void:
	if type != TwitchEventsubDefinition.CHANNEL_CHAT_MESSAGE.value: return
	var message: TwitchChatMessage = TwitchChatMessage.from_json(data)
	if message.broadcaster_user_id == broadcaster_user.id:
		message_received.emit(message)


func send_message(message: String, reply_parent_message_id: String = "") -> Array[TwitchSendChatMessage.ResponseData]:
	var message_body: TwitchSendChatMessage.Body = TwitchSendChatMessage.Body.new()
	message_body.broadcaster_id = broadcaster_user.id
	message_body.sender_id = sender_user.id
	message_body.message = message
	if reply_parent_message_id:
		message_body.reply_parent_message_id = reply_parent_message_id

	var response: TwitchSendChatMessage.Response = await api.send_chat_message(message_body)
	if _log.wants(LogfamiLevel.Severity.WARN):
		for message_data: TwitchSendChatMessage.ResponseData in response.data:
			if not message_data.is_sent:
				_log.w("Message couldn't be sent cause of [%s]: %s" % [
					message_data.drop_reason.code, message_data.drop_reason.message,
				])

	return response.data


func _get_configuration_warnings() -> PackedStringArray:
	var result: PackedStringArray = []
	if broadcaster_user == null:
		result.append("Target broadcaster not specified")
	return result


## Returns true when the token got authorized, false when the login failed.
func _wait_for_authorization() -> bool:
	var token: OAuthToken = api.token
	var succeed: Callable = func() -> void: _authorization_ended.emit(true)
	var fail: Callable = func() -> void: _authorization_ended.emit(false)
	token.authorized.connect(succeed)
	token.authorization_failed.connect(fail)
	var success: bool = await _authorization_ended
	token.authorized.disconnect(succeed)
	token.authorization_failed.disconnect(fail)
	return success
