extends TwitcherTest

## A refused request has to come back to the caller, and a refused token gets a refresh.
## Loopback server, no Twitch.

static var _next_port: int = 48331

var _server: HTTPServer
var _api: TwitchAPI
var _status: String
## Answers sent before falling back to [member _status], first one first.
var _statuses: Array[String]
var _body: String
var _requests: int


func before_each() -> void:
	super()
	_requests = 0
	_statuses = []
	_body = "{\"message\":\"refused\"}"
	var port: int = _next_port
	_next_port += 1
	_server = HTTPServer.create(port, "127.0.0.1")
	add_child_autofree(_server)
	_server.request_received.connect(_on_request)
	_server.start_listening()

	_api = TwitchAPI.new()
	_api.token = OAuthToken.new()
	_api.oauth_setting = OAuthSetting.new()
	_api.api_host = "http://127.0.0.1:%d" % port
	add_child_autofree(_api)


func after_each() -> void:
	_server.stop_listening()
	super()


func _on_request(client: HTTPServer.Client) -> void:
	if client.peer.get_available_bytes() == 0:
		return
	client.peer.get_data(client.peer.get_available_bytes())
	_requests += 1
	var status: String = _status if _statuses.is_empty() else _statuses.pop_front()
	_server.send_response(client, status, _body.to_utf8_buffer())


func _request(result: Array[BufferedHTTPClient.ResponseData]) -> void:
	result.append(await _api.request("/anything", HTTPClient.METHOD_GET))


func test_refused_requests_return_without_waiting_for_an_authorization(
		params: Array = use_parameters([[401, "401 Unauthorized"], [403, "403 Forbidden"]])
) -> void:
	_status = params[1]
	watch_signals(_api)
	var result: Array[BufferedHTTPClient.ResponseData] = []

	_request(result)
	await wait_until(func() -> bool: return not result.is_empty(), 5.0)

	assert_eq(result.size(), 1, "request returned")
	if result.is_empty():
		return
	assert_eq(result[0].response_code, params[0])
	assert_eq(_requests, 1, "not retried")
	assert_signal_emitted(_api, "unauthorized")
	assert_signal_not_emitted(_api, "unauthenticated")
	if params[0] == 403:
		assert_push_error("refused")


func _request_once(status: String, body: String) -> void:
	_status = status
	_body = body
	var result: Array[BufferedHTTPClient.ResponseData] = []
	_request(result)
	await wait_until(func() -> bool: return not result.is_empty(), 5.0)


func test_an_invalid_token_asks_for_a_refresh() -> void:
	watch_signals(_api.token)

	await _request_once("401 Unauthorized", "{\"status\":401,\"message\":\"Invalid OAuth token\"}")

	assert_signal_emit_count(_api.token, "refresh_requested", 1)


## A new token has the same scopes, so a refresh would not help.
func test_a_missing_scope_does_not_ask_for_a_refresh() -> void:
	watch_signals(_api.token)

	await _request_once("401 Unauthorized",
			"{\"status\":401,\"message\":\"Missing scope: channel:read:redemptions\"}")

	assert_signal_not_emitted(_api.token, "refresh_requested")


func test_a_forbidden_request_does_not_ask_for_a_refresh() -> void:
	watch_signals(_api.token)

	await _request_once("403 Forbidden", "{\"message\":\"refused\"}")

	assert_signal_not_emitted(_api.token, "refresh_requested")
	assert_push_error("refused")


## Calls refused one after another must not hammer the token endpoint.
func test_refused_calls_in_a_row_ask_for_one_refresh() -> void:
	watch_signals(_api.token)

	await _request_once("401 Unauthorized", "{\"message\":\"Invalid OAuth token\"}")
	await _request_once("401 Unauthorized", "{\"message\":\"Invalid OAuth token\"}")

	assert_signal_emit_count(_api.token, "refresh_requested", 1)


## Stands in for the token handler: the refresh hands out a new access token a frame later.
func _refresh_with_a_new_token() -> void:
	_api.token.is_requesting = true
	await get_tree().process_frame
	_api.token._access_token = "refreshed"
	_api.token.is_requesting = false
	_api.token.request_finished.emit()


func test_a_refused_call_is_retried_after_a_refresh() -> void:
	_api.token.refresh_requested.connect(_refresh_with_a_new_token)
	_statuses = ["401 Unauthorized"]
	watch_signals(_api)

	await _request_once("200 OK", "{\"data\":[]}")

	assert_eq(_requests, 2, "retried once")
	assert_signal_not_emitted(_api, "unauthorized")


func test_a_call_refused_again_after_the_refresh_is_not_retried_twice() -> void:
	_api.token.refresh_requested.connect(_refresh_with_a_new_token)
	watch_signals(_api)

	await _request_once("401 Unauthorized", "{\"message\":\"Invalid OAuth token\"}")

	assert_eq(_requests, 2, "retried once")
	assert_signal_emit_count(_api, "unauthorized", 1)


## Regression test: retry counted every failure twice, so MAX_AUTH_ERRORS of 3 made 2 tries.
## TLS against the plain loopback server fails the handshake, the error the retry is for.
func test_a_failed_handshake_is_tried_max_auth_errors_times() -> void:
	_api.api_host = _api.api_host.replace("http://", "https://")
	_api.client.max_error_count = 0
	var result: Array[BufferedHTTPClient.ResponseData] = []

	_request(result)
	await wait_until(func() -> bool: return not result.is_empty(), 10.0)

	assert_eq(result.size(), 1, "request returned")
	assert_eq(_requests, TwitchAPI.MAX_AUTH_ERRORS)
	assert_engine_error_count(TwitchAPI.MAX_AUTH_ERRORS)
