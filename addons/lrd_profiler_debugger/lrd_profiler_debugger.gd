extends Node
## LRD Profiler Debugger: writes a line to the log for every frame that takes much longer than the
## frames around it, autoloaded as [code]LRDProfilerDebugger[/code] while the plugin is enabled.
## Each line splits the frame's time into the parts below and says what changed in it (nodes
## added, shaders compiled, physics ticks run, scene), so a log sent in by a playtester points at
## what caused the lag, not only that it lagged. Once a minute three summary lines give the average
## and 1% low frame rate, the hitch count, where the time goes on average, and where it goes in
## the slowest 1% of frames (the stutter too short to count as a hitch).
##
## Lines go to Godot's own log in [code]user://logs[/code] (kept in release builds too, with
## file logging on, as it is by default on desktop), starting [code]PROFILER[/code] (once, the
## settings that shape frame times), [code]HITCH[/code] and [code]FRAMES[/code], so grep a log
## for those. Headless runs (tests, bots) don't log unless [method start] is called. If the game
## has a [code]Net[/code] autoload with a [code]players[/code] dictionary, its size is logged too.
##
## The parts are timed here rather than read from [Performance]: its process and physics times
## are the worst of the last second, which can't be pinned on one frame. Each part runs from one
## mark to the next. Marks are set by nodes that run first and last, and by a deferred call, a
## timer and a tween queued behind everything else, so they come after the game's own. A frame
## runs from the start of one script pass to the start of the next, and holds, in order (the names
## are the log's):
## [br]- [code]scripts[/code]: [code]resumed[/code], code resumed by [code]process_frame[/code]
## (most [code]await[/code]s) and calls deferred from input handlers; then [code]process[/code],
## every [code]_process[/code].
## [br]- [code]queued[/code], work queued for after the script pass: [code]deferred[/code] calls,
## [code]timers[/code] (code resumed by a timer's [code]timeout[/code], so loading after
## [code]await create_timer()[/code]), [code]tweens[/code] (and code resumed by their
## [code]finished[/code]), and [code]free[/code], deleting nodes given [code]queue_free[/code].
## [br]- [code]render[/code]: drawing the window and every SubViewport (split-screen views, the
## map, cameras) on the CPU, each named in brackets when it takes a while.
## [br]- [code]wait[/code]: the rest of drawing: waiting for the GPU to finish an earlier frame,
## for vsync to show this one, and for shaders to compile ([code]pipelines[/code] counts them;
## [code]at draw[/code] ones stall the frame).
## [br]- [code]os[/code]: window and input events with their [code]_input[/code] handlers
## ([code]inputs[/code] counts them), audio, the editor's debugger, a frame rate cap, the OS taking
## the CPU away, and the first physics tick's contact signals ([code]body_entered[/code] and the
## like) and [code]_integrate_forces[/code].
## [br]- [code]physics[/code]: the ticks run before the next script pass ([code]x2[/code] or more
## means catching up), each split the same way as the frame: [code]resumed[/code] by
## [code]physics_frame[/code], [code]process[/code] ([code]_physics_process[/code]),
## [code]deferred[/code], [code]timers[/code], [code]tweens[/code], [code]free[/code], then
## [code]solver[/code]: the physics engine's step. The solver's time also holds the next tick's
## contact signals and, after the last tick, Godot taking in network packets and running the RPCs
## in them (it does that just before the script pass, where nothing can be timed apart).
## [br][code]gpu[/code] is the GPU's time drawing, which runs alongside: it only costs the frame
## through [code]wait[/code]. It's read a frame or two late, so the worst of the next couple of
## frames is given.
## [br][code]nodes[/code] and [code]objects[/code] count what was made in the frame (objects
## includes what background loading made): a big number means something was built or spawned.
## [code]vram[/code] is video memory gained, as textures and meshes are uploaded, split into
## textures and buffers (meshes, MultiMeshes, particles), with the total in use.
## [code]draws[/code] splits the last frame's draw calls into the 3D [code]scene[/code], the
## [code]shadows[/code] (casters drawn again for each shadow-casting light, the sun once per split)
## and [code]2d[/code]; [code]tris[/code] the same for triangles. The FRAMES lines add a
## [code]drawing[/code] line (draws on average, the most in a frame, by viewport) and a
## [code]vram[/code] line (in use, and gained in the last minute).
##
## Holding [kbd]`[/kbd] (backtick) opens a radial debug menu: point with the mouse, let go to pick.
## Only in debug builds, unless the project setting [constant MENU_IN_RELEASE_SETTING] is on, and
## never while a text field has focus (the backtick is typed instead). The key is the
## [constant MENU_ACTION] input action: a project that defines it, or a game that rebinds it,
## keeps its own key, and [code]InputMap.erase_action(LRDProfilerDebugger.MENU_ACTION)[/code]
## takes the key away for the rest of the run ([method open_menu] still works).
## It always offers the on-screen overlay (frame rate, where the time goes, drawing, hitches) and
## two reports logged on demand (see [code]render_report.gd[/code]): [code]DRAWS[/code] lines,
## the scene's draw calls by mesh and by shader with shadows and transparency apart, and
## [code]VRAM[/code] lines, the biggest textures and meshes and what isn't accounted for, and
## [code]VRAM measured[/code] lines, what SDFGI, fog, shadow maps and each viewport take, found by
## turning them off for a moment ([method measure_vram]). The game
## adds its own options with [method add_command], and groups of them with [method add_submenu].
## Nothing else has a key.
##
## For bots and CI, [method session_stats] gives the whole run as numbers (frame rate, 1% low,
## hitches, where the time went, the slowest hitches), and [method write_report] saves them as
## JSON. Running the game with [code]-- --lrd-profile-report=path.json[/code] starts the profiler
## (headless too) and writes that file when the game quits, so a scripted run can be held to a
## budget without reading the log.
##
## To say whose code a hitch was, the game can time zones of its own ([method zone_begin],
## [method zone_end], [method measure]) and leave [method note]s; each hitch line also lists the
## scenes instanced that frame ([code]spawned[/code]), the frames before it and how it came on,
## 2D physics, navigation, orphan nodes and the game's custom monitors. The FRAMES lines flag
## counts that grow every minute ([code]drift[/code]) and hitches on a steady beat. The report
## adds percentiles, per-scene stats and trends, and [code]compare_reports.gd[/code] diffs two
## reports for CI. [method capture_frames] records every frame for a while.

## Emitted with each hitch's numbers just before its line is written.
signal hitch(record: Dictionary)

## Command-line user argument (after [code]--[/code]) naming a JSON file to write
## [method session_stats] to when the game quits. Giving it starts the profiler in headless runs.
const REPORT_ARG := "--lrd-profile-report="
## The report keeps this many hitches, the slowest of the run.
const REPORT_HITCHES := 20
## Frame times for the run are counted in buckets this wide, up to
## [constant HISTOGRAM_BUCKETS] of them (500 ms), so the whole run's 1% low costs a fixed few
## kilobytes however long it is. Slower frames share the last bucket and the slowest
## [constant MAX_STALLS] of them keep their own times, so a run of long stalls is not reported
## as if each took 500 ms.
const HISTOGRAM_STEP_MS := 0.25
const HISTOGRAM_BUCKETS := 2000
## Frames too slow for the histogram whose own times are kept (16 KB at most): the slowest of
## the run. Faster ones past this many are only counted. The 1% low stays exact while the frame
## time 99% of frames beat is among those kept, so until the slowest 1% of the run's frames
## holds more stalls than this (over half an hour spent in them). Past that it is the fastest
## stall kept, which is never a better frame rate than the true one.
const MAX_STALLS := 4096

## A frame is a hitch when it takes at least this long...
const MIN_HITCH_MS := 50.0
## ...and this many times the running average.
const HITCH_RATIO := 2.5
## How quickly the running average follows the frame time.
const AVERAGE_RATE := 0.05
## Frames after starting before anything counts, while the first scene settles.
const SETTLE_FRAMES := 60
## Seconds between summary lines.
const SUMMARY_SECONDS := 60.0
## Hitch lines written per run at most, so a game that lags all the time doesn't fill the disk.
const MAX_LINES := 600
## Frames a hitch's line waits for its GPU time.
const GPU_FRAMES := 2
## Process priority of the hook that runs after every other script, and, negated, before.
const LAST := 1 << 30
## Viewports taking less than this, in ms, aren't named in a hitch line.
const VIEW_MS := 0.1
## The input action that opens the debug menu while held, added as [kbd]`[/kbd] unless the
## project already has it.
const MENU_ACTION := &"lrd_debug_menu"
## An action with no key, added along with [constant MENU_ACTION] when the profiler adds that
## itself. It tells a reloaded InputMap (both are gone, so both are added again) from a game that
## erased the menu action on purpose (this one is still there, so the menu action stays gone).
const MENU_ACTION_MARKER := &"lrd_debug_menu_marker"
## Project setting that lets the debug menu open in release exports too, for playtest builds.
## Off by default: a release build still logs HITCH and FRAMES lines, but its debug hotkey (and
## the game's own commands in the menu) do nothing, as studio check GDT-22 requires.
const MENU_IN_RELEASE_SETTING := "lrd_profiler_debugger/menu_in_release_builds"

## The parts of a frame, in the order they happen; they add up to the frame. Index with the
## constants below.
const PARTS: PackedStringArray = ["resumed", "process", "deferred", "timers", "tweens", "free",
		"render", "wait", "os", "physics_resumed", "physics_process", "physics_deferred",
		"physics_timers", "physics_tweens", "physics_free", "solver"]
## What each part is called when it's said to be what a hitch was mostly spent on.
const PART_LABELS: PackedStringArray = ["scripts resumed by process_frame", "_process",
		"deferred calls", "timers", "tweens", "freeing nodes", "render CPU", "waiting on GPU or vsync",
		"OS and input", "scripts resumed by physics_frame", "_physics_process",
		"deferred calls in physics", "timers in physics", "tweens in physics",
		"freeing nodes in physics", "physics solver"]
const RESUMED := 0
const PROCESS := 1
const DEFERRED := 2
const FREE := 5
const RENDER := 6
const WAIT := 7
const OS_PART := 8
const PHYSICS := 9
const SOLVER := 15


## Frames kept before each hitch, for its [code]before[/code] strip and lead-in.
const CONTEXT_FRAMES := 30
## Frames written in the HITCH line's strip (the rest are in the record and report).
const CONTEXT_SHOWN := 10
## Hitch times kept to look for a beat in ([method Insights.period]).
const PERIOD_KEPT := 12
## Notes kept for the report, and how many frames a note stays with the hitches after it.
const MAX_NOTES := 200
const NOTE_FRAMES := 2
## Seconds between the samples the report's trends are worked out from.
const TREND_SECONDS := 10.0
## Minutes running a count must grow for the FRAMES lines to flag it as drifting.
const DRIFT_MINUTES := 3
## Frame times kept for the overlay's graph, with the hitches among them.
const GRAPH_FRAMES := 300
## Frames [method capture_frames] takes by default.
const CAPTURE_FRAMES := 300
## Scenes counted apart in the report, at most.
const MAX_SCENES := 64
## Performance monitors read by name, when this Godot has them (navigation's were split in 4.5).
const NAV_MONITORS: PackedStringArray = ["NAVIGATION_ACTIVE_MAPS", "NAVIGATION_REGION_COUNT",
		"NAVIGATION_AGENT_COUNT", "NAVIGATION_LINK_COUNT", "NAVIGATION_POLYGON_COUNT"]

## Emitted when [method capture_frames] has written its file.
signal capture_finished(path: String)

const Insights := preload("insights.gd")
const Overlay := preload("overlay.gd")
const RadialMenu := preload("radial_menu.gd")
const RenderReport := preload("render_report.gd")

## Whether frames are being watched.
var running := false
## Whether holding [kbd]`[/kbd] opens the debug menu: in debug builds, or in release builds with
## [constant MENU_IN_RELEASE_SETTING] on. Set at start-up.
var menu_enabled := false
## Hitches seen since starting, logged or not.
var hitch_count := 0
## The running average frame time, in ms.
var average_ms := 0.0
## The last frame, split up as in a HITCH line, in ms, for the overlay.
var last_frame_ms := 0.0
var last_scripts_ms := 0.0
var last_physics_ms := 0.0
var last_render_ms := 0.0
var last_gpu_ms := 0.0
var last_other_ms := 0.0
## [member last_other_ms] split up: queued work, waiting while drawing, and the OS.
var last_queued_ms := 0.0
var last_wait_ms := 0.0
var last_os_ms := 0.0
## Every part of the last frame, in the order of [constant PARTS].
var last_parts := PackedFloat32Array()
## The last frame's draw calls, objects and triangles, summed over every viewport, as
## [method render_counts] gives them.
var last_render := PackedInt64Array()
## Video memory in use, in bytes, at the last frame: in all, textures, buffers.
var last_vram := PackedFloat64Array([0.0, 0.0, 0.0])
## The last hitch's numbers once its line is written, as passed to [signal hitch].
var last_hitch: Dictionary = {}
## Microseconds since start-up when [member last_hitch] happened.
var last_hitch_usec := 0
## The on-screen overlay, made the first time it's shown.
var overlay: CanvasLayer
## The debug menu, made the first time it's opened.
var menu: Control

## The game's options in the debug menu: [code]label[/code] and [code]action[/code], or
## [code]label[/code] and [code]options[/code] for a sub-menu.
var _commands: Array[Dictionary] = []
## True while [constant MENU_ACTION] is the one the profiler added, which it adds again after the
## InputMap is reloaded. False for a project's own action and once the game has erased it.
var _owns_menu_action := false

var _frames := 0
var _lines := 0
var _started_usec := 0
## The marks of this frame, in microseconds: the start of the script pass, the first
## [code]_process[/code], the end of the last, the end of queued deferred calls, timers, tweens and
## frees, and drawing's start and end. Zero until set.
var _frame_usec := 0
var _first_usec := 0
var _scripts_end_usec := 0
var _queued_usec := PackedInt64Array([0, 0, 0, 0])
var _draw_start_usec := 0
var _draw_end_usec := 0
## Counts frames, so a mark queued in one frame and arriving late isn't put in the next.
var _frame_id := 0
## The same for the physics tick under way: its start, first and last
## [code]_physics_process[/code], and the end of its queued work. Its parts are added to
## [member _physics_parts] when the next tick or script pass starts.
var _tick_open := false
var _tick_id := 0
var _tick_usec := 0
var _tick_first_usec := 0
var _tick_end_usec := 0
var _tick_queued_usec := PackedInt64Array([0, 0, 0, 0])
## When this frame's first tick began, how many ran, and their parts summed.
var _physics_usec := 0
var _steps := 0
var _physics_parts := PackedFloat32Array()
var _inputs := 0
var _last_nodes := 0
var _last_objects := 0
var _last_pipelines := 0
var _last_draw_pipelines := 0
var _last_vram := PackedFloat64Array([0.0, 0.0, 0.0])
## Set by a report, so the frame it ran in isn't taken for a hitch or put in the summary.
var _skip_frame := false
## True while [method measure_vram] runs, when no frame counts.
var _measuring := false
var _jolt := false
var _viewports: Array[RID] = []
var _viewport_names := PackedStringArray()
## The name each viewport would have alone (several may share one), and for each such name the
## last number given out, so a number is not given twice while a viewport of that name lives.
var _viewport_bases := PackedStringArray()
var _viewport_numbers := {}
var _viewport_nodes: Array[Viewport] = []
## Each viewport's counts as last read, and the frame it last drew in: Godot keeps a viewport's
## counts and times from the last time it drew, so one drawn now and then must not be counted
## in every frame after.
var _viewport_counts: Array[PackedInt64Array] = []
var _viewport_drawn := PackedInt64Array()
var _pending: Array[Dictionary] = []
## Where [constant REPORT_ARG] said to write the report; empty for none.
var report_path := ""
## The run so far, for [method session_stats]: frames counted, their total and worst time, how
## many fell in each [constant HISTOGRAM_STEP_MS] bucket, each part's total (the GPU last), and
## the slowest hitches.
var _session_frames := 0
var _session_ms := 0.0
var _session_worst_ms := 0.0
var _session_histogram := PackedInt32Array()
## The times of the frames counted in the histogram's last bucket, which has no upper edge:
## the slowest [constant MAX_STALLS] of them, fastest first, and how many faster ones were let go.
var _session_stalls_ms := PackedFloat32Array()
var _session_stalls_dropped := 0
var _session_sums := PackedFloat64Array()
var _session_hitches: Array[Dictionary] = []
var _window_ms := PackedFloat32Array()
## Each part's time, frame by frame, since the last summary; the GPU last.
var _window_parts: Array[PackedFloat32Array] = []
## Their sums, for the average.
var _window_sums := PackedFloat64Array()
## Physics ticks run in each frame since the last summary.
var _window_steps := PackedByteArray()
var _window_hitches := 0
var _window_start_usec := 0
## [method render_counts] summed frame by frame since the last summary, and the most draw calls
## in a frame.
var _window_render := PackedFloat64Array()
var _window_draws_most := 0
## The same per viewport (name: sums), and the frames each was drawn in.
var _window_views := {}
var _window_view_frames := {}
## Video memory in use when the summary window started.
var _window_vram := PackedFloat64Array([0.0, 0.0, 0.0])

## Zones open now ([method zone_begin]): name and start, innermost last; this frame's time in
## each by name (a zone's time includes the zones inside it); and the window's and run's sums.
var _zone_stack: Array = []
var _zones := {}
var _window_zones := {}
var _session_zones := {}
## Nodes instanced from each scene file this frame (by file name), for the hitch line.
var _spawned := {}
## Notes from [method note]: the recent ones as [frame id, text], and the run's for the report.
var _notes: Array = []
var _session_notes: Array[Dictionary] = []
## The last [constant CONTEXT_FRAMES] frame times, round and round from [member _history_at].
var _history := PackedFloat32Array()
var _history_at := 0
var _history_count := 0
## When the last few hitches happened, for [method Insights.period]; the window's and the run's.
var _window_hitch_times := PackedFloat64Array()
var _session_hitch_times := PackedFloat64Array()
## Counts at the start of the summary window: nodes, objects, resources, orphan nodes, memory.
var _window_counts := PackedFloat64Array()
## The same counts (and VRAM and the window's average frame time) at each summary, oldest first,
## for the drift flags.
var _minute_counts: Array[PackedFloat64Array] = []
## Samples for the report's trends, every [constant TREND_SECONDS]: seconds into the run, then
## the frame time over the sample and the counts.
var _trend_at := PackedFloat64Array()
var _trend_values: Array[PackedFloat64Array] = []
var _trend_frames := 0
var _trend_ms := 0.0
var _trend_last_usec := 0
## The run split by scene: name: {frames, ms, worst, hitches, histogram}.
var _session_scenes := {}
## Monitor ids looked up by name at start, -1 for one this Godot lacks.
var _nav_ids := PackedInt32Array()
## The overlay graph's frame times and, at the same index, the hitch record or null.
var graph_ms := PackedFloat32Array()
var graph_hitches: Array = []
var graph_at := 0
## While [method capture_frames] runs: frames left, the file, and the frames so far.
var _capture_left := 0
var _capture_path := ""
var _capture: Array[Dictionary] = []


## Runs before every other script, to mark where the script pass and each physics tick's
## [code]_physics_process[/code] start.
class _First extends Node:
	var watch: Node

	func _process(_delta: float) -> void:
		watch._first_usec = Time.get_ticks_usec()

	func _physics_process(_delta: float) -> void:
		watch._tick_first_usec = Time.get_ticks_usec()


## Runs after every other script, to mark where the script pass and each physics tick's scripts
## end, and to queue the marks for what comes after them.
class _Last extends Node:
	var watch: Node

	func _process(_delta: float) -> void:
		watch._scripts_end_usec = Time.get_ticks_usec()
		watch._queue_marks(false, watch._frame_id)

	func _physics_process(_delta: float) -> void:
		watch._tick_end_usec = Time.get_ticks_usec()
		watch._queue_marks(true, watch._tick_id)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	menu_enabled = menu_allowed(OS.is_debug_build(),
			bool(ProjectSettings.get_setting(MENU_IN_RELEASE_SETTING, false)))
	set_process_input(menu_enabled)
	if menu_enabled:
		_ensure_menu_action()
	report_path = report_path_from(OS.get_cmdline_user_args())
	if DisplayServer.get_name() != "headless" or report_path != "":
		start()


func _exit_tree() -> void:
	if report_path != "" and running:
		var error := write_report(report_path)
		if error != OK:
			push_warning("LRDProfilerDebugger: could not write %s (%s)" % [report_path, error_string(error)])


## Adds [constant MENU_ACTION] on [kbd]`[/kbd] unless the project has it, with
## [constant MENU_ACTION_MARKER] to say it is the profiler's.
func _ensure_menu_action() -> void:
	if InputMap.has_action(MENU_ACTION):
		# Already there: the project's own, unless a profiler before this one left its marker.
		_owns_menu_action = InputMap.has_action(MENU_ACTION_MARKER)
		return
	InputMap.add_action(MENU_ACTION)
	var key := InputEventKey.new()
	key.physical_keycode = KEY_QUOTELEFT
	InputMap.action_add_event(MENU_ACTION, key)
	if not InputMap.has_action(MENU_ACTION_MARKER):
		InputMap.add_action(MENU_ACTION_MARKER)
	_owns_menu_action = true


## Whether [constant MENU_ACTION] can be asked about, putting it back first if the game reloaded
## its InputMap ([code]InputMap.load_from_project_settings()[/code], to reset key bindings),
## which drops actions added at run time: the marker went with it. An action gone while the
## marker is still there was erased by the game on purpose, and so was a project's own action:
## those stay gone, and nothing asks the InputMap about them (it logs an error for each event).
func _menu_action_ready() -> bool:
	if InputMap.has_action(MENU_ACTION):
		return true
	if _owns_menu_action and not InputMap.has_action(MENU_ACTION_MARKER):
		_ensure_menu_action()
		return true
	_owns_menu_action = false
	return false


## The path given with [constant REPORT_ARG] in [param args], or an empty string.
static func report_path_from(args: PackedStringArray) -> String:
	for arg in args:
		if arg.begins_with(REPORT_ARG):
			return arg.substr(REPORT_ARG.length())
	return ""


## True when the debug menu may open: always in a [param debug_build], and in a release build
## only with [param in_release] ([constant MENU_IN_RELEASE_SETTING]).
static func menu_allowed(debug_build: bool, in_release: bool) -> bool:
	return debug_build or in_release


## Adds an option to the debug menu, or replaces the one with the same [param label]. Given a
## [param holder], the option goes when the holder leaves the tree.
func add_command(label: String, action: Callable, holder: Node = null) -> void:
	remove_command(label)
	_commands.append({label = label, action = action})
	if holder:
		_remove_with(holder, _commands.back())


## Adds a sub-menu to the debug menu, or replaces the option with the same [param label]: a slice
## that opens a ring of its own [param options] (each a [code]label[/code] and an
## [code]action[/code]) when the pointer is pushed out to its rim, or on a click. Given a
## [param holder], it goes when the holder leaves the tree.
func add_submenu(label: String, options: Array[Dictionary], holder: Node = null) -> void:
	remove_command(label)
	_commands.append({label = label, options = options})
	if holder:
		_remove_with(holder, _commands.back())


## Takes [param command] out of the menu when [param holder] leaves the tree. Only that entry:
## if another holder has since replaced it under the same label, the replacement stays.
func _remove_with(holder: Node, command: Dictionary) -> void:
	# A function of its own: bound copies of one method count as the same connection.
	var drop := func() -> void:
		for i in range(_commands.size() - 1, -1, -1):
			if is_same(_commands[i], command):
				_commands.remove_at(i)
	holder.tree_exiting.connect(drop, CONNECT_ONE_SHOT)


## Takes an option out of the debug menu.
func remove_command(label: String) -> void:
	for i in range(_commands.size() - 1, -1, -1):
		if _commands[i].label == label:
			_commands.remove_at(i)


## Everything the debug menu offers, the overlay and the reports first.
func get_commands() -> Array[Dictionary]:
	var shown := overlay != null and overlay.visible
	var reports: Array[Dictionary] = [
		{label = "Log draw calls", action = log_draws},
		{label = "Log video memory", action = log_vram},
		{label = "Measure video memory", action = measure_vram},
		{label = "Capture next %d frames" % CAPTURE_FRAMES, action = capture_frames.bind(CAPTURE_FRAMES)},
	]
	var commands: Array[Dictionary] = [{
		label = "Hide profiler" if shown else "Show profiler",
		action = set_overlay_visible.bind(not shown),
	}, {
		label = "Reports",
		options = reports,
	}]
	commands.append_array(_commands)
	return commands


func _input(event: InputEvent) -> void:
	if not menu_enabled:
		return
	var open := menu != null and menu.visible
	if _menu_action_ready() and event.is_action(MENU_ACTION) and not event.is_echo():
		# While typing, the key is the text field's: a backtick must still reach a chat box.
		if not open and (_typing() or not event.is_pressed()):
			return
		if event.is_pressed():
			open_menu()
		else:
			close_menu(true)
		get_viewport().set_input_as_handled()
	elif menu and menu.visible:
		# The mouse steers the menu, so nothing else gets it while it's open.
		if event is InputEventMouseMotion:
			menu.move((event as InputEventMouseMotion).relative)
			get_viewport().set_input_as_handled()
		elif event is InputEventMouseButton:
			get_viewport().set_input_as_handled()
		elif event is InputEventKey and (event as InputEventKey).physical_keycode == KEY_ESCAPE and event.is_pressed():
			close_menu(false)
			get_viewport().set_input_as_handled()


## Opens the debug menu, as holding [kbd]`[/kbd] does.
func open_menu() -> void:
	if menu == null:
		var layer := CanvasLayer.new()
		layer.name = "Menu"
		layer.layer = 129
		add_child(layer)
		menu = RadialMenu.new()
		layer.add_child(menu)
	menu.open(get_commands())


## Closes the debug menu, running what it pointed at if [param pick].
func close_menu(pick: bool) -> void:
	if menu == null or not menu.visible:
		return
	var command: Dictionary = menu.close()
	if pick and not command.is_empty():
		print("Debug menu: ", command.label)
		# An action bound to a node freed without a holder would error on call: skip it.
		var action: Variant = command.get("action")
		if action is Callable and (action as Callable).is_valid():
			(action as Callable).call()
		else:
			push_warning("Debug menu: \"%s\" has nothing left to run" % command.label)


func _typing() -> bool:
	var focus := get_viewport().gui_get_focus_owner()
	return focus is LineEdit or focus is TextEdit


## Shows or hides the on-screen overlay, making it the first time.
func set_overlay_visible(shown: bool) -> void:
	if shown and overlay == null:
		start()
		overlay = Overlay.new()
		overlay.name = "Overlay"
		overlay.watch = self
		add_child(overlay)
	if overlay:
		overlay.visible = shown
		overlay.set_process(shown)


## Starts timing a zone of the game's own code, ended by [method zone_end]: each zone's time in a
## frame is shown with a hitch ([code]zones ai_think 31.0, ui 4.1[/code]), averaged in the
## FRAMES lines and in the report's [code]zones[/code], so a slow [code]_process[/code] says
## whose code it was. Zones may nest; a zone's time includes the zones inside it, and one run
## many times in a frame is summed. Cheap enough to leave in: two clock reads.
func zone_begin(zone: StringName) -> void:
	_zone_stack.append([zone, Time.get_ticks_usec()])


## Ends the zone [method zone_begin] opened last. Ends nothing when none is open.
func zone_end() -> void:
	if _zone_stack.is_empty():
		return
	var open: Array = _zone_stack.pop_back()
	_zones[open[0]] = _zones.get(open[0], 0.0) + (Time.get_ticks_usec() - open[1]) / 1000.0


## Runs [param action] as the zone [param zone] and gives back what it returns.
func measure(zone: StringName, action: Callable) -> Variant:
	zone_begin(zone)
	var result: Variant = action.call()
	zone_end()
	return result


## Notes what the game is doing ([code]"loading level_3"[/code], [code]"autosave"[/code]): logged
## as a [code]NOTE[/code] line at once, given with any hitch in the next
## [constant NOTE_FRAMES] frames, and kept in the report's [code]notes[/code].
func note(text: String) -> void:
	var at := (Time.get_ticks_usec() - _started_usec) / 1000000.0 if running else 0.0
	_notes.append([_frame_id, text])
	if _session_notes.size() < MAX_NOTES:
		_session_notes.append({at = at, text = text})
	print("NOTE %7.1fs  %s" % [at, text])


## Records every one of the next [param frames] frames, not only the hitches, and writes them to
## a JSON file in [code]user://[/code] (each frame's time, parts, GPU, zones, spawns, draw calls
## and counts), for stutter too short to be a hitch. Logs a [code]CAPTURE[/code] line with the
## path and emits [signal capture_finished]. Also in the debug menu. Gives back the path.
func capture_frames(frames := CAPTURE_FRAMES) -> String:
	start()
	_capture_left = maxi(frames, 1)
	_capture.clear()
	_capture_path = "user://lrd_capture_%s.json" % Time.get_datetime_string_from_system().replace(":", "-")
	print("CAPTURE recording %d frames to %s" % [_capture_left, ProjectSettings.globalize_path(_capture_path)])
	return _capture_path


func _finish_capture() -> void:
	var file := FileAccess.open(_capture_path, FileAccess.WRITE)
	if file == null:
		push_warning("LRDProfilerDebugger: could not write %s" % _capture_path)
	else:
		file.store_string(JSON.stringify({parts = PARTS, frames = _capture}, "\t"))
		file.close()
		var times := PackedFloat32Array()
		for frame in _capture:
			times.append(frame.frame)
		print("CAPTURE %d frames  1%% low %.1f fps  written to %s" % [_capture.size(), one_percent_low(times),
				ProjectSettings.globalize_path(_capture_path)])
	_capture.clear()
	capture_finished.emit(_capture_path)


## Counts that a leak shows in, in the order of [constant COUNT_NAMES].
const COUNT_NAMES: PackedStringArray = ["nodes", "objects", "resources", "orphans", "memory_mb", "vram_mb"]


func _counts() -> PackedFloat64Array:
	return PackedFloat64Array([Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
			Performance.get_monitor(Performance.OBJECT_COUNT),
			Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT),
			Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT),
			Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0,
			last_vram[0] / 1048576.0])


## Performance monitor [param name]'s id in this Godot, or -1.
static func monitor_id(name: String) -> int:
	if not ClassDB.class_has_integer_constant(&"Performance", name):
		return -1
	return ClassDB.class_get_integer_constant(&"Performance", name)


## The navigation counts by short name, leaving out the ones at zero or missing.
func _navigation() -> Dictionary:
	var said := {}
	for i in _nav_ids.size():
		if _nav_ids[i] >= 0:
			var value := int(Performance.get_monitor(_nav_ids[i] as Performance.Monitor))
			if value != 0:
				said[NAV_MONITORS[i].trim_prefix("NAVIGATION_").trim_suffix("_COUNT").to_lower()] = value
	return said


## Every custom monitor the game added with [method Performance.add_custom_monitor], by name.
static func custom_monitors() -> Dictionary:
	var said := {}
	for name in Performance.get_custom_monitor_names():
		var value: Variant = Performance.get_custom_monitor(name)
		said[String(name)] = value if value is float or value is int else str(value)
	return said


## Starts watching frames. Called at start-up outside headless runs.
func start() -> void:
	if running:
		return
	running = true
	var first := _First.new()
	first.name = "First"
	first.watch = self
	first.process_mode = Node.PROCESS_MODE_ALWAYS
	first.process_priority = -LAST
	first.process_physics_priority = -LAST
	add_child(first)
	var last := _Last.new()
	last.name = "Last"
	last.watch = self
	last.process_mode = Node.PROCESS_MODE_ALWAYS
	last.process_priority = LAST
	last.process_physics_priority = LAST
	add_child(last)
	_physics_parts.resize(PARTS.size() - PHYSICS)
	last_parts.resize(PARTS.size())
	for i in PARTS.size() + 1:
		_window_parts.append(PackedFloat32Array())
	_window_sums.resize(PARTS.size() + 1)
	var engine := str(ProjectSettings.get_setting("physics/3d/physics_engine", "DEFAULT"))
	_jolt = engine.contains("Jolt")
	_started_usec = Time.get_ticks_usec()
	_frame_usec = _started_usec
	_window_start_usec = _started_usec
	_last_nodes = int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	_last_objects = int(Performance.get_monitor(Performance.OBJECT_COUNT))
	_last_pipelines = _pipelines()
	_last_draw_pipelines = int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_DRAW))
	_last_vram = RenderReport.video_memory()
	last_vram = _last_vram
	_window_vram = _last_vram
	_window_render.resize(RenderReport.DRAW_KINDS.size() * RenderReport.DRAW_STRIDE)
	last_render.resize(RenderReport.DRAW_KINDS.size() * RenderReport.DRAW_STRIDE)
	_history.resize(CONTEXT_FRAMES)
	graph_ms.resize(GRAPH_FRAMES)
	graph_hitches.resize(GRAPH_FRAMES)
	for name in NAV_MONITORS:
		_nav_ids.append(monitor_id(name))
	_window_counts = _counts()
	_trend_last_usec = _started_usec
	_measure(get_tree().root)
	for viewport: Node in get_tree().root.find_children("*", "SubViewport", true, false):
		_measure(viewport as Viewport)
	var tree := get_tree()
	tree.node_added.connect(_on_node_added)
	# Connected now, at start-up, these run before anything else waiting on the same signals.
	tree.process_frame.connect(_on_process_frame)
	tree.physics_frame.connect(_on_physics_frame)
	tree.root.window_input.connect(func(_event: InputEvent) -> void: _inputs += 1)
	RenderingServer.frame_pre_draw.connect(func() -> void: _draw_start_usec = Time.get_ticks_usec())
	RenderingServer.frame_post_draw.connect(func() -> void: _draw_end_usec = Time.get_ticks_usec())
	print("PROFILER  vsync %s  max fps %s  physics %d Hz (%s, up to %d ticks a frame, interpolation %s)  %d CPU threads  %s" % [
			["off", "on", "adaptive", "mailbox"][clampi(DisplayServer.window_get_vsync_mode(), 0, 3)],
			str(Engine.max_fps) if Engine.max_fps > 0 else "uncapped",
			Engine.physics_ticks_per_second, engine, Engine.max_physics_steps_per_frame,
			"on" if tree.physics_interpolation else "off", OS.get_processor_count(),
			"low processor mode" if OS.low_processor_usage_mode else ""])


## True when a frame of [param frame_ms] is a hitch against an average of [param average].
static func is_hitch(frame_ms: float, average: float) -> bool:
	return frame_ms >= MIN_HITCH_MS and frame_ms >= average * HITCH_RATIO


## Frames per second that the slowest 1% of [param frame_ms] ran at or below.
static func one_percent_low(frame_ms: PackedFloat32Array) -> float:
	if frame_ms.is_empty():
		return 0.0
	var sorted := frame_ms.duplicate()
	sorted.sort()
	var worst: float = sorted[mini(sorted.size() - 1, int(sorted.size() * 0.99))]
	return 1000.0 / maxf(worst, 0.001)


## The time between each of [param marks] and the next, in ms. A mark not set (zero) or set
## before the one before it takes no time, so what it would have ended goes to the next part.
## Empty when there are fewer than two marks.
static func segments(marks: PackedInt64Array) -> PackedFloat32Array:
	var times := PackedFloat32Array()
	if marks.is_empty():
		return times
	var at := marks[0]
	for i in range(1, marks.size()):
		var mark := maxi(marks[i], at)
		times.append((mark - at) / 1000.0)
		at = mark
	return times


## Queues the marks for the end of the deferred calls, timers, tweens and frees that follow the
## script pass, or a physics tick's scripts when [param physics]. Each is queued by the one before,
## so it comes after everything the game queued: a deferred call runs the call queue's end, a
## timer made then fires after the other timers, a tween made then steps after the other tweens,
## and the call it defers runs once the deleted nodes are gone, just before drawing (or the
## physics step).
func _queue_marks(physics: bool, id: int) -> void:
	_mark_deferred.call_deferred(physics, id)


func _mark_deferred(physics: bool, id: int) -> void:
	if _set_mark(physics, id, 0):
		get_tree().create_timer(0.0, true, physics, true).timeout.connect(_mark_timers.bind(physics, id))


func _mark_timers(physics: bool, id: int) -> void:
	if _set_mark(physics, id, 1):
		var tween := get_tree().create_tween()
		tween.set_process_mode(Tween.TWEEN_PROCESS_PHYSICS if physics else Tween.TWEEN_PROCESS_IDLE)
		tween.set_pause_mode(Tween.TWEEN_PAUSE_PROCESS)
		tween.set_ignore_time_scale(true)
		tween.tween_callback(_mark_tweens.bind(physics, id))


func _mark_tweens(physics: bool, id: int) -> void:
	if _set_mark(physics, id, 2):
		_mark_free.call_deferred(physics, id)


func _mark_free(physics: bool, id: int) -> void:
	_set_mark(physics, id, 3)


## Sets queued mark [param index] if the frame or tick it was queued in is still under way.
func _set_mark(physics: bool, id: int, index: int) -> bool:
	if physics:
		if id != _tick_id or not _tick_open:
			return false
		_tick_queued_usec[index] = Time.get_ticks_usec()
	else:
		if id != _frame_id:
			return false
		_queued_usec[index] = Time.get_ticks_usec()
	return true


func _on_physics_frame() -> void:
	var now := Time.get_ticks_usec()
	if _tick_open:
		_close_tick(now)
	if _steps == 0:
		_physics_usec = now
	_steps += 1
	_tick_open = true
	_tick_id += 1
	_tick_usec = now
	_tick_first_usec = 0
	_tick_end_usec = 0
	_tick_queued_usec.fill(0)


## Adds the parts of the tick under way, which ended at [param end], to this frame's.
func _close_tick(end: int) -> void:
	var times := segments(PackedInt64Array([_tick_usec, _tick_first_usec, _tick_end_usec,
			_tick_queued_usec[0], _tick_queued_usec[1], _tick_queued_usec[2], _tick_queued_usec[3], end]))
	for i in times.size():
		_physics_parts[i] += times[i]
	_tick_open = false


## The start of a script pass, which ends the frame before it.
func _on_process_frame() -> void:
	var now := Time.get_ticks_usec()
	if _tick_open:
		_close_tick(now)
	var frame_ms := (now - _frame_usec) / 1000.0
	var nodes := int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT))
	var objects := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	var pipelines := _pipelines()
	var draw_pipelines := int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_DRAW))
	var vram := RenderReport.video_memory()
	var view_cpu := PackedFloat32Array()
	var view_gpu := PackedFloat32Array()
	var view_render: Array[PackedInt64Array] = []
	var render := PackedInt64Array()
	render.resize(RenderReport.DRAW_KINDS.size() * RenderReport.DRAW_STRIDE)
	var drawn := _drawn_viewports()
	for v in _viewports.size():
		var rid := _viewports[v]
		var counts := _viewport_counts[v] if drawn[v] else PackedInt64Array()
		if not drawn[v]:
			counts.resize(render.size())
		view_render.append(counts)
		for i in counts.size():
			render[i] += counts[i]
		# GPU times come a frame or two after the drawing.
		var recent := _frame_id - _viewport_drawn[v] <= GPU_FRAMES
		view_cpu.append(RenderingServer.viewport_get_measured_render_time_cpu(rid) if drawn[v] else 0.0)
		view_gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(rid) if recent else 0.0)
	var gpu := _sum(view_gpu)
	last_render = render
	last_vram = vram
	_frames += 1
	var skip := _skip_frame or _measuring
	_skip_frame = false

	for record in _pending:
		record.gpu = maxf(record.gpu, gpu)
		var views: Dictionary = record.views
		for i in _viewports.size():
			if views.has(_viewport_names[i]):
				views[_viewport_names[i]][1] = maxf(views[_viewport_names[i]][1], view_gpu[i])
		record.wait_frames -= 1
	while not _pending.is_empty() and _pending[0].wait_frames <= 0:
		_write(_pending.pop_front())

	# Physics runs after drawing, at the start of the next engine loop.
	var idle_end := _physics_usec if _steps > 0 else now
	var times := segments(PackedInt64Array([_frame_usec, _first_usec, _scripts_end_usec,
			_queued_usec[0], _queued_usec[1], _queued_usec[2], _queued_usec[3],
			_draw_start_usec, _draw_end_usec, idle_end]))
	var parts := PackedFloat32Array()
	parts.resize(PARTS.size())
	for i in FREE + 1:
		parts[i] = times[i]
	# Between the frees and drawing, the renderer catches up with the frame before (counted as
	# waiting); drawing is the viewports' own time and waiting for the GPU.
	var drawing := times[7]
	parts[RENDER] = minf(_sum(view_cpu), drawing)
	parts[WAIT] = times[6] + drawing - parts[RENDER]
	parts[OS_PART] = times[8]
	for i in _physics_parts.size():
		parts[PHYSICS + i] = _physics_parts[i]

	last_parts = parts
	last_frame_ms = frame_ms
	last_scripts_ms = parts[RESUMED] + parts[PROCESS]
	last_queued_ms = _sum(parts.slice(DEFERRED, FREE + 1))
	last_physics_ms = _sum(parts.slice(PHYSICS))
	last_render_ms = parts[RENDER]
	last_wait_ms = parts[WAIT]
	last_os_ms = parts[OS_PART]
	last_gpu_ms = gpu
	last_other_ms = last_queued_ms + last_wait_ms + last_os_ms

	var scene := get_tree().current_scene
	var scene_name := String(scene.name) if scene else ""
	var hitched := false
	var hitch_record: Variant = null
	if _frames > SETTLE_FRAMES and not skip:
		if average_ms > 0.0 and is_hitch(frame_ms, average_ms):
			hitch_count += 1
			_window_hitches += 1
			hitched = true
			var at := (now - _started_usec) / 1000000.0
			_keep_time(_window_hitch_times, at)
			_keep_time(_session_hitch_times, at)
			var before := history()
			var noted := PackedStringArray()
			for recent: Array in _notes:
				noted.append(recent[1])
			var views := {}
			for i in _viewports.size():
				views[_viewport_names[i]] = [view_cpu[i], view_gpu[i]]
			_pending.append({
				at = at,
				frame = frame_ms,
				average = average_ms,
				parts = parts,
				scripts = last_scripts_ms,
				queued = last_queued_ms,
				physics = last_physics_ms,
				render = last_render_ms,
				wait = last_wait_ms,
				os = last_os_ms,
				other = last_other_ms,
				gpu = gpu,
				views = views,
				steps = _steps,
				pipelines = pipelines - _last_pipelines,
				draw_pipelines = draw_pipelines - _last_draw_pipelines,
				vram = (vram[0] - _last_vram[0]) / 1048576.0,
				vram_textures = (vram[1] - _last_vram[1]) / 1048576.0,
				vram_buffers = (vram[2] - _last_vram[2]) / 1048576.0,
				vram_total = vram[0] / 1048576.0,
				inputs = _inputs,
				drawn = render,
				draws = RenderReport.sum_kinds(render, RenderReport.DRAWS),
				triangles = RenderReport.sum_kinds(render, RenderReport.DRAW_TRIS),
				bodies = int(Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS)),
				pairs = int(Performance.get_monitor(Performance.PHYSICS_3D_COLLISION_PAIRS)),
				nodes = nodes,
				added_nodes = nodes - _last_nodes,
				added_objects = objects - _last_objects,
				memory = Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0,
				scene = scene.name if scene else &"",
				players = _player_count(),
				zones = _zones.duplicate(),
				spawned = _spawned.duplicate(),
				notes = noted,
				before = before,
				lead_in = Insights.lead_in(before),
				bodies_2d = int(Performance.get_monitor(Performance.PHYSICS_2D_ACTIVE_OBJECTS)),
				pairs_2d = int(Performance.get_monitor(Performance.PHYSICS_2D_COLLISION_PAIRS)),
				navigation = _navigation(),
				custom = custom_monitors(),
				orphans = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)),
				resources = int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)),
				wait_frames = GPU_FRAMES,
			})
			hitch_record = _pending.back()
		_window_ms.append(frame_ms)
		_note_session_frame(frame_ms, parts, gpu, scene_name, hitched)
		for zone: StringName in _zones:
			_window_zones[zone] = _window_zones.get(zone, 0.0) + _zones[zone]
			_session_zones[zone] = _session_zones.get(zone, 0.0) + _zones[zone]
		_note_trend(now, frame_ms)
		if _capture_left > 0:
			_capture.append(_plain({frame = frame_ms, at = (now - _started_usec) / 1000000.0, parts = parts,
					gpu = gpu, steps = _steps, zones = _zones, spawned = _spawned, scene = scene_name,
					draws = RenderReport.sum_kinds(render, RenderReport.DRAWS), nodes = nodes,
					added_nodes = nodes - _last_nodes, pipelines = pipelines - _last_pipelines, hitch = hitched}))
			_capture_left -= 1
			if _capture_left == 0:
				_finish_capture()
		for i in parts.size():
			_window_parts[i].append(parts[i])
			_window_sums[i] += parts[i]
		_window_parts[parts.size()].append(gpu)
		_window_sums[parts.size()] += gpu
		_window_steps.append(_steps)
		for i in render.size():
			_window_render[i] += render[i]
		_window_draws_most = maxi(_window_draws_most, RenderReport.sum_kinds(render, RenderReport.DRAWS))
		for i in _viewports.size():
			var view_name := _viewport_names[i]
			if not _window_views.has(view_name):
				var sums := PackedFloat64Array()
				sums.resize(render.size())
				_window_views[view_name] = sums
				_window_view_frames[view_name] = 0
			var sums: PackedFloat64Array = _window_views[view_name]
			for k in render.size():
				sums[k] += view_render[i][k]
			_window_views[view_name] = sums
			_window_view_frames[view_name] += 1
		if now - _window_start_usec >= SUMMARY_SECONDS * 1000000.0:
			_summarise(now)
	if not skip:
		_history[_history_at] = frame_ms
		_history_at = (_history_at + 1) % CONTEXT_FRAMES
		_history_count = mini(_history_count + 1, CONTEXT_FRAMES)
		graph_at = (graph_at + 1) % GRAPH_FRAMES
		graph_ms[graph_at] = frame_ms
		graph_hitches[graph_at] = hitch_record
	# A hitch only nudges the average, or one long load would hide the hitches after it.
	average_ms = frame_ms if average_ms == 0.0 else lerpf(average_ms, minf(frame_ms, average_ms * 2.0), AVERAGE_RATE)

	_frame_id += 1
	_frame_usec = now
	_first_usec = 0
	_scripts_end_usec = 0
	_queued_usec.fill(0)
	_draw_start_usec = 0
	_draw_end_usec = 0
	_steps = 0
	_physics_parts.fill(0.0)
	_inputs = 0
	_zones = {}
	_spawned = {}
	_notes = _notes.filter(func(recent: Array) -> bool: return _frame_id - recent[0] < NOTE_FRAMES)
	_last_nodes = nodes
	_last_objects = objects
	_last_pipelines = pipelines
	_last_draw_pipelines = draw_pipelines
	_last_vram = vram


## What a frame's [param parts] were mostly spent on: the biggest few, GPU included.
static func biggest(parts: PackedFloat32Array, gpu: float, count := 1) -> String:
	var order: Array[int] = []
	for i in parts.size() + 1:
		order.append(i)
	var value := func(i: int) -> float: return gpu if i == parts.size() else parts[i]
	order.sort_custom(func(a: int, b: int) -> bool: return value.call(a) > value.call(b))
	var said := PackedStringArray()
	for i in order.slice(0, count):
		var label := "GPU" if i == parts.size() else PART_LABELS[i]
		said.append(label if count == 1 else "%s %.1f" % [label, value.call(i)])
	return ", ".join(said)


## [param parts] grouped as in a HITCH line, with [param steps] physics ticks if not negative.
static func describe(parts: PackedFloat32Array, steps := -1.0) -> String:
	var physics := PackedStringArray()
	for i in range(PHYSICS, PARTS.size()):
		physics.append("%s %.1f" % [PARTS[i].trim_prefix("physics_"), parts[i]])
	return "scripts %.1f (resumed %.1f  process %.1f)  queued %.1f (deferred %.1f  timers %.1f  tweens %.1f  free %.1f)  render %.1f  wait %.1f  os %.1f  physics %.1f%s (%s)" % [
			parts[RESUMED] + parts[PROCESS], parts[RESUMED], parts[PROCESS],
			_sum(parts.slice(DEFERRED, FREE + 1)), parts[DEFERRED], parts[DEFERRED + 1],
			parts[DEFERRED + 2], parts[FREE], parts[RENDER], parts[WAIT], parts[OS_PART],
			_sum(parts.slice(PHYSICS, PARTS.size())), "" if steps < 0.0 else " x%d" % steps if steps == floorf(steps) else " x%.1f" % steps,
			"  ".join(physics)]


## Turns a waiting hitch [param record] into what the [signal hitch] signal gives: its cause
## worked out and its parts by name.
static func _finish(record: Dictionary) -> void:
	record.erase("wait_frames")
	var parts: PackedFloat32Array = record.parts
	record.cause = biggest(parts, record.gpu)
	# Parts by name too, for whoever listens to the signal.
	var named := {}
	for i in mini(parts.size(), PARTS.size()):
		named[PARTS[i]] = parts[i]
	record.parts = named


func _write(record: Dictionary) -> void:
	var parts: PackedFloat32Array = record.parts
	_finish(record)
	last_hitch = record
	last_hitch_usec = _started_usec + int(record.at * 1000000.0)
	_note_session_hitch(record)
	hitch.emit(record)
	_lines += 1
	if _lines > MAX_LINES:
		return
	if _lines == MAX_LINES:
		print("HITCH %d hitches logged; further ones are only counted in the FRAMES lines" % MAX_LINES)
		return
	# Static memory reads 0 in release builds, so it's left off there; Jolt doesn't count bodies.
	var memory := "  mem %.0f MB" % record.memory if record.memory > 0.0 else ""
	var bodies := "" if _jolt else "  bodies %d  pairs %d" % [record.bodies, record.pairs]
	print("HITCH %7.1fs  frame %6.1f ms (avg %5.1f)  mostly %s  %s  gpu %.1f%s  pipelines %+d (%d at draw)  vram %+.1f MB (textures %+.1f  buffers %+.1f, %.0f MB in all)  inputs %d  %s%s  nodes %d (%+d)  objects %+d%s  scene %s  players %d" % [
			record.at, record.frame, record.average, record.cause, describe(parts, record.steps),
			record.gpu, _views(record.views), record.pipelines, record.draw_pipelines, record.vram,
			record.vram_textures, record.vram_buffers, record.vram_total, record.inputs,
			RenderReport.describe_draws(record.drawn), bodies, record.nodes,
			record.added_nodes, record.added_objects, memory, record.scene, record.players] + hitch_extras(record))


## The HITCH line's tail for what [param record] says beyond the frame's parts: zones, scenes
## instanced, notes, the frames before it, 2D physics, navigation, orphans and custom monitors.
## Each is left out when there is nothing to say.
static func hitch_extras(record: Dictionary) -> String:
	var said := PackedStringArray()
	var zones: Dictionary = record.get("zones", {})
	if not zones.is_empty():
		said.append("zones " + Insights.top(zones, 4, true))
	var spawned: Dictionary = record.get("spawned", {})
	if not spawned.is_empty():
		said.append("spawned " + Insights.top(spawned, 3))
	var notes: PackedStringArray = record.get("notes", PackedStringArray())
	if not notes.is_empty():
		said.append("notes \"%s\"" % "\", \"".join(notes))
	var before: PackedFloat32Array = record.get("before", PackedFloat32Array())
	if not before.is_empty():
		var shown := PackedStringArray()
		for ms in before.slice(maxi(0, before.size() - CONTEXT_SHOWN)):
			shown.append("%.0f" % ms)
		var lead: String = record.get("lead_in", "")
		said.append("before %s%s" % [" ".join(shown), " (%s)" % lead if lead != "" else ""])
	if record.get("bodies_2d", 0) > 0 or record.get("pairs_2d", 0) > 0:
		said.append("2d bodies %d  pairs %d" % [record.bodies_2d, record.pairs_2d])
	var navigation: Dictionary = record.get("navigation", {})
	if not navigation.is_empty():
		var nav := PackedStringArray()
		for name: String in navigation:
			nav.append("%s %d" % [name, navigation[name]])
		said.append("nav " + " ".join(nav))
	if record.get("orphans", 0) > 0:
		said.append("orphans %d" % record.orphans)
	var custom: Dictionary = record.get("custom", {})
	if not custom.is_empty():
		var shown := PackedStringArray()
		for name: String in custom:
			var value: Variant = custom[name]
			shown.append("%s %s" % [name, ("%.2f" % value).trim_suffix("0").trim_suffix("0").trim_suffix(".") if value is float else str(value)])
		said.append("custom " + " ".join(shown))
	return "" if said.is_empty() else "  " + "  ".join(said)


## Adds [param at] to [param times], keeping the last [constant PERIOD_KEPT].
static func _keep_time(times: PackedFloat64Array, at: float) -> void:
	times.append(at)
	if times.size() > PERIOD_KEPT:
		times.remove_at(0)


## The last [constant CONTEXT_FRAMES] frame times counted, oldest first.
func history() -> PackedFloat32Array:
	var said := PackedFloat32Array()
	for i in _history_count:
		said.append(_history[(_history_at - _history_count + i + CONTEXT_FRAMES) % CONTEXT_FRAMES])
	return said


## Adds a frame to the trend sample under way, closing it every [constant TREND_SECONDS].
func _note_trend(now: int, frame_ms: float) -> void:
	_trend_frames += 1
	_trend_ms += frame_ms
	if now - _trend_last_usec < TREND_SECONDS * 1000000.0:
		return
	_trend_at.append((now - _started_usec) / 1000000.0)
	var values := PackedFloat64Array([_trend_ms / _trend_frames])
	values.append_array(_counts())
	_trend_values.append(values)
	_trend_frames = 0
	_trend_ms = 0.0
	_trend_last_usec = now


## How much each count (and the frame time) gained a minute over the run, from the trend
## samples: [code]frame_ms[/code] then [constant COUNT_NAMES]. Empty before two samples.
func trends() -> Dictionary:
	if _trend_at.size() < 2:
		return {}
	var said := {}
	var names := PackedStringArray(["frame_ms"]) + COUNT_NAMES
	for k in names.size():
		var ys := PackedFloat64Array()
		for values in _trend_values:
			ys.append(values[k])
		said[names[k]] = Insights.slope(_trend_at, ys) * 60.0
	return said


## The viewports in [param views] (name: [cpu, gpu]) that took a while, costliest first.
static func _views(views: Dictionary) -> String:
	var names := views.keys().filter(func(name: String) -> bool:
		return views[name][0] + views[name][1] >= VIEW_MS)
	if names.size() < 2:
		return ""
	names.sort_custom(func(a: String, b: String) -> bool:
		return views[a][0] + views[a][1] > views[b][0] + views[b][1])
	var said := PackedStringArray()
	for name: String in names.slice(0, 5):
		said.append("%s %.1f/%.1f" % [name, views[name][0], views[name][1]])
	return " [cpu/gpu: %s]" % ", ".join(said)


func _summarise(now: int) -> void:
	var minute_ms := 0.0
	for frame_ms in _window_ms:
		minute_ms += frame_ms
	minute_ms /= maxi(_window_ms.size(), 1)
	for line in summary(now):
		print(line)
	for line in render_summary():
		print(line)
	_window_render.fill(0.0)
	_window_draws_most = 0
	_window_views.clear()
	_window_view_frames.clear()
	_window_vram = last_vram
	_window_ms.clear()
	for times in _window_parts:
		times.clear()
	_window_sums.fill(0.0)
	_window_steps.clear()
	_window_hitches = 0
	_window_start_usec = now
	_window_zones.clear()
	_window_hitch_times.clear()
	var minute := _counts()
	_window_counts = minute.duplicate()
	minute.append(minute_ms)
	_minute_counts.append(minute)
	if _minute_counts.size() > DRIFT_MINUTES + 1:
		_minute_counts.remove_at(0)


func _note_session_frame(frame_ms: float, parts: PackedFloat32Array, gpu: float, scene := "", hitched := false) -> void:
	if scene != "" and (_session_scenes.has(scene) or _session_scenes.size() < MAX_SCENES):
		if not _session_scenes.has(scene):
			var histogram := PackedInt32Array()
			histogram.resize(HISTOGRAM_BUCKETS)
			_session_scenes[scene] = {frames = 0, ms = 0.0, worst = 0.0, hitches = 0, histogram = histogram}
		var stats: Dictionary = _session_scenes[scene]
		stats.frames += 1
		stats.ms += frame_ms
		stats.worst = maxf(stats.worst, frame_ms)
		stats.hitches += 1 if hitched else 0
		stats.histogram[clampi(int(frame_ms / HISTOGRAM_STEP_MS), 0, HISTOGRAM_BUCKETS - 1)] += 1
	if _session_histogram.is_empty():
		_session_histogram.resize(HISTOGRAM_BUCKETS)
		_session_sums.resize(PARTS.size() + 1)
	_session_frames += 1
	_session_ms += frame_ms
	_session_worst_ms = maxf(_session_worst_ms, frame_ms)
	var bucket := clampi(int(frame_ms / HISTOGRAM_STEP_MS), 0, HISTOGRAM_BUCKETS - 1)
	_session_histogram[bucket] += 1
	if bucket == HISTOGRAM_BUCKETS - 1:
		_session_stalls_ms.insert(_session_stalls_ms.bsearch(frame_ms), frame_ms)
		if _session_stalls_ms.size() > MAX_STALLS:
			_session_stalls_ms.remove_at(0)
			_session_stalls_dropped += 1
	for i in mini(parts.size(), PARTS.size()):
		_session_sums[i] += parts[i]
	_session_sums[PARTS.size()] += gpu


## Keeps [param record] if it is among the [constant REPORT_HITCHES] slowest so far.
func _note_session_hitch(record: Dictionary) -> void:
	_session_hitches.append(record)
	if _session_hitches.size() > REPORT_HITCHES:
		_session_hitches.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.frame > b.frame)
		_session_hitches.resize(REPORT_HITCHES)


## The frame time, in ms, that [param quantile] (0 to 1) of the frames counted in
## [param histogram] were at or under: the upper edge of the bucket it falls in, each
## [param step_ms] wide. 0 when nothing was counted.
static func histogram_quantile(histogram: PackedInt32Array, step_ms: float, quantile: float) -> float:
	var total := 0
	for count in histogram:
		total += count
	if total == 0:
		return 0.0
	var wanted := maxi(1, ceili(total * clampf(quantile, 0.0, 1.0)))
	var seen := 0
	for i in histogram.size():
		seen += histogram[i]
		if seen >= wanted:
			return (i + 1) * step_ms
	return histogram.size() * step_ms


## The frame time, in ms, that [param quantile] (0 to 1) of the run's frames were at or under:
## [method histogram_quantile], except that when it falls among the frames too slow for the
## histogram (its last bucket) it is that frame's own time, or the fastest stall still kept if
## that frame's time was let go (see [constant MAX_STALLS]).
func _session_quantile_ms(quantile: float) -> float:
	var kept := _session_stalls_ms.size()
	var stalls := kept + _session_stalls_dropped
	var wanted := maxi(1, ceili(_session_frames * clampf(quantile, 0.0, 1.0)))
	var faster := _session_frames - stalls
	if stalls == 0 or wanted <= faster:
		return histogram_quantile(_session_histogram, HISTOGRAM_STEP_MS, quantile)
	# Kept fastest first, after the ones let go, which were all faster.
	return _session_stalls_ms[clampi(wanted - faster - _session_stalls_dropped, 1, kept) - 1]


## The whole run so far as numbers, for a bot or CI job to hold to a budget: [code]seconds[/code]
## watched, [code]frames[/code] counted (settling and skipped frames are not),
## [code]average_ms[/code] and [code]average_fps[/code], [code]one_percent_low_fps[/code] (from
## the frame time 99% of frames beat, to the nearest [constant HISTOGRAM_STEP_MS], or that
## frame's own time when it is a stall too long for the histogram; see [constant MAX_STALLS]),
## [code]worst_ms[/code], [code]hitches[/code], [code]parts[/code] (each part's average ms, by
## its log name) with [code]gpu_ms[/code], and [code]slowest_hitches[/code], the
## [constant REPORT_HITCHES] slowest with the same fields the [signal hitch] signal gives,
## slowest first. A hitch of the last [constant GPU_FRAMES] frames, still waiting for its GPU
## time (so its [signal hitch] has not been emitted yet), is listed too, with the GPU time known
## so far. Before [method start] everything is zero or empty. Everything in it can be written
## as JSON.
func session_stats() -> Dictionary:
	var frames := _session_frames
	var parts := {}
	for i in PARTS.size():
		parts[PARTS[i]] = _session_sums[i] / frames if frames > 0 else 0.0
	var slow_ms := _session_quantile_ms(0.99)
	var zones := {}
	for zone: StringName in _session_zones:
		zones[String(zone)] = _session_zones[zone] / frames if frames > 0 else 0.0
	var scenes := {}
	for scene: String in _session_scenes:
		var stats: Dictionary = _session_scenes[scene]
		var scene_slow := histogram_quantile(stats.histogram, HISTOGRAM_STEP_MS, 0.99)
		scenes[scene] = {
			frames = stats.frames,
			average_ms = stats.ms / stats.frames,
			average_fps = 1000.0 * stats.frames / stats.ms if stats.ms > 0.0 else 0.0,
			one_percent_low_fps = 1000.0 / scene_slow if scene_slow > 0.0 else 0.0,
			p95_ms = histogram_quantile(stats.histogram, HISTOGRAM_STEP_MS, 0.95),
			p99_ms = scene_slow,
			worst_ms = stats.worst,
			hitches = stats.hitches,
		}
	var counts := {}
	if running:
		var now_counts := _counts()
		for k in COUNT_NAMES.size():
			counts[COUNT_NAMES[k]] = now_counts[k]
	var hitches: Array[Dictionary] = []
	for record in _session_hitches:
		hitches.append(_plain(record))
	# Hitches of the last frames still wait for their GPU time; they are counted, so they are
	# listed too, with the GPU time known so far (a report is often written as the game quits).
	for record in _pending:
		var waiting := record.duplicate()
		_finish(waiting)
		hitches.append(_plain(waiting))
	hitches.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.frame > b.frame)
	if hitches.size() > REPORT_HITCHES:
		hitches.resize(REPORT_HITCHES)
	return {
		seconds = (Time.get_ticks_usec() - _started_usec) / 1000000.0 if running else 0.0,
		frames = frames,
		average_ms = _session_ms / frames if frames > 0 else 0.0,
		average_fps = 1000.0 * frames / _session_ms if _session_ms > 0.0 else 0.0,
		one_percent_low_fps = 1000.0 / slow_ms if slow_ms > 0.0 else 0.0,
		worst_ms = _session_worst_ms,
		hitches = hitch_count,
		parts = parts,
		gpu_ms = _session_sums[PARTS.size()] / frames if frames > 0 else 0.0,
		p50_ms = _session_quantile_ms(0.5),
		p95_ms = _session_quantile_ms(0.95),
		p99_ms = slow_ms,
		zones = zones,
		scenes = scenes,
		hitch_period_s = Insights.period(_session_hitch_times),
		trends = trends(),
		counts = counts,
		custom = custom_monitors(),
		notes = _session_notes.duplicate(),
		slowest_hitches = hitches,
	}


## A copy of a hitch record holding only what JSON can: packed arrays become arrays and names
## become strings.
static func _plain(record: Dictionary) -> Dictionary:
	var plain := {}
	for key: Variant in record:
		var value: Variant = record[key]
		match typeof(value):
			TYPE_STRING_NAME:
				value = String(value)
			TYPE_PACKED_FLOAT32_ARRAY, TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_STRING_ARRAY:
				value = Array(value)
			TYPE_DICTIONARY:
				value = _plain(value)
		plain[String(key)] = value
	return plain


## Writes [method session_stats] to [param path] as JSON, making its folder if need be.
func write_report(path: String) -> Error:
	var folder := path.get_base_dir()
	if folder != "" and not DirAccess.dir_exists_absolute(folder):
		DirAccess.make_dir_recursive_absolute(folder)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify(session_stats(), "\t"))
	file.close()
	return OK


## The FRAMES lines for the frames since the last, at [param now]. Kept cheap, as it runs in a
## frame of its own: the sums were kept frame by frame, and only the slowest few frames are
## looked at again.
func summary(now: int) -> PackedStringArray:
	var total := 0.0
	var worst := 0.0
	var ticks := 0
	for frame_ms in _window_ms:
		total += frame_ms
		worst = maxf(worst, frame_ms)
	for steps in _window_steps:
		ticks += steps
	var count := _window_ms.size()
	var lines := PackedStringArray()
	lines.append("FRAMES %7.1fs  %d frames  avg %.1f fps (%.1f ms)  1%% low %.1f fps  worst %.0f ms  hitches %d" % [
			(now - _started_usec) / 1000000.0, count, 1000.0 * count / maxf(total, 0.001),
			total / maxi(count, 1), one_percent_low(_window_ms), worst, _window_hitches])
	if count > 0:
		var average := PackedFloat32Array()
		for sum in _window_sums:
			average.append(sum / count)
		lines.append("FRAMES          average      %s  gpu %.1f" % [describe(average, float(ticks) / maxi(_window_steps.size(), 1)), average[PARTS.size()]])
		# The slowest 1%, at least one: what the stutter is spent on.
		var wanted := maxi(1, count / 100)
		var sorted := _window_ms.duplicate()
		sorted.sort()
		var cutoff: float = sorted[count - wanted]
		var slowest: Array[int] = []
		for i in count:
			if _window_ms[i] >= cutoff and slowest.size() < wanted:
				slowest.append(i)
		var slow_ms := 0.0
		var slow_ticks := 0
		for i in slowest:
			slow_ms += _window_ms[i]
			if i < _window_steps.size():
				slow_ticks += _window_steps[i]
		var slow := _average_parts(slowest)
		var gpu := slow[PARTS.size()]
		slow.resize(PARTS.size())
		lines.append("FRAMES          slowest 1%%   %d frames at %.1f ms, mostly %s  %s  gpu %.1f" % [
				slowest.size(), slow_ms / slowest.size(), biggest(slow, gpu, 3), describe(slow, float(slow_ticks) / slowest.size()), gpu])
		if not _window_zones.is_empty():
			var zones := {}
			for zone: StringName in _window_zones:
				zones[zone] = _window_zones[zone] / count
			lines.append("FRAMES          zones        %s (ms a frame)" % Insights.top(zones, 8, true))
	var beat := Insights.period(_window_hitch_times)
	if beat > 0.0:
		lines.append("FRAMES          hitches come every %.1f s: a Timer, autosave or periodic job?" % beat)
	lines.append_array(count_lines(_window_counts, _counts(), _minute_counts, total / count if count > 0 else -1.0))
	return lines


## The FRAMES lines on what the game holds: [param now] counts ([constant COUNT_NAMES]) against
## the window's [param start], and a [code]drift[/code] line for any that grew every minute for
## [constant DRIFT_MINUTES] running ([param minutes] are the earlier minutes' counts, with the
## average frame time last), with the frame time if it got slower every minute too.
static func count_lines(start: PackedFloat64Array, now: PackedFloat64Array, minutes: Array[PackedFloat64Array],
		frame_ms := -1.0) -> PackedStringArray:
	var lines := PackedStringArray()
	if start.size() < COUNT_NAMES.size() or now.size() < COUNT_NAMES.size():
		return lines
	var said := PackedStringArray()
	for k in COUNT_NAMES.size():
		# Static memory reads 0 in release builds.
		if COUNT_NAMES[k] == "memory_mb" and now[k] <= 0.0:
			continue
		var format := "%s %.0f (%+.0f)" if COUNT_NAMES[k].ends_with("_mb") else "%s %d (%+d)"
		said.append(format % [COUNT_NAMES[k].trim_suffix("_mb"), now[k], now[k] - start[k]])
	lines.append("FRAMES          holding      %s" % "  ".join(said))
	var drifting := PackedStringArray()
	for k in COUNT_NAMES.size() + 1:
		var values := PackedFloat64Array()
		for minute in minutes:
			if k < minute.size():
				values.append(minute[k])
		if k < COUNT_NAMES.size():
			values.append(now[k])
		elif frame_ms >= 0.0:
			values.append(frame_ms)
		else:
			continue
		if Insights.rising(values, DRIFT_MINUTES):
			var name := COUNT_NAMES[k] if k < COUNT_NAMES.size() else "frame_ms"
			drifting.append("%s %+.0f" % [name, values[-1] - values[values.size() - 1 - DRIFT_MINUTES]])
	if not drifting.is_empty():
		lines.append("FRAMES          drift        up every minute for %d minutes: %s (a leak, or something that keeps piling up?)" % [
				DRIFT_MINUTES, ", ".join(drifting)])
	return lines


## The FRAMES lines on drawing for the frames since the last summary: draw calls on average by
## kind, the most in a frame, each viewport's, and video memory now and gained since.
func render_summary() -> PackedStringArray:
	var count := maxi(_window_ms.size(), 1)
	var average := PackedInt64Array()
	for sum in _window_render:
		average.append(roundi(sum / count))
	var views := PackedStringArray()
	var names := _window_views.keys()
	names.sort_custom(func(a: String, b: String) -> bool: return _window_views[a][0] > _window_views[b][0])
	for name: String in names.slice(0, 5):
		var sums: PackedFloat64Array = _window_views[name]
		var frames := maxi(_window_view_frames[name], 1)
		var stride := RenderReport.DRAW_STRIDE
		if sums[0] + sums[stride] + sums[2 * stride] > 0.0:
			views.append("%s %d/%d/%d" % [name, roundi(sums[0] / frames), roundi(sums[stride] / frames), roundi(sums[2 * stride] / frames)])
	var lines := PackedStringArray()
	lines.append("FRAMES          drawing      average %s  most %d draws  by view (scene/shadows/2d) %s" % [
			RenderReport.describe_draws(average), _window_draws_most,
			", ".join(views)])
	var vram := last_vram
	lines.append("FRAMES          vram         %.0f MB (textures %.0f  buffers %.0f  other %.0f), %+.0f MB since the last" % [
			vram[0] / 1048576.0, vram[1] / 1048576.0, vram[2] / 1048576.0,
			(vram[0] - vram[1] - vram[2]) / 1048576.0, (vram[0] - _window_vram[0]) / 1048576.0])
	return lines


## Logs what the last frame's draw calls were spent on: lines starting [code]DRAWS[/code], from
## [method RenderReport.draws]. Also in the debug menu.
func log_draws() -> PackedStringArray:
	var views := viewport_counts()
	if views.is_empty():
		views["window"] = RenderReport.render_counts(get_tree().root.get_viewport_rid())
	var frame := last_render
	if not running:
		frame = views["window"]
	var lines := RenderReport.draws(get_tree().root, frame, views)
	_log_report(lines)
	return lines


## Logs what holds video memory: lines starting [code]VRAM[/code], from
## [method RenderReport.vram]. Also in the debug menu.
func log_vram() -> PackedStringArray:
	var lines := RenderReport.vram(get_tree().root)
	_log_report(lines)
	return lines


## Measures what the biggest users of video memory take, which no report can see, by turning each
## off for a moment and back on: SDFGI and volumetric fog in each environment, every
## sub-viewport's render buffers, the sun's shadow map, and the window's render buffers. Logs a
## [code]VRAM measured[/code] line for each. Takes a few seconds, and the picture is wrong while
## it does. Also in the debug menu.
func measure_vram() -> PackedStringArray:
	if _measuring:
		return PackedStringArray()
	_measuring = true
	var lines := PackedStringArray(["VRAM measured, turning each off for a moment (%.0f MB in use)" % (last_vram[0] / 1048576.0)])
	var root := get_tree().root
	var environments: Array[Environment] = []
	var environment_names := PackedStringArray()
	for node in root.find_children("*", "WorldEnvironment", true, false):
		var environment := (node as WorldEnvironment).environment
		if environment and not environments.has(environment):
			environments.append(environment)
			environment_names.append(RenderReport.node_label(node))
	for node in root.find_children("*", "Camera3D", true, false):
		var environment := (node as Camera3D).environment
		if environment and not environments.has(environment) and (node as Camera3D).is_visible_in_tree():
			environments.append(environment)
			environment_names.append(RenderReport.node_label(node))
	for i in environments.size():
		var environment := environments[i]
		if environment.sdfgi_enabled:
			lines.append(await _measure_off("SDFGI (%s)" % environment_names[i],
					func() -> void: environment.sdfgi_enabled = false,
					func() -> void: environment.sdfgi_enabled = true))
		if environment.volumetric_fog_enabled:
			lines.append(await _measure_off("volumetric fog (%s)" % environment_names[i],
					func() -> void: environment.volumetric_fog_enabled = false,
					func() -> void: environment.volumetric_fog_enabled = true))
	for node in root.find_children("*", "SubViewport", true, false):
		var sub := node as SubViewport
		var size := sub.size
		if size.x * size.y < 64 * 64:
			continue
		var mode := sub.render_target_update_mode
		lines.append(await _measure_off("sub-viewport %s, %dx%d%s" % [RenderReport.node_label(sub), size.x, size.y,
				"" if sub.disable_3d else " 3D"],
				func() -> void: sub.size = Vector2i(2, 2),
				func() -> void:
					sub.size = size
					sub.render_target_update_mode = mode))
	var sun_size := int(ProjectSettings.get_setting("rendering/lights_and_shadows/directional_shadow/size", 4096))
	var sun_bits := bool(ProjectSettings.get_setting("rendering/lights_and_shadows/directional_shadow/16_bits", true))
	lines.append(await _measure_off("sun shadow map, %dx%d" % [sun_size, sun_size],
			func() -> void: RenderingServer.directional_shadow_atlas_set_size(64, sun_bits),
			func() -> void: RenderingServer.directional_shadow_atlas_set_size(sun_size, sun_bits)))
	# The window can't draw at nothing, so it draws at a quarter size, a sixteenth of the pixels,
	# and what that saved is scaled up to the whole.
	var scale := root.scaling_3d_scale
	var window := root.get_visible_rect().size * scale
	var line := await _measure_off("window's 3D render buffers, %dx%d" % [window.x, window.y],
			func() -> void: root.scaling_3d_scale = scale * 0.25,
			func() -> void: root.scaling_3d_scale = scale, 1.0 / (1.0 - 0.0625))
	lines.append(line)
	_measuring = false
	_log_report(lines)
	return lines


## Measures the video memory freed by [param off] (scaled by [param factor]), then runs
## [param on], as a [code]VRAM measured[/code] line about [param what].
func _measure_off(what: String, off: Callable, on: Callable, factor := 1.0) -> String:
	const FRAMES := 12
	var before := RenderReport.video_memory()
	off.call()
	for i in FRAMES:
		await get_tree().process_frame
	var after := RenderReport.video_memory()
	on.call()
	for i in FRAMES:
		await get_tree().process_frame
	return "VRAM measured %-56s %7.1f MB (textures %.1f  buffers %.1f)" % [what,
			(before[0] - after[0]) * factor / 1048576.0, (before[1] - after[1]) * factor / 1048576.0,
			(before[2] - after[2]) * factor / 1048576.0]


func _log_report(lines: PackedStringArray) -> void:
	# The walk through the scene takes a while: that frame says nothing about the game.
	_skip_frame = true
	for line in lines:
		print(line)


## Each part's average over the window's [param frames], the GPU last.
func _average_parts(frames: Array[int]) -> PackedFloat32Array:
	var average := PackedFloat32Array()
	for times in _window_parts:
		var sum := 0.0
		for i in frames:
			sum += times[i]
		average.append(sum / maxi(frames.size(), 1))
	return average


static func _sum(values: PackedFloat32Array) -> float:
	var total := 0.0
	for value in values:
		total += value
	return total


func _measure(viewport: Viewport) -> void:
	var rid := viewport.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(rid, true)
	_viewports.append(rid)
	_viewport_nodes.append(viewport)
	_viewport_counts.append(PackedInt64Array())
	_viewport_drawn.append(_frame_id)
	var name := "window" if viewport == get_tree().root else str(viewport.name)
	# Generic names say little: the node the viewport is in says more.
	if (name.begins_with("SubViewport") or name.begins_with("@")) and viewport.get_parent():
		name = str(viewport.get_parent().name)
	_viewport_names.append(_number_name(name))
	_viewport_bases.append(name)
	if viewport is SubViewport:
		viewport.tree_exiting.connect(_forget.bind(rid), CONNECT_ONE_SHOT)


## The name for a new viewport called [param name]: the name itself for the first, and with a
## number after it for the next ("name 2", "name 3"...), as split-screen views are often all
## called the same and what is kept by viewport name (a hitch's [code]views[/code], the VIEWS
## line) would hold only one. A viewport keeps its name for as long as it lives, and a name is
## not given again while any viewport called the same is left: after "View 2" is freed the next
## is "View 4", not a second "View 2". Once they are all gone the numbers start over, so each
## level's views are "View" and "View 2", not "View 31" by the end of the night.
func _number_name(name: String) -> String:
	var number := 1
	if _viewport_bases.has(name):
		number = int(_viewport_numbers.get(name, 0)) + 1
	var numbered := name if number == 1 else "%s %d" % [name, number]
	# Another viewport may really be called "View 2".
	while _viewport_names.has(numbered):
		number += 1
		numbered = "%s %d" % [name, number]
	_viewport_numbers[name] = number
	return numbered


## Which viewports drew in the last frame. Godot doesn't say, so: the window and those updated
## always did, disabled ones didn't, and others did if their counts changed, or if without them
## the draw calls fall short of the frame's total.
func _drawn_viewports() -> PackedByteArray:
	var drawn := PackedByteArray()
	drawn.resize(_viewports.size())
	var maybe: Array[int] = []
	var draws := 0
	for v in _viewports.size():
		var counts := RenderReport.render_counts(_viewports[v])
		var sub := _viewport_nodes[v] as SubViewport
		var mode := sub.render_target_update_mode if sub else SubViewport.UPDATE_ALWAYS
		if mode == SubViewport.UPDATE_ALWAYS or (mode != SubViewport.UPDATE_DISABLED and counts != _viewport_counts[v]):
			drawn[v] = 1
			draws += RenderReport.sum_kinds(counts, RenderReport.DRAWS)
		elif mode != SubViewport.UPDATE_DISABLED:
			maybe.append(v)
		_viewport_counts[v] = counts
	var total := int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
	for v in maybe:
		if draws >= total:
			break
		drawn[v] = 1
		draws += RenderReport.sum_kinds(_viewport_counts[v], RenderReport.DRAWS)
	for v in _viewports.size():
		if drawn[v]:
			_viewport_drawn[v] = _frame_id
	return drawn


## Each viewport's counts in the last frame (name: counts), or nothing for one that didn't draw.
func viewport_counts() -> Dictionary:
	var views := {}
	for v in _viewports.size():
		if _viewport_drawn[v] == _frame_id - 1:
			views[_viewport_names[v]] = _viewport_counts[v]
	return views


func _forget(rid: RID) -> void:
	var index := _viewports.find(rid)
	if index >= 0:
		_viewports.remove_at(index)
		_viewport_names.remove_at(index)
		_viewport_bases.remove_at(index)
		_viewport_nodes.remove_at(index)
		_viewport_counts.remove_at(index)
		_viewport_drawn.remove_at(index)


func _on_node_added(node: Node) -> void:
	# A node with a scene file is the root of an instanced scene; its children don't have one.
	if node.scene_file_path != "":
		var scene := node.scene_file_path.get_file()
		_spawned[scene] = _spawned.get(scene, 0) + 1
	if node is SubViewport:
		_measure(node as SubViewport)


## Shaders compiled into pipelines so far, for every reason.
static func _pipelines() -> int:
	return int(Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_CANVAS)
			+ Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_MESH)
			+ Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_SURFACE)
			+ Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_DRAW)
			+ Performance.get_monitor(Performance.PIPELINE_COMPILATIONS_SPECIALIZATION))


## Players in the game, from a [code]Net[/code] autoload's [code]players[/code] if there is one.
func _player_count() -> int:
	var net := get_node_or_null(^"/root/Net")
	if net == null:
		return 0
	var players: Variant = net.get(&"players")
	return players.size() if players is Dictionary or players is Array else 0
