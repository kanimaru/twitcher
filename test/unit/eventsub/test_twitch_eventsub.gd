## Tests for [TwitchEventsub].
##
## Subscribing appends to the subscription list, the request to Twitch waits for a
## session, so the list itself is observable without a connection.
##
## Everything about the connection runs against [WebsocketTestServer] instances
## on the loopback interface, which play Twitch by sending [EventsubMessages].
## Subscriptions go to a [FakeApi], so no HTTP request is sent.
extends TwitcherTest


## Answers every subscription with [member response_code] after [member answer_delay] seconds
## instead of asking Twitch. Created subscriptions get the ids [code]subscription-1[/code],
## [code]subscription-2[/code] and so on.
class FakeApi extends TwitchAPI:
	var response_code: int = 200
	var answer_delay: float = 0.0
	var subscribed_sessions: PackedStringArray = []
	var deleted_ids: PackedStringArray = []


	func create_eventsub_subscription(body: TwitchCreateEventSubSubscription.Body) \
			-> TwitchCreateEventSubSubscription.Response:
		subscribed_sessions.append(body.transport.session_id)
		var response: BufferedHTTPClient.ResponseData = BufferedHTTPClient.ResponseData.new()
		if answer_delay > 0.0:
			var tree: SceneTree = Engine.get_main_loop()
			await tree.create_timer(answer_delay).timeout
		response.response_code = response_code
		if response_code == 200:
			var created: Dictionary = {"data": [
				{"id": "subscription-%d" % subscribed_sessions.size()},
			]}
			response.response_data = JSON.stringify(created).to_utf8_buffer()
		var result: TwitchCreateEventSubSubscription.Response = \
				TwitchCreateEventSubSubscription.Response.new()
		result.response = response
		return result


	func delete_eventsub_subscription(id: String) -> BufferedHTTPClient.ResponseData:
		deleted_ids.append(id)
		var response: BufferedHTTPClient.ResponseData = BufferedHTTPClient.ResponseData.new()
		response.response_code = 204
		return response

## Upper bound for anything that needs the network, generous for slow CI runners.
const TIMEOUT: float = 3.0

const FOLLOW_CONDITION: Dictionary = {
	&"broadcaster_user_id": "123",
	&"moderator_user_id": "456",
}

## [keepalive timeout announced by Twitch, silence in ms, timed out]
const KEEPALIVE_PARAMS: Array = [
	[10, 15000, false],
	[10, 15001, true],
	[30, 45000, false],
	[30, 45001, true],
	# Below the lower bound of 10 s.
	[1, 14000, false],
	[1, 15001, true],
]


## Adds the eventsub to [param parent], or to the test when there is none.
func _make_eventsub(parent: Node = null) -> TwitchEventsub:
	if parent == null:
		return add_child_autofree(TwitchEventsub.new())
	var eventsub: TwitchEventsub = autofree(TwitchEventsub.new())
	parent.add_child(eventsub)
	return eventsub


func _make_server() -> WebsocketTestServer:
	var server: WebsocketTestServer = add_child_autofree(WebsocketTestServer.new())
	server.start()
	return server


## An eventsub connected to [param server] with the session [code]first[/code].
func _make_connected_eventsub(
		server: WebsocketTestServer, parent: Node = null) -> TwitchEventsub:
	var eventsub: TwitchEventsub = _make_eventsub(parent)
	eventsub.eventsub_live_server_url = server.url()
	eventsub.get_client().reconnect_base_delay = 0.0
	eventsub.open_connection()
	assert_true(await _await_peers(server, 1), "test setup: the eventsub has to connect")
	server.broadcast(EventsubMessages.welcome("first"))
	assert_true(await _await_session(eventsub, "first"), "test setup: no session")
	return eventsub


func _await_peers(server: WebsocketTestServer, count: int) -> bool:
	return await wait_until(func() -> bool: return server.open_peers().size() == count, TIMEOUT)


func _await_session(eventsub: TwitchEventsub, session_id: String) -> bool:
	return await wait_until(func() -> bool:
		return eventsub.session != null and eventsub.session.id == session_id, TIMEOUT)


## A URL whose connection fails right away. A refused loopback port isn't used: on Windows
## Godot needs about 30 s to give up on it. [code].invalid[/code] never resolves (RFC 2606).
func _dead_url() -> String:
	return "ws://dead.invalid:80"


func _subscribe_follows(eventsub: TwitchEventsub, count: int) -> void:
	for index: int in count:
		var condition: Dictionary = FOLLOW_CONDITION.duplicate()
		condition[&"broadcaster_user_id"] = str(index)
		eventsub.subscribe(TwitchEventsubConfig.create(
				TwitchEventsubDefinition.CHANNEL_FOLLOW, condition))


#region Unsetup

## Regression test: [method TwitchEventsub.do_unsetup] iterated the subscription
## list while [method TwitchEventsub.unsubscribe] erased from it, so every second
## subscription was skipped and stayed active at Twitch after logging out.
func test_unsetup_unsubscribes_every_subscription() -> void:
	var eventsub: TwitchEventsub = _make_eventsub()
	_subscribe_follows(eventsub, 4)

	eventsub.do_unsetup()

	assert_eq(eventsub.get_subscriptions().size(), 0,
		"every subscription has to be removed, not every second one")

#endregion


#region Server URLs

## Regression test: the URLs were copied to the clients in [code]_init[/code]
## only. Exported values are assigned afterwards, so a proxy configured in the
## inspector was never used.
func test_the_live_server_url_is_applied_to_the_client() -> void:
	var eventsub: TwitchEventsub = _make_eventsub()

	eventsub.eventsub_live_server_url = "ws://127.0.0.1:1/proxy"

	assert_eq(eventsub.get_client().connection_url, "ws://127.0.0.1:1/proxy")


func test_the_test_server_url_is_applied_to_the_test_client() -> void:
	var eventsub: TwitchEventsub = _make_eventsub()

	eventsub.eventsub_test_server_url = "ws://127.0.0.1:2/cli"

	assert_eq(eventsub.get_test_client().connection_url, "ws://127.0.0.1:2/cli")


func test_a_url_from_a_scene_file_is_applied_to_the_client() -> void:
	var scene: PackedScene = PackedScene.new()
	var original: TwitchEventsub = autofree(TwitchEventsub.new())
	original.eventsub_live_server_url = "ws://127.0.0.1:3/scene"
	scene.pack(original)

	var loaded: TwitchEventsub = add_child_autofree(scene.instantiate())

	assert_eq(loaded.get_client().connection_url, "ws://127.0.0.1:3/scene")

#endregion


#region Reconnect handover

func test_a_reconnect_moves_the_session_to_the_new_server() -> void:
	var old_server: WebsocketTestServer = _make_server()
	var new_server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(old_server)
	var old_client: WebsocketClient = eventsub.get_client()
	# Lambdas must not capture the client itself, they complain once it got freed.
	var old_id: int = old_client.get_instance_id()

	old_server.broadcast(EventsubMessages.reconnect("first", new_server.url()))
	assert_true(await _await_peers(new_server, 1), "the reconnect URL has to be opened")
	new_server.broadcast(EventsubMessages.welcome("second"))

	assert_true(await _await_session(eventsub, "second"), "the new session has to take over")
	assert_ne(eventsub.get_client().get_instance_id(), old_id,
			"the new connection is the current one now")
	var is_freed: Callable = func() -> bool: return not is_instance_id_valid(old_id)
	assert_true(await wait_until(is_freed, TIMEOUT), "the replaced client has to be freed")


## The reconnect URL is only valid for this one handover, a later reconnect has
## to start over at the live server.
func test_the_new_connection_reconnects_to_the_live_server() -> void:
	var old_server: WebsocketTestServer = _make_server()
	var new_server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(old_server)

	old_server.broadcast(EventsubMessages.reconnect("first", new_server.url()))
	assert_true(await _await_peers(new_server, 1))
	new_server.broadcast(EventsubMessages.welcome("second"))
	assert_true(await _await_session(eventsub, "second"))

	assert_eq(eventsub.get_client().connection_url, old_server.url())


## Regression test: the handover waited for [signal TwitchEventsub.session_id_received],
## which any welcome emits. A welcome on the old connection completed it and
## swapped to a connection that had no session yet.
func test_a_welcome_on_the_old_connection_does_not_complete_the_handover() -> void:
	var old_server: WebsocketTestServer = _make_server()
	var new_server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(old_server)
	var old_client: WebsocketClient = eventsub.get_client()
	old_server.broadcast(EventsubMessages.reconnect("first", new_server.url()))
	assert_true(await _await_peers(new_server, 1))

	old_server.broadcast(EventsubMessages.welcome("stale"))
	await wait_process_frames(10)

	assert_eq(eventsub.session.id, "first", "the old connection can't start a new session")
	assert_eq(eventsub.get_client(), old_client, "the handover is still waiting")


func test_a_failed_handover_keeps_the_current_connection() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)
	var client: WebsocketClient = eventsub.get_client()

	server.broadcast(EventsubMessages.reconnect("first", _dead_url()))

	var is_dropped: Callable = func() -> bool: return eventsub._swap_over_client == null
	assert_true(await wait_until(is_dropped, TIMEOUT),
			"the handover has to be dropped when its connection fails")
	assert_eq(eventsub.get_client(), client)
	assert_true(client.is_open, "the current connection is still fine")
	assert_eq(eventsub.session.id, "first")


func test_closing_drops_a_pending_handover() -> void:
	var old_server: WebsocketTestServer = _make_server()
	var new_server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(old_server)
	old_server.broadcast(EventsubMessages.reconnect("first", new_server.url()))
	assert_true(await _await_peers(new_server, 1))

	eventsub.close_connection()

	assert_null(eventsub._swap_over_client)
	assert_true(await _await_peers(new_server, 0), "the handover connection has to be closed")


func test_frames_of_a_replaced_client_are_ignored() -> void:
	var eventsub: TwitchEventsub = _make_eventsub()
	var replaced: WebsocketClient = autofree(WebsocketClient.new())
	watch_signals(eventsub)

	eventsub._data_received(EventsubMessages.keepalive().to_utf8_buffer(), replaced)

	assert_signal_not_emitted(eventsub, "message_received")

#endregion


#region Keepalive watchdog

func _session(keepalive_timeout_seconds: int) -> TwitchEventsub.Session:
	return TwitchEventsub.Session.new({
		"id": "session",
		"status": "connected",
		"keepalive_timeout_seconds": keepalive_timeout_seconds,
		"reconnect_url": null,
		"connected_at": "",
	})


func test_keepalive_times_out_after_the_announced_timeout_and_grace(
		params: Array = use_parameters(KEEPALIVE_PARAMS)) -> void:
	var eventsub: TwitchEventsub = _make_eventsub()
	eventsub.session = _session(params[0])
	eventsub.last_keepalive = 1000

	assert_eq(eventsub._keepalive_timed_out(1000 + params[1]), params[2],
			"%s s keepalive after %s ms silence" % [params[0], params[1]])


## Regression test: [member TwitchEventsub.last_keepalive] was recorded but never
## checked. A connection that died without a close (sleep, network switch) left
## the socket open on our side and the eventsub silently stopped receiving.
func test_a_silent_connection_gets_replaced() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)

	eventsub._check_keepalive(eventsub.last_keepalive + 15001)

	assert_true(eventsub.get_client().is_closed, "a dead peer can't answer a close handshake")
	assert_null(eventsub.session, "the session of the dead connection is gone")
	var reconnected: Callable = func() -> bool:
		return server.peers.size() == 2 and server.open_peers().size() == 1
	assert_true(await wait_until(reconnected, TIMEOUT), "the eventsub has to reconnect")


func test_a_quiet_connection_within_the_grace_stays() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)

	eventsub._check_keepalive(eventsub.last_keepalive + 15000)

	assert_true(eventsub.get_client().is_open)
	assert_eq(eventsub.session.id, "first")


func test_a_closed_eventsub_is_not_reconnected_by_the_watchdog() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)
	var last_keepalive: int = eventsub.last_keepalive

	eventsub.close_connection()
	eventsub._check_keepalive(last_keepalive + 60000)

	assert_false(eventsub.get_client().auto_reconnect, "closing on purpose has to stick")


func test_a_keepalive_resets_the_clock() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)
	eventsub.last_keepalive = 1

	server.broadcast(EventsubMessages.keepalive())

	assert_true(await wait_until(func() -> bool: return eventsub.last_keepalive > 1, TIMEOUT))


## Regression test: duplicates returned before the clock was reset, although
## they prove just as well that the connection is alive.
func test_a_duplicate_frame_resets_the_clock_too() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)
	server.broadcast(EventsubMessages.keepalive("duplicate"))
	assert_true(await wait_until(func() -> bool:
		return eventsub._seen_messages.has("duplicate"), TIMEOUT))
	eventsub.last_keepalive = 1

	server.broadcast(EventsubMessages.keepalive("duplicate"))

	assert_true(await wait_until(func() -> bool: return eventsub.last_keepalive > 1, TIMEOUT))


func test_the_clients_read_before_the_watchdog_runs() -> void:
	var eventsub: TwitchEventsub = _make_eventsub()

	assert_lt(eventsub.get_client().process_priority, eventsub.process_priority,
			"lower priorities process first within a frame")

#endregion


#region Lifecycle

## Regression test: closing skipped clients that were already closed, but a
## closed client can still be waiting for its next reconnect attempt. It kept
## reconnecting after the eventsub got closed.
func test_closing_stops_a_pending_reconnect() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = _make_eventsub()
	eventsub.eventsub_live_server_url = server.url()
	eventsub.get_client().reconnect_base_delay = 30.0
	eventsub.open_connection()
	assert_true(eventsub.get_client().is_closed, "test setup: the attempt has to wait")

	eventsub.close_connection()

	assert_false(eventsub.get_client().auto_reconnect, "the client must not reconnect")
	assert_false(eventsub.get_client()._is_already_connecting, "the pending attempt has to end")


func test_leaving_the_tree_ends_the_session() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)

	remove_child(eventsub)

	assert_null(eventsub.session, "a detached eventsub has no connection to a session")
	add_child(eventsub)


func test_a_reattached_eventsub_reconnects() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)

	remove_child(eventsub)
	add_child(eventsub)

	var reconnected: Callable = func() -> bool:
		return server.peers.size() == 2 and server.open_peers().size() == 1
	assert_true(await wait_until(reconnected, TIMEOUT), "the eventsub has to reconnect")
	server.broadcast(EventsubMessages.welcome("again"))
	assert_true(await _await_session(eventsub, "again"), "a new session has to start")


## Regression test: the clients are created in [code]_init[/code] and only
## become children in [code]_ready[/code], so an eventsub that never entered the
## tree leaked both of them.
func test_freeing_an_eventsub_outside_the_tree_frees_its_clients() -> void:
	var eventsub: TwitchEventsub = TwitchEventsub.new()
	var client_id: int = eventsub.get_client().get_instance_id()
	var test_client_id: int = eventsub.get_test_client().get_instance_id()

	eventsub.free()

	assert_false(is_instance_id_valid(client_id), "the client leaked")
	assert_false(is_instance_id_valid(test_client_id), "the test client leaked")


func test_freeing_an_eventsub_whose_test_client_is_gone_is_fine() -> void:
	var eventsub: TwitchEventsub = TwitchEventsub.new()
	eventsub.get_test_client().free()

	eventsub.free()

	pass_test("freeing must not touch the freed test client")

#endregion


#region Duplicates

func test_a_duplicate_message_is_processed_once() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)
	watch_signals(eventsub)

	server.broadcast(EventsubMessages.keepalive("twice"))
	server.broadcast(EventsubMessages.keepalive("twice"))
	server.broadcast(EventsubMessages.keepalive("other"))
	assert_true(await wait_until(func() -> bool:
		return eventsub._seen_messages.has("other"), TIMEOUT))

	assert_signal_emit_count(eventsub, "message_received", 2, "the duplicate has to be dropped")


func test_the_duplicate_window_follows_the_setting() -> void:
	var eventsub: TwitchEventsub = _make_eventsub()

	eventsub.ignore_message_eventsub_in_seconds = 5

	assert_eq(eventsub._seen_messages.window_msec, 5000)

#endregion


#region Pause

## Pausing the game must not cost the session. Twitch drops a connection that
## doesn't answer its pings, and an eventsub that pauses with the game misses
## everything in the meantime.
func test_a_paused_game_keeps_the_session_and_its_events() -> void:
	var server: WebsocketTestServer = _make_server()
	server.heartbeat_interval = 0.05
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server, add_pausable_root())

	get_tree().paused = true
	await wait_seconds(0.5)
	server.broadcast(EventsubMessages.keepalive("while paused"))

	assert_true(await wait_until(func() -> bool:
		return eventsub._seen_messages.has("while paused"), TIMEOUT),
			"messages have to arrive while the game is paused")
	assert_eq(server.peers.size(), 1, "the connection must not have been dropped")
	assert_eq(eventsub.session.id, "first")

#endregion


#region Subscriptions

## An eventsub connected to [param server] that subscribes through a [FakeApi] answering with
## [param response_code] and retries right away.
func _make_subscribing_eventsub(
		server: WebsocketTestServer, response_code: int) -> TwitchEventsub:
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)
	var api: FakeApi = autofree(FakeApi.new())
	api.response_code = response_code
	api.token = OAuthToken.new()
	eventsub.api = api
	eventsub.subscribe_retry_base_delay = 0.01
	eventsub.max_subscribe_retry_delay = 0.01
	return eventsub


func _api(eventsub: TwitchEventsub) -> FakeApi:
	return eventsub.api as FakeApi


func _subscriptions_sent(eventsub: TwitchEventsub) -> int:
	return _api(eventsub).subscribed_sessions.size()


func _await_sent(eventsub: TwitchEventsub, count: int) -> bool:
	return await wait_until(func() -> bool: return _subscriptions_sent(eventsub) >= count, TIMEOUT)


func _await_created(eventsub: TwitchEventsub, count: int) -> bool:
	return await wait_until(func() -> bool:
		return get_signal_emit_count(eventsub, "subscription_created") >= count, TIMEOUT)


## Gives the access token a new value, which is what a refresh or a login does.
func _authorize(eventsub: TwitchEventsub) -> void:
	_api(eventsub).token._access_token = "new %d" % Time.get_ticks_usec()


func test_a_subscription_is_sent_once_the_session_started() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 200)
	watch_signals(eventsub)

	_subscribe_follows(eventsub, 1)

	assert_true(await _await_created(eventsub, 1))
	assert_true(eventsub.is_listening(eventsub.get_subscriptions()[0]))
	assert_eq(eventsub.get_subscriptions()[0].id, "subscription-1")


## Regression test: [method TwitchService.setup] returns on session_id_received, so a scene
## subscribes while the signal is emitted. The session forgot that request right after and sent
## it again, which Twitch refused with "subscription already exists".
func test_subscribing_once_the_session_is_received_sends_one_request() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 200)
	_api(eventsub).answer_delay = 0.05
	eventsub.session_id_received.connect(
			func(_id: String) -> void: _subscribe_follows(eventsub, 1), CONNECT_ONE_SHOT)
	watch_signals(eventsub)

	server.broadcast(EventsubMessages.welcome("second"))

	assert_true(await _await_created(eventsub, 1))
	await wait_seconds(0.1)
	assert_eq(_api(eventsub).subscribed_sessions, PackedStringArray(["second"]))
	assert_true(eventsub.is_listening(eventsub.get_subscriptions()[0]))


func test_nothing_is_listening_without_a_session() -> void:
	var eventsub: TwitchEventsub = _make_eventsub()
	_subscribe_follows(eventsub, 1)

	assert_false(eventsub.is_listening(eventsub.get_subscriptions()[0]))


func test_a_new_session_subscribes_to_everything_again() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 200)
	watch_signals(eventsub)
	_subscribe_follows(eventsub, 2)
	assert_true(await _await_created(eventsub, 2))

	server.broadcast(EventsubMessages.welcome("second"))

	assert_true(await _await_created(eventsub, 4))
	assert_eq(_api(eventsub).subscribed_sessions,
			PackedStringArray(["first", "first", "second", "second"]))


## Twitch moves the subscriptions to the new connection of a handover, subscribing again
## would duplicate them.
func test_a_handover_keeps_the_subscriptions() -> void:
	var old_server: WebsocketTestServer = _make_server()
	var new_server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(old_server, 200)
	watch_signals(eventsub)
	_subscribe_follows(eventsub, 1)
	assert_true(await _await_created(eventsub, 1))

	old_server.broadcast(EventsubMessages.reconnect("first", new_server.url()))
	assert_true(await _await_peers(new_server, 1))
	new_server.broadcast(EventsubMessages.welcome("first"))
	assert_true(await wait_until(func() -> bool:
		return eventsub.get_client().connection_url == old_server.url(), TIMEOUT))
	await wait_seconds(0.1)

	assert_eq(_subscriptions_sent(eventsub), 1)
	assert_true(eventsub.is_listening(eventsub.get_subscriptions()[0]))


func _capture_logs() -> LogCapture:
	TwitchLoggerManager.clear_handlers()
	var capture: LogCapture = LogCapture.new()
	TwitchLoggerManager.add_handler(capture.handle, LogfamiLevel.Severity.INFO)
	return capture


func test_subscribing_without_a_session_says_why_nothing_happens() -> void:
	var eventsub: TwitchEventsub = _make_eventsub()
	var capture: LogCapture = _capture_logs()

	_subscribe_follows(eventsub, 1)

	assert_has(capture.bodies(), TwitchEventsub.LOG_NO_SESSION)


func test_subscribing_without_an_api_says_why_nothing_happens() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)
	eventsub.api = null
	var capture: LogCapture = _capture_logs()

	_subscribe_follows(eventsub, 1)

	assert_has(capture.bodies(), TwitchEventsub.LOG_NO_API)


func test_nothing_to_subscribe_logs_no_reason() -> void:
	var eventsub: TwitchEventsub = _make_eventsub()
	var capture: LogCapture = _capture_logs()

	eventsub._sync_subscriptions()

	assert_does_not_have(capture.bodies(), TwitchEventsub.LOG_NO_SESSION)


## Regression test: an answer that arrived after the session changed was taken for the new
## session, which then never subscribed it.
func test_an_answer_for_an_old_session_is_dropped() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 200)
	_api(eventsub).answer_delay = 0.2
	watch_signals(eventsub)
	_subscribe_follows(eventsub, 1)
	assert_true(await _await_sent(eventsub, 1))

	server.broadcast(EventsubMessages.welcome("second"))

	assert_true(await _await_created(eventsub, 1))
	await wait_seconds(0.3)
	assert_eq(get_signal_emit_count(eventsub, "subscription_created"), 1)
	assert_eq(_api(eventsub).subscribed_sessions, PackedStringArray(["first", "second"]))
	assert_eq(eventsub.get_subscriptions()[0].id, "subscription-2")


func test_unsubscribing_deletes_the_subscription_at_twitch() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 200)
	watch_signals(eventsub)
	_subscribe_follows(eventsub, 1)
	assert_true(await _await_created(eventsub, 1))
	var subscription: TwitchEventsubConfig = eventsub.get_subscriptions()[0]

	eventsub.unsubscribe(subscription)

	assert_eq(_api(eventsub).deleted_ids, PackedStringArray(["subscription-1"]))
	assert_false(eventsub.is_listening(subscription))


func test_a_subscription_removed_while_subscribing_gets_deleted() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 200)
	_api(eventsub).answer_delay = 0.1
	watch_signals(eventsub)
	_subscribe_follows(eventsub, 1)
	assert_true(await _await_sent(eventsub, 1))

	eventsub.unsubscribe(eventsub.get_subscriptions()[0])

	assert_true(await wait_until(func() -> bool:
		return _api(eventsub).deleted_ids.size() == 1, TIMEOUT))
	assert_signal_not_emitted(eventsub, "subscription_created")


func test_a_subscription_without_a_session_is_not_deleted() -> void:
	var eventsub: TwitchEventsub = _make_eventsub()
	var api: FakeApi = autofree(FakeApi.new())
	eventsub.api = api
	_subscribe_follows(eventsub, 1)

	eventsub.unsubscribe(eventsub.get_subscriptions()[0])

	assert_eq(api.deleted_ids.size(), 0, "Twitch never created it")


func test_a_revoked_subscription_is_subscribed_again() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 200)
	watch_signals(eventsub)
	_subscribe_follows(eventsub, 2)
	assert_true(await _await_created(eventsub, 2))

	server.broadcast(EventsubMessages.revocation("subscription-1", "first"))

	assert_true(await _await_created(eventsub, 3))
	await wait_seconds(0.1)
	assert_eq(_subscriptions_sent(eventsub), 3, "only the revoked one is subscribed again")

#endregion


#region Test server

## An eventsub with the session [code]live[/code] on [param live_server] and the session
## [code]test[/code] on [param test_server], subscribing through a [FakeApi].
func _make_eventsub_with_test_server(live_server: WebsocketTestServer,
		test_server: WebsocketTestServer) -> TwitchEventsub:
	var eventsub: TwitchEventsub = autofree(TwitchEventsub.new())
	eventsub.use_test_server = true
	eventsub.eventsub_live_server_url = live_server.url()
	eventsub.eventsub_test_server_url = test_server.url()
	var api: FakeApi = autofree(FakeApi.new())
	api.token = OAuthToken.new()
	eventsub.api = api
	add_child(eventsub)
	eventsub.get_client().reconnect_base_delay = 0.0
	eventsub.get_test_client().reconnect_base_delay = 0.0
	eventsub.open_connection()
	assert_true(await _await_peers(live_server, 1), "test setup: no live connection")
	assert_true(await _await_peers(test_server, 1), "test setup: no test connection")
	live_server.broadcast(EventsubMessages.welcome("live"))
	assert_true(await _await_session(eventsub, "live"), "test setup: no live session")
	return eventsub


## The test server only delivers what the Twitch CLI triggers. Subscribing to the Twitch API
## with its session would fail at Twitch, and subscribing again would duplicate the live ones.
func test_a_test_server_session_sends_no_subscriptions_to_the_twitch_api() -> void:
	var live_server: WebsocketTestServer = _make_server()
	var test_server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_eventsub_with_test_server(live_server, test_server)
	watch_signals(eventsub)
	_subscribe_follows(eventsub, 2)
	assert_true(await _await_created(eventsub, 2))

	test_server.broadcast(EventsubMessages.welcome("test"))
	assert_true(await wait_until(func() -> bool:
		return eventsub.test_session != null, TIMEOUT), "the test session has to arrive")
	await wait_seconds(0.1)

	assert_eq(_api(eventsub).subscribed_sessions, PackedStringArray(["live", "live"]))


func test_a_test_server_session_keeps_the_live_session() -> void:
	var live_server: WebsocketTestServer = _make_server()
	var test_server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_eventsub_with_test_server(live_server, test_server)
	watch_signals(eventsub)
	_subscribe_follows(eventsub, 1)
	assert_true(await _await_created(eventsub, 1))

	test_server.broadcast(EventsubMessages.welcome("test"))
	assert_true(await wait_until(func() -> bool:
		return eventsub.test_session != null, TIMEOUT))

	assert_eq(eventsub.session.id, "live")
	assert_eq(eventsub.test_session.id, "test")
	assert_signal_emitted_with_parameters(eventsub, "test_session_id_received", ["test"])
	assert_signal_not_emitted(eventsub, "session_id_received")
	assert_true(eventsub.is_listening(eventsub.get_subscriptions()[0]))


func test_a_closed_test_connection_ends_the_test_session() -> void:
	var live_server: WebsocketTestServer = _make_server()
	var test_server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_eventsub_with_test_server(live_server, test_server)
	test_server.broadcast(EventsubMessages.welcome("test"))
	assert_true(await wait_until(func() -> bool:
		return eventsub.test_session != null, TIMEOUT))

	test_server.stop()

	assert_true(await wait_until(func() -> bool:
		return eventsub.test_session == null, TIMEOUT))
	assert_eq(eventsub.session.id, "live")

#endregion


#region Failed subscriptions

## Regression test: a rejected token closed the connection on purpose, which also turned off
## its reconnects. After the token got refreshed nothing opened it again and no event arrived
## until the game restarted.
func test_a_rejected_token_keeps_the_connection() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 401)

	_subscribe_follows(eventsub, 1)
	await _await_sent(eventsub, 1)

	assert_true(eventsub.get_client().is_open)
	assert_true(eventsub.get_client().auto_reconnect, "a lost connection has to come back")


func test_a_rejected_token_is_retried_until_it_works() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 401)
	watch_signals(eventsub)

	_subscribe_follows(eventsub, 1)
	await _await_sent(eventsub, 3)
	_api(eventsub).response_code = 200

	assert_true(await _await_created(eventsub, 1))


func test_a_new_access_token_retries_right_away() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 401)
	eventsub.subscribe_retry_base_delay = 60.0
	eventsub.max_subscribe_retry_delay = 60.0
	watch_signals(eventsub)
	_subscribe_follows(eventsub, 1)
	assert_true(await _await_sent(eventsub, 1))
	_api(eventsub).response_code = 200

	_authorize(eventsub)

	assert_true(await _await_created(eventsub, 1), "a login must not wait for the retry")


func test_a_missing_scope_keeps_the_connection_and_is_not_retried() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 403)
	watch_signals(eventsub)

	_subscribe_follows(eventsub, 1)
	await wait_until(func() -> bool:
		return get_signal_emit_count(eventsub, "subscription_failed") == 1, TIMEOUT)
	await wait_seconds(0.1)

	assert_true(eventsub.get_client().is_open)
	assert_eq(_subscriptions_sent(eventsub), 1, "the user has to grant the scope first")


func test_a_missing_scope_is_tried_again_with_a_new_access_token() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 403)
	watch_signals(eventsub)
	_subscribe_follows(eventsub, 1)
	assert_true(await _await_sent(eventsub, 1))
	_api(eventsub).response_code = 200

	_authorize(eventsub)

	assert_true(await _await_created(eventsub, 1), "the login may have granted the scope")


func test_a_failure_reports_its_reason(params: Array = use_parameters([
		[401, "refused or misses a scope"],
		[403, "missing proper scopes"],
		[500, "Unknown error 500"],
	])) -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, params[0])
	watch_signals(eventsub)

	_subscribe_follows(eventsub, 1)
	await wait_until(func() -> bool:
		return get_signal_emit_count(eventsub, "subscription_failed") >= 1, TIMEOUT)

	var arguments: Array = get_signal_parameters(eventsub, "subscription_failed", 0)
	assert_string_contains(arguments[1], params[1])


## [response code, retried]
func test_only_failures_that_can_pass_are_retried(params: Array = use_parameters([
		[0, true],
		[401, true],
		[429, true],
		[500, true],
		[503, true],
		[400, false],
		[409, false],
	])) -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, params[0])

	_subscribe_follows(eventsub, 1)
	await wait_until(func() -> bool: return _subscriptions_sent(eventsub) >= 2, 0.3)

	assert_eq(_subscriptions_sent(eventsub) >= 2, params[1], "HTTP %s" % params[0])


func test_failed_subscriptions_share_one_retry() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 503)
	eventsub.subscribe_retry_base_delay = 0.2
	eventsub.max_subscribe_retry_delay = 0.2

	_subscribe_follows(eventsub, 3)
	assert_true(await _await_sent(eventsub, 3))
	assert_true(await _await_sent(eventsub, 6))

	var timers: Array[Node] = eventsub.find_children("*", "Timer", false, false)
	assert_eq(timers.size(), 1, "one timer for every failed subscription")


func test_a_retry_stops_when_the_session_changed() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 503)
	eventsub.subscribe_retry_base_delay = 0.2
	eventsub.max_subscribe_retry_delay = 0.2

	_subscribe_follows(eventsub, 1)
	await wait_until(func() -> bool: return _subscriptions_sent(eventsub) == 1, TIMEOUT)
	eventsub.session = null
	await wait_seconds(0.4)

	assert_eq(_subscriptions_sent(eventsub), 1, "a new session subscribes on its own")


func test_a_retry_stops_when_the_subscription_got_removed() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_subscribing_eventsub(server, 503)
	eventsub.subscribe_retry_base_delay = 0.2
	eventsub.max_subscribe_retry_delay = 0.2

	_subscribe_follows(eventsub, 1)
	await wait_until(func() -> bool: return _subscriptions_sent(eventsub) == 1, TIMEOUT)
	eventsub.unsubscribe(eventsub.get_subscriptions()[0])
	await wait_seconds(0.4)

	assert_eq(_subscriptions_sent(eventsub), 1)


func test_the_retry_delay_doubles_up_to_its_limit() -> void:
	var eventsub: TwitchEventsub = _make_eventsub()
	eventsub.subscribe_retry_base_delay = 2.0
	eventsub.max_subscribe_retry_delay = 60.0

	assert_eq(eventsub.get_subscribe_retry_delay(0), 2.0)
	assert_eq(eventsub.get_subscribe_retry_delay(3), 16.0)
	assert_eq(eventsub.get_subscribe_retry_delay(10), 60.0)


#region Refused subscriptions

static var _next_api_port: int = 48491


## A [TwitchAPI] against a loopback server that answers every request with [param status].
func _make_refusing_api(status: String) -> TwitchAPI:
	var port: int = _next_api_port
	_next_api_port += 1
	var server: HTTPServer = add_child_autofree(HTTPServer.create(port, "127.0.0.1"))
	server.request_received.connect(func(client: HTTPServer.Client) -> void:
		if client.peer.get_available_bytes() == 0:
			return
		client.peer.get_data(client.peer.get_available_bytes())
		server.send_response(client, status, "{\"message\":\"refused\"}".to_utf8_buffer()))
	server.start_listening()

	var api: TwitchAPI = TwitchAPI.new()
	api.token = OAuthToken.new()
	api.oauth_setting = OAuthSetting.new()
	api.api_host = "http://127.0.0.1:%d" % port
	add_child_autofree(api)
	return api


## Regression test: a forbidden subscription closed the whole connection, and with it every
## other subscription. Before the API returned on a 403 that code was never reached.
func test_a_forbidden_subscription_keeps_the_connection() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)
	eventsub.api = _make_refusing_api("403 Forbidden")
	watch_signals(eventsub)

	_subscribe_follows(eventsub, 1)
	await wait_for_signal(eventsub.subscription_failed, TIMEOUT)

	assert_signal_emitted(eventsub, "subscription_failed")
	assert_push_error_count(2)
	var is_closed: Callable = func() -> bool: return server.open_peers().is_empty()
	assert_false(await wait_until(is_closed, 1.0), "the connection stays open")


## An unauthorized subscription closed the whole connection with auto-reconnect off. The API
## refreshes the token and retries on its own, the other subscriptions keep running.
func test_an_unauthorized_subscription_keeps_the_connection() -> void:
	var server: WebsocketTestServer = _make_server()
	var eventsub: TwitchEventsub = await _make_connected_eventsub(server)
	eventsub.api = _make_refusing_api("401 Unauthorized")
	watch_signals(eventsub)

	_subscribe_follows(eventsub, 1)
	await wait_for_signal(eventsub.subscription_failed, TIMEOUT)

	assert_signal_emitted(eventsub, "subscription_failed")
	assert_push_error("refused")
	var is_closed: Callable = func() -> bool: return server.open_peers().is_empty()
	assert_false(await wait_until(is_closed, 1.0), "the connection stays open")

#endregion
