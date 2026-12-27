@icon("./security-icon.svg")
@tool
extends Node

class_name OAuthTokenHandler

const OAuthHTTPClient = preload("res://addons/twitcher/lib/http/buffered_http_client.gd")
const OAuthDeviceCodeResponse = preload("./oauth_device_code_response.gd")

## Handles refreshing and resolving access and refresh tokens.

const HEADERS: Dictionary[Variant, Variant] = {
	"Accept": "*/*",
	"Content-Type": "application/x-www-form-urlencoded"
}
const SECONDS_TO_CHECK_EARLIER: int = 60
## Seconds until a refresh that failed without invalidating the token is tried again. Doubles
## with every further failure, up to [constant MAX_REFRESH_RETRY_SECONDS].
const REFRESH_RETRY_BASE_SECONDS: float = 30.0
## Upper bound of the wait between two attempts to refresh a token.
const MAX_REFRESH_RETRY_SECONDS: float = 300.0
## Least time between new tokens (or asking for a login) and the next automatic refresh, so a
## server that keeps rejecting fresh tokens doesn't make the handler hammer the token endpoint.
const REFRESH_COOLDOWN_SECONDS: float = 60.0

## Called when new access token is available
signal token_resolved(tokens: OAuthToken)

## Called when token can't be refreshed cause auth was removed or refresh token expired
signal unauthenticated()

## Where to get the tokens from
@export var oauth_setting: OAuthSetting

## Holds the current set of tokens
@export var token: OAuthToken: set = _update_token

## Client to request new tokens
var _http_client : OAuthHTTPClient

## Timer to refresh tokens. Fires once, every refresh schedules the next one.
var _expiration_check_timer: Timer
## Refreshes that failed in a row, for the delay of the next attempt.
var _failed_refreshes: int = 0
## [method Time.get_ticks_msec] until which rejected or expired tokens don't trigger a refresh.
## Calling [method refresh_tokens] directly, like a login does, ignores it.
var _refresh_blocked_until_msec: int = 0


## The timer that triggers the refreshes. It fires once, a repeating timer would wait the whole
## lifetime of the old token again after a failed refresh.
static func create_expiration_check_timer() -> Timer:
	var timer: Timer = Timer.new()
	timer.name = "ExpirationCheck"
	timer.one_shot = true
	timer.ignore_time_scale = true
	timer.process_mode = Node.PROCESS_MODE_ALWAYS
	return timer


## Seconds until a refresh is tried again after [param failures] refreshes failed in a row.
static func get_refresh_retry_delay(failures: int) -> float:
	return ExponentialBackoff.get_delay(
			REFRESH_RETRY_BASE_SECONDS, MAX_REFRESH_RETRY_SECONDS, failures - 1)


func _ready() -> void:
	# A client set before entering the tree stays, tests put a fake one there.
	if _http_client == null:
		_http_client = OAuthHTTPClient.new()
		_http_client.name = "OAuthTokenClient"
		add_child(_http_client)

	_expiration_check_timer = create_expiration_check_timer()
	_expiration_check_timer.timeout.connect(refresh_tokens)
	add_child(_expiration_check_timer)
	token.load_tokens()


func _enter_tree() -> void:
	if token and not token.changed.is_connected(update_expiration_check):
		token.changed.connect(update_expiration_check)


func _exit_tree() -> void:
	if token and token.changed.is_connected(update_expiration_check):
		token.changed.disconnect(update_expiration_check)


func _update_token(val: OAuthToken) -> void:
	if token and is_inside_tree() and token.changed.is_connected(update_expiration_check):
		token.changed.disconnect(update_expiration_check)
	token = val
	update_configuration_warnings()
	if token and is_inside_tree():
		token.changed.connect(update_expiration_check)


func update_expiration_check() -> void:
	var current_time: float = Time.get_unix_time_from_system()
	var expiration: int = token.get_expiration()
	if expiration == 0:
		logDebug("Disable automate use of refresh token (%s)" % token)
		_expiration_check_timer.stop()
		return

	var wait_time: float = expiration - current_time - SECONDS_TO_CHECK_EARLIER
	if wait_time <= 0:
		logDebug("Token (%s) is already expired or expiring soon, triggering refresh" % token)
		_refresh_when_allowed()
		return

	_expiration_check_timer.start(wait_time)
	logDebug("token (%s) got updated next refresh in %s seconds" % [ token, roundf(_expiration_check_timer.wait_time)])


## Refreshes right away or, during a cooldown or the wait after a failed refresh, at its end.
func _refresh_when_allowed() -> void:
	_expiration_check_timer.stop()
	var blocked_msec: int = _refresh_blocked_until_msec - Time.get_ticks_msec()
	if blocked_msec <= 0:
		refresh_tokens()
	elif token.has_refresh_token():
		_expiration_check_timer.start(blocked_msec / 1000.0)


func _block_refresh(seconds: float) -> void:
	_refresh_blocked_until_msec = Time.get_ticks_msec() + ceili(seconds * 1000.0)


## Requests the tokens
func request_token(grant_type: String, auth_code: String = "") -> OAuthToken:
	if token and token.is_requesting:
		await token.request_finished
		return token

	if token: token.is_requesting = true
	logInfo("Request token (for %s) via '%s'" % [token, grant_type])
	var request_params: Array[String] = [
		"grant_type=%s" % grant_type,
		"client_id=%s" % oauth_setting.client_id,
		"client_secret=%s" % oauth_setting.get_client_secret()
	]

	if auth_code != "":
		request_params.append("code=%s" % auth_code)
	if grant_type == "authorization_code":
		request_params.append("&redirect_uri=%s" % oauth_setting.redirect_url)

	var request_body: String = "&".join(request_params)
	var request: BufferedHTTPClient.RequestData = _http_client.request(oauth_setting.token_url, \
		HTTPClient.METHOD_POST, HEADERS, request_body)
	await _handle_token_request(request)
	if token:
		token.is_requesting = false
		token.request_finished.emit()
	return token


func request_device_token(device_code_repsonse: OAuthDeviceCodeResponse, scopes: String, grant_type: String = "urn:ietf:params:oauth:grant-type:device_code") -> void:
	if token and token.is_requesting:
		await token.request_finished
		return
	if token: token.is_requesting = true
	logInfo("request token (for %s) via urn:ietf:params:oauth:grant-type:device_code" % token)
	var parameters: Array[String] = [
		"client_id=%s" % oauth_setting.client_id,
		"grant_type=%s" % grant_type,
		"device_code=%s" % device_code_repsonse.device_code,
		"scopes=%s" % scopes
	]

	var request_body: String = "&".join(parameters)

	# Time when the code is expired and we don't poll anymore
	var expire_data: float = Time.get_unix_time_from_system() + device_code_repsonse.expires_in

	while expire_data > Time.get_unix_time_from_system():
		var request: BufferedHTTPClient.RequestData = _http_client.request(oauth_setting.token_url, HTTPClient.METHOD_POST, HEADERS, request_body)
		var response = await _http_client.wait_for_request(request)
		var response_string: String = response.response_data.get_string_from_utf8()
		var response_data = JSON.parse_string(response_string)
		if response.response_code == 200:
			_update_tokens_from_response(response_data)
			if token:
				token.is_requesting = false
				token.request_finished.emit()
			return
		elif response.response_code == 400 && response_string.contains("authorization_pending"):
			# Awaits for this amount of time until retry
			await get_tree().create_timer(device_code_repsonse.interval, true, false, true).timeout
		elif response.response_code == 400:
			unauthenticated.emit()
			if token:
				token.is_requesting = false
				token.request_finished.emit()
			return

	# Handle Timeout
	unauthenticated.emit()
	if token:
		token.is_requesting = false
		token.request_finished.emit()


## Uses the refresh token if possible to refresh all tokens
func refresh_tokens() -> void:
	if not token.has_refresh_token():
		logDebug("%s has no refresh token can't refresh" % token)
		_block_refresh(REFRESH_COOLDOWN_SECONDS)
		unauthenticated.emit()
		_expiration_check_timer.stop()
		return

	if not oauth_setting.is_valid():
		logError("Try to refresh token (%s) but oauth settings are invalid. Can't refresh token." % token)
		_expiration_check_timer.stop()
		return

	if token and token.is_requesting:
		await token.request_finished
		return

	if token: token.is_requesting = true
	logInfo("use refresh (%s) token" % token)
	var request_body: String = "client_id=%s&client_secret=%s&refresh_token=%s&grant_type=refresh_token" % \
		[oauth_setting.client_id, oauth_setting.get_client_secret(), token.get_refresh_token()]
	var request: BufferedHTTPClient.RequestData = _http_client.request(oauth_setting.token_url, \
		HTTPClient.METHOD_POST, HEADERS, request_body)
	if await _handle_token_request(request):
		_failed_refreshes = 0
		logInfo("token (%s) got refreshed" % token)
	elif not token.has_refresh_token():
		_failed_refreshes = 0
		unauthenticated.emit()
	else:
		_failed_refreshes += 1
		var delay: float = get_refresh_retry_delay(_failed_refreshes)
		logInfo("Refresh of token (%s) failed, retrying in %s seconds." % [token, delay])
		_block_refresh(delay)
		_expiration_check_timer.start(delay)
	if token:
		token.is_requesting = false
		token.request_finished.emit()


## Gets information from the response and update values returns true when success otherwise false
func _handle_token_request(request: OAuthHTTPClient.RequestData) -> bool:
	var response = await _http_client.wait_for_request(request)
	logDebug("Handle token response for %s" % token)
	var response_string: String = response.response_data.get_string_from_utf8()

	if response.response_code == 200:
		var result: Dictionary = JSON.parse_string(response_string)
		_update_tokens_from_response(result)
		return true

	# Handle permanent authentication errors (e.g. invalid refresh token)
	if response.response_code == 400 or response.response_code == 401:
		var result = JSON.parse_string(response_string)
		if typeof(result) == TYPE_DICTIONARY and result.get("error", "") == "invalid_grant":
			logError("Token (%s) is permanently invalid. Invalidating token." % token)
			token.invalidate()
			return false

	logError("Token (for %s) could not be fetched. ResponseCode %s / Body %s" % [token, response.response_code, response_string])
	return false


func _update_tokens_from_response(result: Dictionary):
	var scopes: Array[String] = []
	for scope in result.get("scope", []): scopes.append(scope)
	var type: StringName = &""
	if oauth_setting.authorization_flow == OAuth.AuthorizationFlow.CLIENT_CREDENTIALS:
		type = OAuthToken.APP_ACCESS_TOKEN
	else:
		type = OAuthToken.USER_ACCESS_TOKEN
	var expire: int = result.get("expires_in", -1)
	logDebug("Received a token for (%s) it expires in %s" % [ token, expire ])
	update_tokens(result["access_token"], \
		result.get("refresh_token", ""), \
		expire, \
		scopes,
		type)


## Updates the token. Result is the response data of an token request.
func update_tokens(access_token: String, refresh_token: String = "", expires_in: int = -1, scopes: Array[String] = [], type: StringName = &""):
	_block_refresh(REFRESH_COOLDOWN_SECONDS)
	token.update_values(access_token.trim_prefix(OAuth.DEBUGGER_PROTECTION), refresh_token, expires_in, scopes, type)
	token_resolved.emit(token)
	logInfo("token (%s) resolved" % token)


func load_tokens() -> void:
	if not token._access_token:
		token.load_tokens()


func get_token_expiration() -> String:
	return Time.get_datetime_string_from_unix_time(token._expire_date)


## Checks if the token are valud
func is_token_valid() -> bool:
	return token.is_token_valid()


## Checks if the token is expired and can be refreshed
func token_needs_refresh() -> bool:
	return !token.is_token_valid() && token.has_refresh_token()


func get_access_token() -> String:
	if token_needs_refresh():
		await refresh_tokens()
	elif token and token.is_requesting:
		await token.request_finished

	return token.get_access_token()


func has_refresh_token() -> bool: return token.has_refresh_token()


func get_scopes() -> PackedStringArray: return token.get_scopes()


func _get_configuration_warnings() -> PackedStringArray:
	if not token:
		return ["A token needs to be configured."]
	return []

# === LOGGER ===
static var logger: Dictionary = {}


static func set_logger(error: Callable, info: Callable, debug: Callable) -> void:
	logger.debug = debug
	logger.info = info
	logger.error = error
	if LambdaLoggerCleanup.has_lambda([error, info, debug]):
		LambdaLoggerCleanup.remove_on_shutdown(OAuthTokenHandler._remove_lambda_loggers)


## Drops lambda loggers; Godot frees them before this static dictionary at shutdown.
static func _remove_lambda_loggers() -> void:
	LambdaLoggerCleanup.remove_lambdas(logger)


static func logDebug(text: String) -> void:
	if logger.has("debug"): logger.debug.call(text)


static func logInfo(text: String) -> void:
	if logger.has("info"): logger.info.call(text)


static func logError(text: String) -> void:
	if logger.has("error"): logger.error.call(text)
