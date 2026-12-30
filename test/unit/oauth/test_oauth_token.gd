## Tests for [OAuthToken].
##
## Values are set on the token directly, so nothing is read from or written to the token file.
extends TwitcherTest


func _valid_token() -> OAuthToken:
	var token: OAuthToken = OAuthToken.new()
	token._access_token = "access"
	token._refresh_token = "refresh"
	token._expire_date = roundi(Time.get_unix_time_from_system()) + 3600
	return token


func test_a_token_marked_expired_is_not_valid() -> void:
	var token: OAuthToken = _valid_token()

	token.mark_expired()

	assert_false(token.is_token_valid())


func test_a_token_marked_expired_keeps_its_refresh_token() -> void:
	var token: OAuthToken = _valid_token()

	token.mark_expired()

	assert_eq(token.get_refresh_token(), "refresh", "the refresh token is needed to recover")


func test_marking_a_token_expired_tells_its_handler() -> void:
	var token: OAuthToken = _valid_token()
	watch_signals(token)

	token.mark_expired()

	assert_signal_emitted(token, "changed")


## An expiry date of 0 means the token never expires, so the handler would stop refreshing.
func test_a_token_marked_expired_keeps_an_expiry_date() -> void:
	var token: OAuthToken = _valid_token()

	token.mark_expired()

	assert_gt(token.get_expiration(), 0)


#region Reject

## Plays a token handler: starts a refresh when the token changed and finishes it once
## [method finish] gets called.
class FakeHandler extends RefCounted:
	var token: OAuthToken
	var refreshes: int = 0


	func _init(handled_token: OAuthToken) -> void:
		token = handled_token
		token.changed.connect(_on_changed)


	func finish(access_token: String) -> void:
		if not access_token.is_empty():
			token._access_token = access_token
			token._expire_date = roundi(Time.get_unix_time_from_system()) + 3600
		token.is_requesting = false
		token.request_finished.emit()


	func _on_changed() -> void:
		if token.is_token_valid() or token.is_requesting:
			return
		refreshes += 1
		token.is_requesting = true


func test_a_rejected_token_without_a_handler_has_nothing_to_retry_with() -> void:
	var token: OAuthToken = _valid_token()

	var retry: bool = await token.reject("access")

	assert_false(retry)
	assert_false(token.is_token_valid(), "the rejected token is expired")


func test_a_rejected_token_is_refreshed_by_its_handler() -> void:
	var token: OAuthToken = _valid_token()
	var handler: FakeHandler = FakeHandler.new(token)
	_finish_soon(handler, "fresh")

	var retry: bool = await token.reject("access")

	assert_true(retry)
	assert_eq(handler.refreshes, 1)
	assert_eq(token.get_access_token(), "fresh")


func test_a_failed_refresh_has_nothing_to_retry_with() -> void:
	var token: OAuthToken = _valid_token()
	var handler: FakeHandler = FakeHandler.new(token)
	_finish_soon(handler, "")

	var retry: bool = await token.reject("access")

	assert_false(retry)


func test_a_token_replaced_in_the_meantime_is_not_refreshed_again() -> void:
	var token: OAuthToken = _valid_token()
	var handler: FakeHandler = FakeHandler.new(token)
	watch_signals(token)

	var retry: bool = await token.reject("older")

	assert_true(retry)
	assert_eq(handler.refreshes, 0)
	assert_signal_not_emitted(token, "changed")


func test_requests_rejected_at_the_same_time_share_one_refresh() -> void:
	var token: OAuthToken = _valid_token()
	var handler: FakeHandler = FakeHandler.new(token)
	var results: Array[bool] = []
	var collect: Callable = func() -> void: results.append(await token.reject("access"))
	collect.call()
	collect.call()

	handler.finish("fresh")

	assert_eq(results, [true, true] as Array[bool])
	assert_eq(handler.refreshes, 1)


func _finish_soon(handler: FakeHandler, access_token: String) -> void:
	get_tree().process_frame.connect(handler.finish.bind(access_token), CONNECT_ONE_SHOT)

#endregion


#region Wait for authorization

func _expired_token() -> OAuthToken:
	var token: OAuthToken = _valid_token()
	token._expire_date = 1
	return token


func _collect_authorization(token: OAuthToken, results: Array[bool]) -> void:
	results.append(await token.wait_for_authorization())


func test_a_valid_token_does_not_wait_for_an_authorization() -> void:
	var results: Array[bool] = []

	_collect_authorization(_valid_token(), results)

	assert_eq(results, [true] as Array[bool])


func test_every_waiter_continues_once_the_token_got_authorized() -> void:
	var token: OAuthToken = _expired_token()
	var results: Array[bool] = []
	_collect_authorization(token, results)
	_collect_authorization(token, results)
	assert_eq(results.size(), 0, "still waiting")

	token._expire_date = roundi(Time.get_unix_time_from_system()) + 3600
	token._access_token = "fresh"

	assert_eq(results, [true, true] as Array[bool])


func test_a_failed_login_ends_the_wait() -> void:
	var token: OAuthToken = _expired_token()
	var results: Array[bool] = []
	_collect_authorization(token, results)

	token.authorization_failed.emit()

	assert_eq(results, [false] as Array[bool])


func test_a_token_can_be_waited_for_again_after_a_failed_login() -> void:
	var token: OAuthToken = _expired_token()
	var results: Array[bool] = []
	_collect_authorization(token, results)
	token.authorization_failed.emit()
	_collect_authorization(token, results)

	token._access_token = "fresh"

	assert_eq(results, [false, true] as Array[bool])


## The token listens to its own signals, that must not keep it alive.
func test_a_token_nobody_uses_is_freed() -> void:
	var token: OAuthToken = _expired_token()
	var reference: WeakRef = weakref(token)

	token = null

	assert_null(reference.get_ref())

#endregion
