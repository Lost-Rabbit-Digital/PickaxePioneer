extends RefCounted
## The LRD Profiler Debugger's analysis helpers, all static and free of the scene tree, so they
## can be tested alone and run from [code]compare_reports.gd[/code]: how a hitch came on, hitches
## that come round on a beat, trends over a run (leaks and slowdowns), and comparing two
## [method LRDProfilerDebugger.session_stats] reports for a CI job.

## A run of hitches this regular (the spread of the gaps against their average) is on a beat.
const PERIOD_SPREAD := 0.15
## Hitches needed before a beat is looked for.
const PERIOD_HITCHES := 4
## Gaps shorter than this, in seconds, are a cluster of hitches, not a beat.
const PERIOD_MIN_SECONDS := 0.5

## The frames before a hitch got this much slower on average from their first third to their
## last for it to have [code]climbed[/code] rather than come [code]out of nowhere[/code].
const CLIMB_RATIO := 1.5

## What [method compare] lets go by default, as a fraction: 0.10 is 10% worse.
const DEFAULT_TOLERANCE := 0.10
## Changes smaller than this many ms are noise, whatever the fraction.
const NOISE_MS := 0.25
## A part this small in the base report isn't compared on its own.
const MIN_PART_MS := 0.5
## Hitches may go up by this many before it counts, on top of the fraction.
const HITCH_SLACK := 2


## How the frames in [param before] (oldest first, in ms) led up to a hitch:
## [code]"out of nowhere"[/code] when they were steady, [code]"climbed"[/code] when the last
## third was [constant CLIMB_RATIO] times slower than the first, or [code]""[/code] with too few
## frames to say.
static func lead_in(before: PackedFloat32Array) -> String:
	var third := before.size() / 3
	if third < 2:
		return ""
	var early := 0.0
	var late := 0.0
	for i in third:
		early += before[i]
		late += before[before.size() - third + i]
	return "climbed" if late >= early * CLIMB_RATIO else "out of nowhere"


## The seconds between hitches at [param times] (seconds into the run, oldest first) when they
## come round on a steady beat, as a [code]Timer[/code] or an autosave would make them; 0 when
## they don't. Needs [constant PERIOD_HITCHES] hitches, and looks at their gaps' spread.
static func period(times: PackedFloat64Array) -> float:
	if times.size() < PERIOD_HITCHES:
		return 0.0
	var gaps := PackedFloat64Array()
	for i in range(1, times.size()):
		gaps.append(times[i] - times[i - 1])
	var mean := 0.0
	for gap in gaps:
		mean += gap
	mean /= gaps.size()
	if mean < PERIOD_MIN_SECONDS:
		return 0.0
	var spread := 0.0
	for gap in gaps:
		spread += (gap - mean) * (gap - mean)
	spread = sqrt(spread / gaps.size())
	return mean if spread <= mean * PERIOD_SPREAD else 0.0


## The least-squares slope of [param ys] against [param xs]: how much y gains for each x.
## 0 with fewer than two points or no spread in x.
static func slope(xs: PackedFloat64Array, ys: PackedFloat64Array) -> float:
	var n := mini(xs.size(), ys.size())
	if n < 2:
		return 0.0
	var mean_x := 0.0
	var mean_y := 0.0
	for i in n:
		mean_x += xs[i]
		mean_y += ys[i]
	mean_x /= n
	mean_y /= n
	var top := 0.0
	var bottom := 0.0
	for i in n:
		top += (xs[i] - mean_x) * (ys[i] - mean_y)
		bottom += (xs[i] - mean_x) * (xs[i] - mean_x)
	return top / bottom if bottom > 0.0 else 0.0


## True when the last [param steps] values of [param values] each went up from the one before:
## a count that grows every minute is a leak until shown otherwise.
static func rising(values: PackedFloat64Array, steps: int) -> bool:
	if steps < 1 or values.size() < steps + 1:
		return false
	for i in range(values.size() - steps, values.size()):
		if values[i] <= values[i - 1]:
			return false
	return true


## The [param count] biggest entries of [param counts] (name: number) as
## [code]"name xN"[/code] (or [code]"name N.N"[/code] for [param ms]), biggest first.
static func top(counts: Dictionary, count := 3, ms := false) -> String:
	var names := counts.keys()
	names.sort_custom(func(a: Variant, b: Variant) -> bool: return counts[a] > counts[b])
	var said := PackedStringArray()
	for name: Variant in names.slice(0, count):
		said.append("%s %.1f" % [name, counts[name]] if ms else "%s x%d" % [name, counts[name]])
	if names.size() > count:
		said.append("+%d more" % (names.size() - count))
	return ", ".join(said)


## What got worse from report [param base] to report [param new] (both as
## [method LRDProfilerDebugger.session_stats] gives them, or as read back from JSON), each a line
## saying what and by how much; empty when nothing did by more than [param tolerance] (a
## fraction) and [constant NOISE_MS]. Looks at the average, p95 and p99 frame times, the 1% low,
## the hitch count, each part and zone that took at least [constant MIN_PART_MS], and every
## scene in both. The worst frame is left out: one frame is too noisy to fail a job on.
static func compare(base: Dictionary, new: Dictionary, tolerance := DEFAULT_TOLERANCE) -> PackedStringArray:
	var worse := PackedStringArray()
	_compare_run(worse, "", base, new, tolerance)
	var base_scenes: Dictionary = base.get("scenes", {})
	var new_scenes: Dictionary = new.get("scenes", {})
	for scene: String in base_scenes:
		if new_scenes.has(scene):
			_compare_run(worse, "scene %s: " % scene, base_scenes[scene], new_scenes[scene], tolerance)
	return worse


static func _compare_run(worse: PackedStringArray, prefix: String, base: Dictionary, new: Dictionary, tolerance: float) -> void:
	for key: String in ["average_ms", "p95_ms", "p99_ms"]:
		_slower(worse, prefix + key, base.get(key, 0.0), new.get(key, 0.0), tolerance, 0.0)
	var base_low: float = base.get("one_percent_low_fps", 0.0)
	var new_low: float = new.get("one_percent_low_fps", 0.0)
	# Compared as frame times, so the noise floor is in ms like the rest.
	if base_low > 0.0 and new_low > 0.0:
		_slower(worse, prefix + "one_percent_low_fps", 1000.0 / base_low, 1000.0 / new_low, tolerance, 0.0,
				"%.1f -> %.1f fps" % [base_low, new_low])
	var base_hitches := int(base.get("hitches", 0))
	var new_hitches := int(new.get("hitches", 0))
	if new_hitches > ceili(base_hitches * (1.0 + tolerance)) + HITCH_SLACK:
		worse.append("%shitches %d -> %d" % [prefix, base_hitches, new_hitches])
	for group: String in ["parts", "zones"]:
		var base_group: Dictionary = base.get(group, {})
		var new_group: Dictionary = new.get(group, {})
		for name: String in base_group:
			if new_group.has(name):
				_slower(worse, "%s%s %s" % [prefix, group.trim_suffix("s"), name], base_group[name], new_group[name], tolerance, MIN_PART_MS)
	_slower(worse, prefix + "gpu_ms", base.get("gpu_ms", 0.0), new.get("gpu_ms", 0.0), tolerance, MIN_PART_MS)


static func _slower(worse: PackedStringArray, what: String, base_ms: float, new_ms: float, tolerance: float,
		least: float, said := "") -> void:
	if base_ms <= 0.0 or base_ms < least:
		return
	if new_ms > base_ms * (1.0 + tolerance) and new_ms - base_ms > NOISE_MS:
		worse.append("%s %s (%+.0f%%)" % [what, said if said != "" else "%.2f -> %.2f ms" % [base_ms, new_ms],
				(new_ms / base_ms - 1.0) * 100.0])
