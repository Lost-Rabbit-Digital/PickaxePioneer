extends SceneTree
## Compares two performance reports written with [code]--lrd-profile-report=[/code] and exits 1
## when the second is worse, for a CI job to fail on a regression rather than on fixed limits:
## [codeblock]
## godot --headless -s res://addons/lrd_profiler_debugger/compare_reports.gd -- base.json new.json [--tolerance=0.1]
## [/codeblock]
## Prints a [code]REGRESSION[/code] line for each thing that got worse (see
## [method Insights.compare]), or [code]OK[/code]. Exits 2 when a report can't be read.

const Insights := preload("insights.gd")


func _initialize() -> void:
	var paths := PackedStringArray()
	var tolerance := Insights.DEFAULT_TOLERANCE
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--tolerance="):
			tolerance = arg.trim_prefix("--tolerance=").to_float()
		else:
			paths.append(arg)
	if paths.size() != 2:
		printerr("usage: -- base.json new.json [--tolerance=0.1]")
		quit(2)
		return
	var reports: Array[Dictionary] = []
	for path in paths:
		var read: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
		if not read is Dictionary:
			printerr("can't read a report from %s" % path)
			quit(2)
			return
		reports.append(read)
	var worse := Insights.compare(reports[0], reports[1], tolerance)
	for line in worse:
		print("REGRESSION ", line)
	if worse.is_empty():
		print("OK no regression over %d%%" % roundi(tolerance * 100.0))
	quit(1 if not worse.is_empty() else 0)
