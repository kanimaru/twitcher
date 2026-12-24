## Tests for [TwitchAuth].
##
## [method TwitchAuth.manual_authorize] runs against a loopback token endpoint that
## refuses every request, so an authorization fails without a browser or Twitch.
extends TwitcherTest

const TIMEOUT: float = 5.0

static var _next_port: int = 48471

var _server: HTTPServer
var _port: int


func before_each() -> void:
	super()
	_port = _next_port
	_next_port += 1
	_server = HTTPServer.create(_port, "127.0.0.1")
	add_child_autofree(_server)
	_server.request_received.connect(_on_request)
	_server.start_listening()


func after_each() -> void:
	_server.stop_listening()
	super()


func _on_request(client: HTTPServer.Client) -> void:
	if client.peer.get_available_bytes() == 0:
		return
	client.peer.get_data(client.peer.get_available_bytes())
	_server.send_response(client, "400 Bad Request",
			"{\"status\":400,\"message\":\"refused\"}".to_utf8_buffer())


## Client credentials only ask the token endpoint, which refuses.
func _make_setting() -> OAuthSetting:
	var setting: OAuthSetting = OAuthSetting.new()
	setting.client_id = "test-client"
	setting.set_client_secret("test-secret")
	setting.authorization_flow = OAuth.AuthorizationFlow.CLIENT_CREDENTIALS
	setting.token_url = "http://127.0.0.1:%d/token" % _port
	return setting


func _make_token() -> OAuthToken:
	var token: OAuthToken = OAuthToken.new()
	token._cache_path = scratch_path("auth.conf")
	return token


func _authorize(setting: OAuthSetting, token: OAuthToken, results: Array) -> void:
	results.append(await TwitchAuth.manual_authorize(setting, token))


## Regression test: a second authorization of the same token waited for
## [signal OAuthToken.authorized], which a failed authorization never emits.
func test_a_waiting_authorization_ends_when_the_running_one_fails() -> void:
	var setting: OAuthSetting = _make_setting()
	var token: OAuthToken = _make_token()
	var results: Array = []
	_authorize(setting, token, results)
	_authorize(setting, token, results)

	await wait_until(func() -> bool: return results.size() == 2, TIMEOUT)

	assert_eq(results, [false, false], "both callers got the failure")


## Regression test: an authorization of another token waited the same way, and
## never started its own.
func test_an_authorization_of_another_token_starts_when_the_running_one_fails() -> void:
	var setting: OAuthSetting = _make_setting()
	var results: Array = []
	_authorize(setting, _make_token(), results)
	_authorize(setting, _make_token(), results)

	await wait_until(func() -> bool: return results.size() == 2, TIMEOUT)

	assert_eq(results, [false, false], "both callers got the failure")
