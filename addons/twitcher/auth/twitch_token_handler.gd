@icon("res://addons/twitcher/assets/auth-icon.svg")
@tool
extends OAuthTokenHandler

class_name TwitchTokenHandler

const VALIDATION_URL: String = "https://id.twitch.tv/oauth2/validate"
## The only answer of the validation endpoint that proves a token is invalid. Anything else
## (offline, timeout, 5xx) says nothing about the token and must not log the user out.
const HTTP_UNAUTHORIZED: int = 401
## Twitch asks apps to validate their tokens on start and every hour after, see
## https://dev.twitch.tv/docs/authentication/validate-tokens/
const VALIDATION_INTERVAL_SECONDS: float = 3600.0

## Validates the token every [constant VALIDATION_INTERVAL_SECONDS].
var _validation_timer: Timer


## The timer that triggers the hourly validation. It keeps running while the game is paused or
## slowed down, Twitch counts real time.
static func create_validation_timer() -> Timer:
	var timer: Timer = Timer.new()
	timer.name = "ValidationTimer"
	timer.wait_time = VALIDATION_INTERVAL_SECONDS
	timer.ignore_time_scale = true
	timer.process_mode = Node.PROCESS_MODE_ALWAYS
	return timer


func _ready() -> void:
	super._ready()
	_validation_timer = create_validation_timer()
	_validation_timer.timeout.connect(validate_token)
	add_child(_validation_timer)
	_validation_timer.start()
	validate_token()


## Cales the validation endpoint of Twitch to make sure that the token is still valid and get more information about it
func validate_token(access_token: String = "") -> BufferedHTTPClient.ResponseData:
	if access_token == "":
		access_token = await get_access_token()
	if access_token == "":
		return null
	access_token = access_token.trim_prefix(OAuth.DEBUGGER_PROTECTION)

	var validation_request = _http_client.request(VALIDATION_URL, HTTPClient.METHOD_GET, {
		"Authorization": "OAuth %s" % access_token
	}, "")
	var response: BufferedHTTPClient.ResponseData = await _http_client.wait_for_request(validation_request)
	if response.response_code == HTTP_UNAUTHORIZED:
		await _on_validation_rejected(access_token, response)
		return response
	if response.response_code != 200:
		logInfo("Token (%s) couldn't be validated (HTTP %s), keeping it." % [
				token, response.response_code])
		return response

	var response_string: String = response.response_data.get_string_from_utf8();
	var response_data: Variant = JSON.parse_string(response_string);
	if response_data.has("expires_in") and response_data["expires_in"] <= 0:
		logInfo("Token is nearing expiration! Refreshing. (%s)" % token)
		refresh_tokens()
	return response


## Twitch rejected [param access_token]. When it's the current token and a refresh token can
## still get a new one, it gets refreshed: a refresh that Twitch refuses for good invalidates the
## token and asks for a login, one that fails for now gets retried. Removing the tokens right
## away logged users out after a temporary refresh failure, when only the access token had
## expired.[br]
## Every other rejected token removes the tokens and asks for a login, like a token that the
## implicit flow got and validated for its expiry.
func _on_validation_rejected(access_token: String,
		response: BufferedHTTPClient.ResponseData) -> void:
	if _can_refresh(access_token):
		logInfo("Token (%s) got rejected by the validation, refreshing it." % token)
		token.mark_expired()
		await refresh_tokens()
		return
	logInfo("Token (%s) is not valid anymore. Tokens got reset please reauthenticate! "
			% token + "Twitch: %s" % response.response_data.get_string_from_utf8())
	token.remove_tokens()
	unauthenticated.emit()


func _can_refresh(access_token: String) -> bool:
	return token != null and token.has_refresh_token() \
			and token.get_access_token() == access_token


func revoke_token() -> void:
	var request = _http_client.request("https://id.twitch.tv/oauth2/revoke", HTTPClient.METHOD_POST,
		{ "Content-Type": "application/x-www-form-urlencoded" },
		"client_id=%s&token=%s" % [oauth_setting.client_id, token.get_access_token()])
	var response: BufferedHTTPClient.ResponseData = await _http_client.wait_for_request(request)
	if response.error:
		var response_message = response.response_data.get_string_from_utf8()
		logError("Couldn't revoke Token cause of: %s" % response_message)
	token.remove_tokens()
