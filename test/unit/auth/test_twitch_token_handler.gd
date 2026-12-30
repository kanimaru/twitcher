## Tests for [TwitchTokenHandler].
##
## The handler is only added to the tree by the tests of the hourly validation. The HTTP
## client and the token are replaced by fakes, so no request leaves the process and nothing is
## read from or written to the token file.
extends TwitcherTest


## Answers every request with a prepared response instead of sending it. A path in
## [member answers] gets its own [code][response code, body][/code].
class FakeHttpClient extends BufferedHTTPClient:
	var response_code: int
	var body: String
	var answers: Dictionary[String, Array] = {}
	var requested_paths: PackedStringArray = []
	## Called while a request is on its way, before it gets answered.
	var while_waiting: Callable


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
		if while_waiting.is_valid():
			while_waiting.call()
		var answer: Array = answers.get(request_data.path, [response_code, body])
		var response: ResponseData = ResponseData.new()
		response.request_data = request_data
		response.response_code = answer[0]
		response.response_data = str(answer[1]).to_utf8_buffer()
		response.error = response.response_code < 200 or response.response_code >= 300
		return response


## Counts removals and keeps the tokens in memory instead of the encrypted token file.
class FakeToken extends OAuthToken:
	var removed: int


	func remove_tokens() -> void:
		removed += 1


	func load_tokens() -> bool:
		return false


	func _persist_tokens() -> void:
		pass


const TOKEN_URL: String = "https://id.twitch.tv/oauth2/token"
const REJECTED: String = "{\"status\": 401, \"message\": \"invalid access token\"}"
const REFRESHED: String = "{\"access_token\": \"fresh\", \"refresh_token\": \"next\", " \
		+ "\"expires_in\": 3600}"

var _http: FakeHttpClient
var _token: FakeToken
var _handler: TwitchTokenHandler


func before_each() -> void:
	super()
	_http = autofree(FakeHttpClient.new())
	_token = FakeToken.new()
	var setting: OAuthSetting = OAuthSetting.new()
	setting.client_id = "client"
	setting.token_url = TOKEN_URL
	setting.authorization_flow = OAuth.AuthorizationFlow.DEVICE_CODE_FLOW
	_handler = autofree(TwitchTokenHandler.new())
	_handler.oauth_setting = setting
	_handler.token = _token
	_handler._http_client = _http


func _answer(response_code: int, body: String = "") -> void:
	_http.response_code = response_code
	_http.body = body


## Gives the token a refresh token, which an expired access token can be replaced with.
func _give_refresh_token() -> void:
	_token._access_token = "access"
	_token._refresh_token = "refresh"
	_token._expire_date = roundi(Time.get_unix_time_from_system()) + 3600
	_handler._expiration_check_timer = add_child_autofree(
			OAuthTokenHandler.create_expiration_check_timer())


func _answer_refresh(response_code: int, body: String = "") -> void:
	_http.answers[TOKEN_URL] = [response_code, body]


func test_validation_asks_the_twitch_validation_endpoint() -> void:
	_answer(200, "{\"expires_in\": 3600}")

	await _handler.validate_token("access")

	assert_eq(_http.requested_paths, PackedStringArray([TwitchTokenHandler.VALIDATION_URL]))


func test_a_rejected_token_without_a_refresh_token_gets_removed() -> void:
	_token._access_token = "access"
	_answer(401, REJECTED)
	watch_signals(_handler)

	await _handler.validate_token("access")

	assert_eq(_token.removed, 1, "Twitch said the token is invalid, it has to go")
	assert_signal_emitted(_handler, "unauthenticated")


## Regression test: a rejected token got removed with its refresh token, so an access token that
## expired after a temporary refresh failure logged the user out.
func test_a_rejected_token_with_a_refresh_token_gets_refreshed() -> void:
	_give_refresh_token()
	_answer(401, REJECTED)
	_answer_refresh(200, REFRESHED)
	watch_signals(_handler)

	await _handler.validate_token("access")

	assert_eq(_token.removed, 0)
	assert_eq(_token.get_access_token(), "fresh")
	assert_signal_not_emitted(_handler, "unauthenticated")


func test_a_rejected_token_keeps_its_refresh_token_while_the_refresh_fails_for_now() -> void:
	_give_refresh_token()
	_answer(401, REJECTED)
	_answer_refresh(503)
	watch_signals(_handler)

	await _handler.validate_token("access")

	assert_eq(_token.removed, 0)
	assert_eq(_token.get_refresh_token(), "refresh", "the refresh gets tried again")
	assert_false(_handler._expiration_check_timer.is_stopped(), "a retry has to be scheduled")
	assert_signal_not_emitted(_handler, "unauthenticated")


func test_a_rejected_token_whose_refresh_token_is_invalid_asks_for_a_login() -> void:
	_give_refresh_token()
	_answer(401, REJECTED)
	_answer_refresh(400, "{\"error\": \"invalid_grant\"}")
	watch_signals(_handler)

	await _handler.validate_token("access")

	assert_false(_token.has_refresh_token())
	assert_signal_emitted(_handler, "unauthenticated")


## The implicit flow validates a token it just got, before storing it, to read its expiry.
## When Twitch rejects that one, the login has to start over.
func test_a_rejected_token_that_is_not_the_current_one_asks_for_a_login() -> void:
	_give_refresh_token()
	_answer(401, REJECTED)
	watch_signals(_handler)

	await _handler.validate_token(OAuth.DEBUGGER_PROTECTION + "new")

	assert_false(_http.requested_paths.has(TOKEN_URL), "the current token wasn't rejected")
	assert_eq(_token.removed, 1)
	assert_signal_emitted(_handler, "unauthenticated")


## Regression test: a refresh that finished while the validation was on its way made the old
## token look like a foreign one, so its 401 removed the new token and asked for a login.
func test_a_token_replaced_during_its_validation_is_kept() -> void:
	_give_refresh_token()
	_answer(401, REJECTED)
	_http.while_waiting = func() -> void: _token._access_token = "fresh"
	watch_signals(_handler)

	await _handler.validate_token()

	assert_eq(_token.removed, 0)
	assert_eq(_token.get_access_token(), "fresh")
	assert_false(_http.requested_paths.has(TOKEN_URL), "the new token wasn't rejected")
	assert_signal_not_emitted(_handler, "unauthenticated")


func test_a_valid_token_is_kept() -> void:
	_answer(200, "{\"expires_in\": 3600}")
	watch_signals(_handler)

	var response: BufferedHTTPClient.ResponseData = await _handler.validate_token("access")

	assert_eq(response.response_code, 200)
	assert_eq(_token.removed, 0)
	assert_signal_not_emitted(_handler, "unauthenticated")


## Regression test: every answer other than 200 removed the tokens, so being
## offline (code 0), a timeout or a Twitch outage logged the user out even
## though nothing proved the token invalid.
func test_a_validation_that_could_not_run_keeps_the_token(
		params: Variant = use_parameters([0, 408, 429, 500, 502, 503])) -> void:
	var response_code: int = params
	_answer(response_code)
	watch_signals(_handler)

	var response: BufferedHTTPClient.ResponseData = await _handler.validate_token("access")

	assert_eq(response.response_code, response_code, "the caller still sees the failure")
	assert_eq(_token.removed, 0, "HTTP %s says nothing about the token" % response_code)
	assert_signal_not_emitted(_handler, "unauthenticated")


#region Hourly validation

func test_the_validation_repeats_every_hour() -> void:
	var timer: Timer = autofree(TwitchTokenHandler.create_validation_timer())

	assert_false(timer.one_shot)
	assert_eq(timer.wait_time, 3600.0)
	assert_true(timer.ignore_time_scale, "Twitch counts real time")
	assert_eq(timer.process_mode, Node.PROCESS_MODE_ALWAYS, "a paused game validates too")


## Regression test: the timer of the hourly validation was created but never started.
func test_a_handler_in_the_tree_validates_now_and_every_hour() -> void:
	_token._access_token = "access"
	_answer(200, "{\"expires_in\": 3600}")

	add_child(_handler)

	assert_false(_handler._validation_timer.is_stopped())
	assert_eq(_handler._validation_timer.time_left,
			TwitchTokenHandler.VALIDATION_INTERVAL_SECONDS)
	assert_eq(_http.requested_paths, PackedStringArray([TwitchTokenHandler.VALIDATION_URL]))


func test_every_tick_validates_again() -> void:
	_token._access_token = "access"
	_answer(200, "{\"expires_in\": 3600}")
	add_child(_handler)

	_handler._validation_timer.timeout.emit()

	assert_eq(_http.requested_paths.size(), 2)

#endregion
