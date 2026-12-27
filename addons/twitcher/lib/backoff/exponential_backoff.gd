@tool
class_name ExponentialBackoff
extends RefCounted
## Calculates how long to wait before something that failed is tried again.
##
## The delay doubles with every failed attempt up to a limit, so a long outage neither hammers
## the server nor pushes the next attempt hours into the future.


## Seconds to wait after [param failures] earlier failed attempts: [param base_delay] for none,
## then doubled for each, but never more than [param max_delay].
static func get_delay(base_delay: float, max_delay: float, failures: int) -> float:
	return minf(base_delay * pow(2.0, maxi(failures, 0)), max_delay)
