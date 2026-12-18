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
