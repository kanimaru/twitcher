## Tests for [TwitchChat].
extends TwitcherTest


var _capture: LogCapture


func before_each() -> void:
	super()
	TwitchLoggerManager.clear_handlers()
	_capture = LogCapture.new()
	TwitchLoggerManager.add_handler(_capture.handle, LogfamiLevel.Severity.ERROR)


## Can only fail through a runtime error: before the guard, _ready called
## connect on a null eventsub.
func test_ready_without_eventsub_logs_an_error_instead_of_crashing() -> void:
	TwitchEventsub.instance = null
	var chat: TwitchChat = TwitchChat.new()
	chat.subscribe_on_ready = false

	add_child_autofree(chat)

	assert_null(chat.eventsub)
	assert_has(_capture.bodies(), "Eventsub missing can't connect TwitchChat!")


func _subscribe(chat: TwitchChat, done: Array[bool]) -> void:
	await chat.subscribe()
	done.append(true)


## Regression test: the chat waited for a login that had already failed, forever and silently.
func test_a_failed_login_ends_the_subscribe_with_an_error() -> void:
	var chat: TwitchChat = autofree(TwitchChat.new())
	chat.api = autofree(TwitchAPI.new())
	chat.api.token = OAuthToken.new()
	var done: Array[bool] = []
	_subscribe(chat, done)

	chat.api.token.authorization_failed.emit()

	assert_eq(done, [true] as Array[bool], "subscribe returned")
	assert_has(_capture.bodies(), "The login failed, can't subscribe to chat.")
