## Tests for how [TwitchAPI] reacts to Twitch rejecting a request.
##
## The API is never added to the tree. Its HTTP client is replaced by a fake that answers with
## prepared response codes, and its token by one that plays the token handler.
extends TwitcherTest


## Answers the requests in order with [member response_codes], the last one repeats.
class FakeHttpClient extends BufferedHTTPClient:
	## Emitted while a request is on its way, before it gets answered.
	signal request_sent

	var response_codes: Array[int] = []
	var authorizations: PackedStringArray = []
	var body: String = ""
	var result: int = 0


	func request(path: String, method: int, headers: Dictionary, body_text: String) -> RequestData:
		authorizations.append(headers["Authorization"])
		var request_data: RequestData = RequestData.new()
		request_data.client = self
		request_data.path = path
		request_data.method = method
		request_data.headers = headers
		request_data.body = body_text
		return request_data


	func wait_for_request(request_data: RequestData) -> ResponseData:
		request_sent.emit()
		var response: ResponseData = ResponseData.new()
		response.request_data = request_data
		var index: int = mini(authorizations.size(), response_codes.size()) - 1
		response.response_code = response_codes[index]
		response.response_data = body.to_utf8_buffer()
		response.result = result
		response.error = response.response_code >= 400
		return response


## Gets [member refreshed_access_token] when it's marked expired, like a handler would refresh
## it. Without one the refresh fails.
class FakeToken extends OAuthToken:
	var refreshed_access_token: String


	func mark_expired() -> void:
		super()
		if refreshed_access_token.is_empty():
			return
		_access_token = refreshed_access_token
		_expire_date = roundi(Time.get_unix_time_from_system()) + 3600


	func _persist_tokens() -> void:
		pass


var _http: FakeHttpClient
var _token: FakeToken
var _api: TwitchAPI


func before_each() -> void:
	super()
	_http = autofree(FakeHttpClient.new())
	_token = FakeToken.new()
	_token._access_token = "rejected"
	_token._refresh_token = "refresh"
	_token._expire_date = roundi(Time.get_unix_time_from_system()) + 3600
	var setting: OAuthSetting = OAuthSetting.new()
	setting.client_id = "client"
	_api = autofree(TwitchAPI.new())
	_api.token = _token
	_api.oauth_setting = setting
	_api.client = _http


func _request() -> BufferedHTTPClient.ResponseData:
	return await _api.request("/users?", HTTPClient.METHOD_GET)


## Regression test: a 401 was taken for missing scopes and returned as is, so an expired token
## failed every request, the subscriptions of a reconnected eventsub too.
func test_a_rejected_token_gets_refreshed_and_the_request_retried() -> void:
	_http.response_codes = [401, 200]
	_token.refreshed_access_token = "fresh"

	var response: BufferedHTTPClient.ResponseData = await _request()

	assert_eq(response.response_code, 200)
	assert_eq(_http.authorizations, PackedStringArray(["Bearer rejected", "Bearer fresh"]))


## Regression test: this emitted unauthenticated, so [TwitchService] opened a login page after a
## refresh that failed for now. The token handler asks for a login when it's really needed.
func test_a_token_that_could_not_be_refreshed_returns_the_refusal() -> void:
	_http.response_codes = [401]
	watch_signals(_api)

	var response: BufferedHTTPClient.ResponseData = await _request()

	assert_eq(response.response_code, 401)
	assert_eq(_http.authorizations.size(), 1, "the same token would be rejected again")
	assert_signal_emit_count(_api, "unauthorized", 1)
	assert_signal_not_emitted(_api, "unauthenticated")


func test_a_token_rejected_again_after_the_refresh_is_not_retried_twice() -> void:
	_http.response_codes = [401]
	_http.body = "{\"message\":\"Invalid OAuth token\"}"
	_token.refreshed_access_token = "fresh"
	watch_signals(_api)

	var response: BufferedHTTPClient.ResponseData = await _request()

	assert_eq(response.response_code, 401)
	assert_eq(_http.authorizations, PackedStringArray(["Bearer rejected", "Bearer fresh"]))
	assert_eq(response.response_data.get_string_from_utf8(), _http.body, "Twitch's answer stays")
	assert_signal_emit_count(_api, "unauthorized", 1)


## A new token has the same scopes, so a refresh would not help.
func test_a_missing_scope_does_not_refresh_the_token() -> void:
	_http.response_codes = [401]
	_http.body = "{\"status\":401,\"message\":\"Missing scope: channel:read:redemptions\"}"
	_token.refreshed_access_token = "fresh"
	watch_signals(_api)

	var response: BufferedHTTPClient.ResponseData = await _request()

	assert_eq(response.response_data.get_string_from_utf8(), _http.body, "Twitch's answer stays")
	assert_eq(_http.authorizations.size(), 1)
	assert_eq(_token.get_access_token(), "rejected", "not refreshed")
	assert_signal_emit_count(_api, "unauthorized", 1)


## Regression test: a 403 waited for a new token that a login never brings, missing scopes
## need the user, so the request hung forever.
func test_a_forbidden_request_returns_right_away() -> void:
	_http.response_codes = [403]
	_http.body = "refused"
	watch_signals(_api)

	var response: BufferedHTTPClient.ResponseData = await _request()

	assert_eq(response.response_code, 403)
	assert_eq(_http.authorizations.size(), 1)
	assert_signal_emitted(_api, "unauthorized")
	assert_signal_not_emitted(_api, "unauthenticated")
	assert_push_error("refused")


func test_a_request_rejected_after_another_refresh_retries_with_the_new_token() -> void:
	_http.response_codes = [401, 200]
	_http.request_sent.connect(func() -> void: _token._access_token = "fresh", CONNECT_ONE_SHOT)
	watch_signals(_token)

	var response: BufferedHTTPClient.ResponseData = await _request()

	assert_eq(response.response_code, 200)
	assert_eq(_http.authorizations, PackedStringArray(["Bearer rejected", "Bearer fresh"]))
	assert_signal_not_emitted(_token, "changed", "the new token must not be refreshed again")


## Regression test: retry counted every failure twice, so MAX_AUTH_ERRORS of 3 made 2 tries.
func test_a_failed_handshake_is_tried_max_auth_errors_times() -> void:
	_http.response_codes = [0]
	_http.result = HTTPRequest.RESULT_TLS_HANDSHAKE_ERROR

	await _request()

	assert_eq(_http.authorizations.size(), TwitchAPI.MAX_AUTH_ERRORS)
