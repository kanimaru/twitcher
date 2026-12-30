## Tests for [OAuthTokenHandler].
##
## The HTTP client and the token are replaced by fakes, so no request leaves the process and
## no tokens are read from disk.
extends TwitcherTest


## Answers every request with a prepared response instead of sending it.
class FakeHttpClient extends BufferedHTTPClient:
	var response_code: int
	var body: String
	var requested_paths: PackedStringArray = []


	func request(path: String, method: int, headers: Dictionary, body_text: String) -> RequestData:
		requested_paths.append(path)
		var request_data: RequestData = RequestData.new()
		request_data.client = self
		request_data.path = path
		request_data.method = method
		request_data.headers = headers
		request_data.body = body_text
		return request_data


	func wait_for_request(request_data: RequestData) -> ResponseData:
		var response: ResponseData = ResponseData.new()
		response.request_data = request_data
		response.response_code = response_code
		response.response_data = body.to_utf8_buffer()
		response.error = response_code < 200 or response_code >= 300
		return response


## Keeps the tokens in memory instead of the encrypted token file.
class FakeToken extends OAuthToken:
	func load_tokens() -> bool:
		return false


	func _persist_tokens() -> void:
		pass


const TOKEN_URL: String = "https://id.twitch.tv/oauth2/token"
const REFRESHED: String = "{\"access_token\": \"fresh\", \"refresh_token\": \"next\", " \
		+ "\"expires_in\": 3600}"

var _http: FakeHttpClient
var _token: FakeToken
var _handler: OAuthTokenHandler


func before_each() -> void:
	super()
	_http = autofree(FakeHttpClient.new())
	_token = FakeToken.new()
	_token._access_token = "access"
	_token._refresh_token = "refresh"
	_token._expire_date = roundi(Time.get_unix_time_from_system()) + 3600
	var setting: OAuthSetting = OAuthSetting.new()
	setting.client_id = "client"
	setting.token_url = TOKEN_URL
	setting.authorization_flow = OAuth.AuthorizationFlow.DEVICE_CODE_FLOW
	_handler = autofree(OAuthTokenHandler.new())
	_handler.oauth_setting = setting
	_handler.token = _token
	_handler._http_client = _http
	_handler._expiration_check_timer = add_child_autofree(
			OAuthTokenHandler.create_expiration_check_timer())


func _answer(response_code: int, body: String = "") -> void:
	_http.response_code = response_code
	_http.body = body


func test_a_token_marked_expired_gets_refreshed() -> void:
	_answer(200, JSON.stringify(
			{"access_token": "fresh", "refresh_token": "next", "expires_in": 3600}))
	_token.mark_expired()

	_handler.update_expiration_check()
	await wait_until(func() -> bool: return not _token.is_requesting, 1.0)

	assert_eq(_http.requested_paths, PackedStringArray([TOKEN_URL]))
	assert_eq(_token.get_access_token(), "fresh")
	assert_true(_token.is_token_valid())


## Regression test: a refresh that failed while offline wasn't tried again until the timer of
## the old token ran out a second time, so the token stayed expired for hours.
func test_a_failed_refresh_is_retried_soon(
		params: Variant = use_parameters([0, 500, 503])) -> void:
	var response_code: int = params
	_answer(response_code)

	await _handler.refresh_tokens()

	assert_false(_handler._expiration_check_timer.is_stopped(), "a retry has to be scheduled")
	assert_almost_eq(_handler._expiration_check_timer.time_left,
			OAuthTokenHandler.REFRESH_RETRY_BASE_SECONDS, 1.0)


func test_every_further_failed_refresh_waits_longer() -> void:
	_answer(503)

	await _handler.refresh_tokens()
	await _handler.refresh_tokens()

	assert_almost_eq(_handler._expiration_check_timer.time_left,
			OAuthTokenHandler.get_refresh_retry_delay(2), 1.0)


func test_a_successful_refresh_resets_the_retry_delay() -> void:
	_answer(503)
	await _handler.refresh_tokens()
	await _handler.refresh_tokens()
	_answer(200, JSON.stringify(
			{"access_token": "fresh", "refresh_token": "next", "expires_in": 3600}))

	await _handler.refresh_tokens()

	assert_eq(_handler._failed_refreshes, 0)


func test_the_retry_delay_doubles_up_to_its_limit() -> void:
	assert_eq(OAuthTokenHandler.get_refresh_retry_delay(1),
			OAuthTokenHandler.REFRESH_RETRY_BASE_SECONDS)
	assert_eq(OAuthTokenHandler.get_refresh_retry_delay(2),
			OAuthTokenHandler.REFRESH_RETRY_BASE_SECONDS * 2.0)
	assert_eq(OAuthTokenHandler.get_refresh_retry_delay(100),
			OAuthTokenHandler.MAX_REFRESH_RETRY_SECONDS)


## Regression test: the timer repeated, so after a failed refresh it waited the whole lifetime
## of the old token again before the next attempt.
func test_the_expiration_check_fires_once() -> void:
	var timer: Timer = autofree(OAuthTokenHandler.create_expiration_check_timer())

	assert_true(timer.one_shot)


func test_a_rejected_token_gets_refreshed_by_the_handler() -> void:
	_answer(200, JSON.stringify(
			{"access_token": "fresh", "refresh_token": "next", "expires_in": 3600}))
	_token.changed.connect(_handler.update_expiration_check)

	var retry: bool = await _token.reject("access")

	assert_true(retry)
	assert_eq(_token.get_access_token(), "fresh")


func test_a_permanently_invalid_token_is_not_retried() -> void:
	_answer(400, "{\"error\": \"invalid_grant\"}")
	watch_signals(_handler)

	await _handler.refresh_tokens()

	assert_true(_handler._expiration_check_timer.is_stopped())
	assert_signal_emitted(_handler, "unauthenticated")


func test_a_handler_in_the_tree_refreshes_a_rejected_token() -> void:
	_answer(200, REFRESHED)
	add_child(_handler)

	var retry: bool = await _token.reject("access")

	assert_true(retry)
	assert_eq(_http.requested_paths, PackedStringArray([TOKEN_URL]))


func test_a_handler_out_of_the_tree_ignores_rejected_tokens() -> void:
	_answer(200, REFRESHED)
	add_child(_handler)
	remove_child(_handler)

	var retry: bool = await _token.reject("access")

	assert_false(retry)
	assert_eq(_http.requested_paths.size(), 0)


## A server that rejects every fresh token must not make the handler hammer the token endpoint.
func test_a_fresh_token_that_gets_rejected_is_refreshed_after_the_cooldown() -> void:
	_answer(200, REFRESHED)
	add_child(_handler)
	await _token.reject("access")

	var retry: bool = await _token.reject("fresh")

	assert_false(retry)
	assert_eq(_http.requested_paths.size(), 1, "no second refresh yet")
	assert_almost_eq(_handler._expiration_check_timer.time_left,
			OAuthTokenHandler.REFRESH_COOLDOWN_SECONDS, 1.0)


## Every refused call reports the token, that must not skip the wait after a failed refresh.
func test_a_rejected_token_waits_for_the_retry_of_a_failed_refresh() -> void:
	_answer(503)
	add_child(_handler)

	await _token.reject("access")
	await _token.reject("access")

	assert_eq(_http.requested_paths.size(), 1)
	assert_almost_eq(_handler._expiration_check_timer.time_left,
			OAuthTokenHandler.REFRESH_RETRY_BASE_SECONDS, 1.0)


func test_rejections_without_a_refresh_token_ask_for_one_login() -> void:
	_token._refresh_token = ""
	add_child(_handler)
	watch_signals(_handler)

	await _token.reject("access")
	await _token.reject("access")

	assert_signal_emit_count(_handler, "unauthenticated", 1)


func test_refreshing_directly_ignores_the_cooldown() -> void:
	_answer(200, REFRESHED)
	await _handler.refresh_tokens()

	await _handler.refresh_tokens()

	assert_eq(_http.requested_paths.size(), 2)
