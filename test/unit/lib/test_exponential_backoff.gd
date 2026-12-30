## Tests for [ExponentialBackoff].
extends TwitcherTest

const LIBRARY_ROOT: String = "res://addons/twitcher/lib/backoff/"


func test_the_delay_doubles_with_every_failure(params: Array = use_parameters([
		[0, 1.5],
		[1, 3.0],
		[2, 6.0],
		[4, 24.0],
	])) -> void:
	assert_eq(ExponentialBackoff.get_delay(1.5, 60.0, params[0]), params[1])


## 5000 doublings exceed what a float can hold.
func test_the_delay_is_capped(params: Variant = use_parameters([6, 100, 5000])) -> void:
	var failures: int = params
	assert_eq(ExponentialBackoff.get_delay(1.0, 60.0, failures), 60.0)


func test_a_base_above_the_limit_is_capped() -> void:
	assert_eq(ExponentialBackoff.get_delay(10.0, 0.5, 0), 0.5)


func test_negative_failures_count_as_none() -> void:
	assert_eq(ExponentialBackoff.get_delay(2.0, 60.0, -1), 2.0)


func test_the_library_does_not_reference_twitcher() -> void:
	var regex: RegEx = RegEx.create_from_string("(?i)twitch")
	for file: String in DirAccess.get_files_at(LIBRARY_ROOT):
		if file.get_extension() == "gd":
			var source: String = FileAccess.get_file_as_string(LIBRARY_ROOT.path_join(file))
			assert_null(regex.search(source), "%s mentions Twitcher" % file)
