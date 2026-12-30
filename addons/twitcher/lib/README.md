Because Godot doesn't have a good system to handle dependencies and
I want to have standalone modules that could be technically their own plugins.

Requirements:
twitcher requires http, oOuch, logfami, backoff
oOuch requires http, backoff
http requires backoff
backoff requires nothing
logfami requires nothing
