## Tests for [OAuthTokenHandler].
##
## The token endpoint is a fake HTTP client, so no request leaves the process.
extends TwitcherTest

const TokenHandlerTest = preload("res://test/unit/auth/test_twitch_token_handler.gd")
const TIMEOUT: float = 5.0

var _http: TokenHandlerTest.FakeHttpClient
var _token: OAuthToken
var _handler: OAuthTokenHandler


func before_each() -> void:
	super()
	var setting: OAuthSetting = OAuthSetting.new()
	setting.client_id = "test-client"
	setting.set_client_secret("test-secret")
	setting.token_url = "http://127.0.0.1/token"
	_token = OAuthToken.new()
	_token._cache_path = scratch_path("auth.conf")
	_token.update_values("access", "refresh", 3600, [] as Array[String],
			OAuthToken.USER_ACCESS_TOKEN)

	_handler = OAuthTokenHandler.new()
	_handler.oauth_setting = setting
	_handler.token = _token
	add_child_autofree(_handler)
	_http = autofree(TokenHandlerTest.FakeHttpClient.new())
	_http.response_code = 200
	_http.body = "{\"access_token\":\"new\",\"refresh_token\":\"new\",\"expires_in\":3600}"
	_handler._http_client = _http


func test_a_refresh_request_of_the_token_refreshes_it() -> void:
	_token.request_refresh()

	assert_true(await wait_until(func() -> bool: return _http.requested_paths.size() == 1,
			TIMEOUT), "the token endpoint got asked once")


func test_a_handler_out_of_the_tree_ignores_refresh_requests() -> void:
	remove_child(_handler)

	_token.request_refresh()
	await wait_frames(2)

	add_child(_handler)
	assert_eq(_http.requested_paths.size(), 0)
