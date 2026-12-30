## Tests for [OAuth].
##
## Covers the pure decision of the implicit flow which expiry a freshly received
## token gets after the validation endpoint was asked about it, and that a login
## waiting for another one, or for a redirect, ends when that login is cancelled.
## No redirect ever arrives here.
extends TwitcherTest


func _validation(response_code: int, body: String = "") -> BufferedHTTPClient.ResponseData:
	var response: BufferedHTTPClient.ResponseData = BufferedHTTPClient.ResponseData.new()
	response.response_code = response_code
	response.response_data = body.to_utf8_buffer()
	return response


func test_implicit_expiry_prefers_the_validated_expiry() -> void:
	var validation: BufferedHTTPClient.ResponseData = _validation(200, "{\"expires_in\": 42}")

	assert_eq(OAuth._implicit_token_expiry(validation, 3600), 42)


func test_implicit_expiry_keeps_the_redirect_expiry_when_twitch_omits_it() -> void:
	var validation: BufferedHTTPClient.ResponseData = _validation(200, "{}")

	assert_eq(OAuth._implicit_token_expiry(validation, 3600), 3600)


## Regression test: a 401 body is JSON too, so it got parsed like a success and
## the rejected token was stored right after the validation removed it.
func test_implicit_expiry_rejects_a_token_twitch_refused() -> void:
	var validation: BufferedHTTPClient.ResponseData = _validation(
			401, "{\"status\": 401, \"message\": \"invalid access token\"}")

	assert_eq(OAuth._implicit_token_expiry(validation, 3600), -1,
			"-1 tells the flow not to store the token")


## Regression test: an empty body (offline, timeout) skipped storing the token,
## so the login that just succeeded in the browser got lost.
func test_implicit_expiry_keeps_the_token_when_the_validation_could_not_run(
		params: Variant = use_parameters([0, 500, 503])) -> void:
	var response_code: int = params

	assert_eq(OAuth._implicit_token_expiry(_validation(response_code), 3600), 3600,
			"HTTP %s says nothing about the token" % response_code)


func test_implicit_expiry_keeps_the_redirect_expiry_without_a_validation() -> void:
	assert_eq(OAuth._implicit_token_expiry(null, 3600), 3600)


func test_implicit_expiry_survives_a_body_that_is_not_json() -> void:
	assert_eq(OAuth._implicit_token_expiry(_validation(200, "<html>"), 3600), 3600)


#region Login waits

const LOGIN_TIMEOUT: float = 5.0

static var _next_redirect_port: int = 48451


## An OAuth whose "browser" is Godot printing its version, so no page opens. Nothing answers
## the redirect, a login only ends when it is cancelled.
func _make_oauth(flow: OAuth.AuthorizationFlow) -> OAuth:
	var setting: OAuthSetting = OAuthSetting.new()
	setting.client_id = "test-client"
	setting.authorization_flow = flow
	setting.authorization_url = "http://127.0.0.1/authorize"
	setting.redirect_url = "http://localhost:%d" % _next_redirect_port
	_next_redirect_port += 1

	var token: OAuthToken = OAuthToken.new()
	token._cache_path = scratch_path("auth.conf")
	var handler: OAuthTokenHandler = OAuthTokenHandler.new()
	handler.oauth_setting = setting
	handler.token = token
	add_child_autofree(handler)

	var oauth: OAuth = OAuth.new()
	oauth.oauth_setting = setting
	oauth.token_handler = handler
	oauth.shell_command = OS.get_executable_path()
	oauth.shell_parameter = ["--headless", "--version"]
	add_child_autofree(oauth)
	return oauth


func _login(
		oauth: OAuth,
		cancellation: TwitchAuthCancellationToken,
		results: Array[bool],
) -> void:
	results.append(await oauth.login(false, cancellation))


## Regression test: a login started while another one ran waited for a token request, which
## a cancelled or timed out login never makes, so the second login never returned.
func test_a_waiting_login_ends_when_the_running_one_is_cancelled() -> void:
	var oauth: OAuth = _make_oauth(OAuth.AuthorizationFlow.AUTHORIZATION_CODE_FLOW)
	var cancellation: TwitchAuthCancellationToken = TwitchAuthCancellationToken.new()
	var results: Array[bool] = []
	_login(oauth, cancellation, results)
	assert_true(oauth.login_in_process, "test setup: the first login has to run")
	_login(oauth, null, results)

	cancellation.cancel()
	await wait_until(func() -> bool: return results.size() == 2, LOGIN_TIMEOUT)

	assert_eq(results.size(), 2, "both logins returned")
	assert_false(results.has(true), "neither login succeeded")


## Regression test: cancelling (or the login timeout) only ended the code flow. The implicit
## flow kept waiting for a redirect, and every later login waited behind it.
func test_a_cancelled_implicit_login_returns() -> void:
	var oauth: OAuth = _make_oauth(OAuth.AuthorizationFlow.IMPLICIT_FLOW)
	var cancellation: TwitchAuthCancellationToken = TwitchAuthCancellationToken.new()
	var results: Array[bool] = []
	_login(oauth, cancellation, results)

	cancellation.cancel()
	await wait_until(func() -> bool: return not results.is_empty(), LOGIN_TIMEOUT)

	assert_eq(results, [false] as Array[bool], "the login returned without a token")
	assert_false(oauth.login_in_process, "a later login is not blocked")



func _force_login(oauth: OAuth, results: Array[bool]) -> void:
	results.append(await oauth.login(true))


## Regression test: the timeout skipped a login whenever the token was valid, so a forced login
## (new scopes) waited for the browser forever and blocked every later login.
func test_a_forced_login_times_out_and_keeps_the_valid_token() -> void:
	var oauth: OAuth = _make_oauth(OAuth.AuthorizationFlow.AUTHORIZATION_CODE_FLOW)
	oauth._setup_nodes()
	oauth._login_timeout_timer.wait_time = 0.2
	var token: OAuthToken = oauth.token_handler.token
	token._expire_date = roundi(Time.get_unix_time_from_system()) + 3600
	var results: Array[bool] = []

	_force_login(oauth, results)
	await wait_until(func() -> bool: return not results.is_empty(), LOGIN_TIMEOUT)

	assert_eq(results, [true] as Array[bool], "the login returned with the old token")
	assert_false(oauth.login_in_process, "a later login is not blocked")
	assert_push_error_count(0)


## Regression test: a login left its handlers on the cancellation token, so cancelling it
## later stopped the redirect server and aborted whatever login ran then.
func test_a_finished_login_lets_go_of_its_cancellation_token() -> void:
	var oauth: OAuth = _make_oauth(OAuth.AuthorizationFlow.AUTHORIZATION_CODE_FLOW)
	oauth._setup_nodes()
	oauth._login_timeout_timer.wait_time = 0.2
	var cancellation: TwitchAuthCancellationToken = TwitchAuthCancellationToken.new()
	var results: Array[bool] = []

	_login(oauth, cancellation, results)
	await wait_until(func() -> bool: return not results.is_empty(), LOGIN_TIMEOUT)

	assert_eq(results, [false] as Array[bool], "test setup: the login timed out")
	assert_eq(cancellation.cancelled.get_connections().size(), 0, "nothing left connected")

## Whoever waits for the token to get authorized has to learn that the login failed.
func test_a_failed_login_tells_the_token() -> void:
	var oauth: OAuth = _make_oauth(OAuth.AuthorizationFlow.AUTHORIZATION_CODE_FLOW)
	watch_signals(oauth.token_handler.token)
	var cancellation: TwitchAuthCancellationToken = TwitchAuthCancellationToken.new()
	var results: Array[bool] = []
	_login(oauth, cancellation, results)

	cancellation.cancel()
	await wait_until(func() -> bool: return not results.is_empty(), LOGIN_TIMEOUT)

	assert_signal_emitted(oauth.token_handler.token, "authorization_failed")

#endregion
