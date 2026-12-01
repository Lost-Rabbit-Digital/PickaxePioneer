extends CanvasLayer
## The LRD Profiler Debugger's on-screen overlay, shown and hidden from the debug menu (held [kbd]`[/kbd]). Three
## panels in the top-right corner:
## [br]- FPS: frame rate and frame time, the average, 1% and 0.1% lows, and a graph of the last
## frames coloured by how they did.
## [br]- Frame: where the time went (scripts, physics, render, GPU, other; see the profiler's
## own notes), as a stacked graph with the GPU drawn as a line over it.
## [br]- Drawing: draw calls in the last frame, split into the 3D scene, shadows and 2D, the
## triangles, and video memory in use (textures, buffers). Log the draw call and video memory
## reports from the debug menu to see what they're spent on.
## [br]- Hitches: how many, the worst, and what the last one was mostly spent on (the profiler's
## finest part, such as "physics solver" or "deferred calls").
## [br]- Recent frames: the profiler's last frames as bars, hitches in red. Click near one to
## see its breakdown (needs a visible mouse).
##
## Its look follows Profily (a Godot port of Graphy): the colours, the rounded translucent
## panels, Roboto and the graph style. Both are MIT; see [code]LICENSE-Profily.md[/code].

## Profily's good / caution / critical colours, for frame rates at or above [constant GOOD_FPS],
## at or above [constant CAUTION_FPS], and below.
const GOOD := Color(0.2083, 0.6792, 0.6219)
const CAUTION := Color(0.9137, 0.7686, 0.4157)
const CRITICAL := Color(0.9059, 0.4353, 0.3176)
const GOOD_FPS := 60.0
const CAUTION_FPS := 30.0
## The frame's parts, in Profily's RAM, VRAM and scene graph colours.
const SCRIPTS_COLOR := Color(0.9451, 0.3569, 0.7098)
const PHYSICS_COLOR := Color(0.9961, 0.8941, 0.251)
const RENDER_COLOR := Color(0.0, 0.7333, 0.9765)
const GPU_COLOR := Color(1.0, 0.65, 0.25)
const OTHER_COLOR := Color(0.8, 0.8, 0.8)
const BACKGROUND := Color(0.0, 0.0, 0.0, 0.333333)

## Panels are laid out at this size and scaled down by [constant UI_SCALE], as Profily does.
const UI_SCALE := 0.66
const WIDTH := 330.0
const SIDE_MARGIN := 10.0
const SPACING := 8.0
## Frames kept for the average and lows, and drawn in the graphs.
const SAMPLES := 1024
const GRAPH_POINTS := 150
## Times a second the numbers change.
const TEXT_RATE := 3.0

## The overlay's faces, loaded when it is first built rather than preloaded. A game that keeps
## fonts in Git LFS can be cloned without them; a preload of a pointer file fails to parse, and
## this script is preloaded by the autoload, so the whole profiler (and the game's boot) would go
## with it. Missing, the overlay falls back to the theme's font.
const REGULAR_PATH := "res://addons/lrd_profiler_debugger/fonts/Roboto-Regular.ttf"
const BOLD_PATH := "res://addons/lrd_profiler_debugger/fonts/Roboto-Bold.ttf"
static var _regular: Font = null
static var _bold: Font = null
const RenderReport := preload("render_report.gd")

## The profiler whose numbers are shown.
var watch: Node

var _root: Control
var _fps_label: Label
var _ms_label: Label
var _avg_label: Label
var _one_percent_label: Label
var _zero1_percent_label: Label
var _part_labels: Array[Label] = []
var _frame_label: Label
var _draws_label: Label
var _tris_label: Label
var _draw_kinds_label: Label
var _vram_label: Label
var _hitch_count_label: Label
var _worst_label: Label
var _last_label: Label
var _fps_graph: Graph
var _recent: Recent
var _picked_label: Label
var _frame_graph: Graph

## Frame rate of each of the last [constant SAMPLES] frames, round and round.
var _fps_samples := PackedFloat32Array()
var _sample_at := 0
var _sample_count := 0
var _text_time := 0.0
var _text_frames := 0
## Each part's time summed since the numbers last changed: scripts, physics, render, other, gpu.
var _part_sums := PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0])
var _worst_hitch := 0.0
var _fps_peak := 0.0
var _ms_peak := 0.0


## A graph in Profily's style: columns of the last values, oldest on the left, each a solid cap
## over a fill that fades towards the bottom, fading out at the sides, with level lines across.
class Graph extends Control:
	const HEAD := 3.0
	const FILL := 0.3
	const EDGE_FADE := 0.03

	## One ring of values per stacked series, oldest first from [member at].
	var series: Array[PackedFloat32Array] = []
	var colors: Array[Color] = []
	## When set, the single series is coloured column by column by these levels, like Profily's
	## FPS graph: above [member good] good, above [member caution] caution, else critical.
	var by_level := false
	## Values drawn as a line over the columns, or empty.
	var line := PackedFloat32Array()
	var line_color := Color.WHITE
	## Lines across: value and colour.
	var levels: Array = []
	## The value at the top of the graph.
	var top := 1.0
	var at := 0

	func _init(count: int, points: int) -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		for i in count:
			var ring := PackedFloat32Array()
			ring.resize(points)
			series.append(ring)

	func push(values: PackedFloat32Array, line_value := 0.0) -> void:
		for i in series.size():
			series[i][at] = values[i]
		if not line.is_empty():
			line[at] = line_value
		at = (at + 1) % series[0].size()
		queue_redraw()

	func _draw() -> void:
		var points: int = series[0].size()
		var w := size.x
		var h := size.y
		var vertices := PackedVector2Array()
		var vertex_colors := PackedColorArray()
		var indices := PackedInt32Array()
		var line_points := PackedVector2Array()
		for column in points:
			var i := (at + column) % points
			var x0 := w * column / points
			var x1 := w * (column + 1) / points
			var fade := _fade(float(column) / points) * _fade(float(column + 1) / points)
			var bottom := 0.0
			for s in series.size():
				var value := minf(series[s][i] / top, 1.0 - bottom / h)
				if value <= 0.0:
					continue
				var color := colors[s]
				if by_level:
					color = colors[0] if series[s][i] > levels[1][0] else colors[1] if series[s][i] > levels[0][0] else colors[2]
				var y_top := bottom + value * h
				var cap := maxf(bottom, y_top - HEAD)
				# Fill fading out downwards, then the solid cap.
				var fill_top := color
				fill_top.a *= FILL * fade
				var fill_bottom := color
				fill_bottom.a *= (FILL * 0.15 if series.size() > 1 else 0.0) * fade
				_quad(vertices, vertex_colors, indices, x0, x1, h - bottom, h - cap, fill_bottom, fill_top)
				var solid := color
				solid.a *= fade
				_quad(vertices, vertex_colors, indices, x0, x1, h - cap, h - y_top, solid, solid)
				bottom = y_top
			if not line.is_empty():
				line_points.append(Vector2((x0 + x1) * 0.5, h - clampf(line[i] / top, 0.0, 1.0) * h))
		if not indices.is_empty():
			RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), indices, vertices, vertex_colors)
		for level: Array in levels:
			var y := h - clampf(level[0] / top, 0.0, 1.0) * h
			draw_rect(Rect2(0.0, y - 1.0, w, 2.0), level[1])
		if line_points.size() > 1:
			draw_polyline(line_points, line_color, 2.0, true)

	func _fade(x: float) -> float:
		if x < EDGE_FADE:
			return x / EDGE_FADE
		if x > 1.0 - EDGE_FADE:
			return (1.0 - x) / EDGE_FADE
		return 1.0

	static func _quad(vertices: PackedVector2Array, vertex_colors: PackedColorArray, indices: PackedInt32Array,
			x0: float, x1: float, y_bottom: float, y_top: float, bottom: Color, top_color: Color) -> void:
		var first := vertices.size()
		vertices.append_array([Vector2(x0, y_bottom), Vector2(x1, y_bottom), Vector2(x1, y_top), Vector2(x0, y_top)])
		vertex_colors.append_array([bottom, bottom, top_color, top_color])
		indices.append_array([first, first + 1, first + 2, first, first + 2, first + 3])


## The profiler's recent frames ([member LRDProfilerDebugger.graph_ms]) as bars, the hitches red,
## that says what a clicked hitch was spent on.
class Recent extends Control:
	const PICK_COLUMNS := 4
	var watch: Node
	var picked: Label
	## The hitch picked, kept until another is.
	var record: Dictionary = {}

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP

	func _draw() -> void:
		var times: PackedFloat32Array = watch.graph_ms
		var count := times.size()
		if count == 0:
			return
		var top := 1000.0 / CAUTION_FPS * 1.5
		for ms in times:
			top = maxf(top, ms)
		var w := size.x / count
		for column in count:
			var i := (int(watch.graph_at) + 1 + column) % count
			var h := clampf(times[i] / top, 0.0, 1.0) * size.y
			var hitch: Variant = watch.graph_hitches[i]
			var color := CRITICAL if hitch != null else GOOD if times[i] <= 1000.0 / GOOD_FPS else CAUTION
			if hitch != null and is_same(hitch, record):
				color = Color.WHITE
			draw_rect(Rect2(column * w, size.y - h, maxf(w, 1.0), h), color)
		var y := size.y - (1000.0 / GOOD_FPS) / top * size.y
		draw_line(Vector2(0, y), Vector2(size.x, y), Color(GOOD, 0.6), 1.0)

	func _gui_input(event: InputEvent) -> void:
		var click := event as InputEventMouseButton
		if click == null or not click.pressed or click.button_index != MOUSE_BUTTON_LEFT:
			return
		var count: int = watch.graph_ms.size()
		var column := int(click.position.x / size.x * count)
		var best: Variant = null
		for offset in range(-PICK_COLUMNS, PICK_COLUMNS + 1):
			var at := column + offset
			if at < 0 or at >= count:
				continue
			var hitch: Variant = watch.graph_hitches[(int(watch.graph_at) + 1 + at) % count]
			if hitch != null and (best == null or absi(offset) < absi(best[1])):
				best = [hitch, offset]
		record = best[0] if best != null else {}
		picked.text = describe(record)
		accept_event()
		queue_redraw()

	## One hitch as the overlay shows it: time, cause, biggest parts and what came with it.
	func describe(hitch: Dictionary) -> String:
		if hitch.is_empty():
			return "Click a red bar to see that hitch"
		var parts: Variant = hitch.parts
		var biggest := ""
		if parts is Dictionary:
			var names: Array = parts.keys()
			names.sort_custom(func(a: String, b: String) -> bool: return parts[a] > parts[b])
			var said := PackedStringArray()
			for name: String in names.slice(0, 3):
				said.append("%s %.1f" % [name, parts[name]])
			biggest = ", ".join(said)
		return "%d ms at %.1fs, %s
%s  gpu %.1f%s" % [roundi(hitch.frame), hitch.at, hitch.get("cause", "waiting for GPU time"),
				biggest, hitch.gpu, watch.hitch_extras(hitch).replace("  ", "
")]


func _ready() -> void:
	layer = 128
	process_mode = Node.PROCESS_MODE_ALWAYS
	_fps_samples.resize(SAMPLES)
	_root = Control.new()
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.scale = Vector2(UI_SCALE, UI_SCALE)
	add_child(_root)
	var y := 0.0
	y += _build_fps(y) + SPACING
	y += _build_frame(y) + SPACING
	y += _build_drawing(y) + SPACING
	y += _build_hitches(y) + SPACING
	_build_recent(y)
	get_viewport().size_changed.connect(_place)
	_place()


func _place() -> void:
	var width := get_viewport().get_visible_rect().size.x
	_root.position = Vector2(width - (WIDTH + SIDE_MARGIN) * UI_SCALE, SIDE_MARGIN * UI_SCALE)


func _build_fps(y: float) -> float:
	var panel := _panel(y, 172.6)
	_fps_label = _label(panel, Rect2(15, 2, 85, 44), font(true), 35, "0")
	_label(panel, Rect2(105, 11, 60, 30), font(false), 25, "FPS")
	_ms_label = _label(panel, Rect2(165, 9, 150, 32), font(false), 28, "0.0 ms", HORIZONTAL_ALIGNMENT_RIGHT)
	_avg_label = _label(panel, Rect2(15, 44, 100, 26), font(false), 25, "AVG 0")
	_one_percent_label = _label(panel, Rect2(115, 44, 100, 26), font(false), 25, "1% 0", HORIZONTAL_ALIGNMENT_CENTER)
	_zero1_percent_label = _label(panel, Rect2(215, 44, 100, 26), font(false), 25, "0.1% 0", HORIZONTAL_ALIGNMENT_RIGHT)
	_fps_graph = Graph.new(1, GRAPH_POINTS)
	_fps_graph.by_level = true
	_fps_graph.colors = [GOOD, CAUTION, CRITICAL]
	_fps_graph.levels = [[CAUTION_FPS, CAUTION], [GOOD_FPS, GOOD], [0.0, Color.WHITE]]
	_fps_graph.position = Vector2(15, 74)
	_fps_graph.size = Vector2(300, 88.6)
	panel.add_child(_fps_graph)
	return 172.6


func _build_frame(y: float) -> float:
	var panel := _panel(y, 166.3)
	var parts := [["Scripts", SCRIPTS_COLOR], ["Physics", PHYSICS_COLOR], ["Render", RENDER_COLOR],
			["GPU", GPU_COLOR], ["Other", OTHER_COLOR]]
	for i in parts.size():
		var label := _label(panel, Rect2(15 + 150 * (i % 2), 4 + 28 * (i / 2), 150, 26), font(false), 25, "0.0 " + parts[i][0])
		label.add_theme_color_override(&"font_color", parts[i][1])
		_part_labels.append(label)
	_frame_label = _label(panel, Rect2(165, 60, 150, 26), font(true), 25, "0.0 ms", HORIZONTAL_ALIGNMENT_RIGHT)
	_frame_graph = Graph.new(4, GRAPH_POINTS)
	_frame_graph.colors = [SCRIPTS_COLOR, PHYSICS_COLOR, RENDER_COLOR, OTHER_COLOR]
	_frame_graph.line.resize(GRAPH_POINTS)
	_frame_graph.line_color = GPU_COLOR
	# The frame times of 60 and 30 fps.
	_frame_graph.levels = [[1000.0 / GOOD_FPS, GOOD], [1000.0 / CAUTION_FPS, CAUTION]]
	_frame_graph.position = Vector2(15, 92)
	_frame_graph.size = Vector2(300, 64.3)
	panel.add_child(_frame_graph)
	return 166.3


func _build_drawing(y: float) -> float:
	var panel := _panel(y, 100.0)
	_draws_label = _label(panel, Rect2(15, 2, 85, 44), font(true), 35, "0")
	_draws_label.add_theme_color_override(&"font_color", RENDER_COLOR)
	_label(panel, Rect2(105, 11, 80, 30), font(false), 25, "DRAWS")
	_tris_label = _label(panel, Rect2(195, 13, 120, 26), font(false), 20, "0k tris", HORIZONTAL_ALIGNMENT_RIGHT)
	_draw_kinds_label = _label(panel, Rect2(15, 46, 300, 24), font(false), 20, "")
	_vram_label = _label(panel, Rect2(15, 72, 300, 24), font(false), 20, "")
	_vram_label.add_theme_color_override(&"font_color", GPU_COLOR)
	return 100.0


func _build_hitches(y: float) -> float:
	var panel := _panel(y, 100.0)
	_hitch_count_label = _label(panel, Rect2(15, 2, 85, 44), font(true), 35, "0")
	_label(panel, Rect2(105, 11, 120, 30), font(false), 25, "HITCHES")
	_worst_label = _label(panel, Rect2(15, 44, 300, 26), font(false), 22, "None yet")
	_last_label = _label(panel, Rect2(15, 70, 300, 26), font(false), 22, "")
	return 100.0


func _build_recent(y: float) -> float:
	var panel := _panel(y, 260.0)
	_label(panel, Rect2(15, 4, 300, 26), font(false), 22, "RECENT FRAMES")
	_recent = Recent.new()
	_recent.watch = watch
	_recent.position = Vector2(15, 32)
	_recent.size = Vector2(300, 70)
	panel.add_child(_recent)
	_picked_label = _label(panel, Rect2(15, 106, 300, 150), font(false), 17, "")
	_picked_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_picked_label.clip_text = true
	_recent.picked = _picked_label
	_picked_label.text = _recent.describe({})
	return 260.0


func _panel(y: float, height: float) -> Panel:
	var panel := Panel.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.position = Vector2(0, y)
	panel.size = Vector2(WIDTH, height)
	var style := StyleBoxFlat.new()
	style.bg_color = BACKGROUND
	style.set_corner_radius_all(10)
	style.anti_aliasing = true
	panel.add_theme_stylebox_override(&"panel", style)
	_root.add_child(panel)
	return panel


## The bold or regular face; Godot's own fallback font when its file is not there.
static func font(bold: bool) -> Font:
	if bold:
		if _bold == null and ResourceLoader.exists(BOLD_PATH):
			_bold = load(BOLD_PATH) as Font
		return _bold if _bold != null else ThemeDB.fallback_font
	if _regular == null and ResourceLoader.exists(REGULAR_PATH):
		_regular = load(REGULAR_PATH) as Font
	return _regular if _regular != null else ThemeDB.fallback_font


func _label(parent: Control, rect: Rect2, face: Font, font_size: int, text: String,
		align := HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.position = rect.position
	label.size = rect.size
	label.horizontal_alignment = align
	label.add_theme_font_override(&"font", face)
	label.add_theme_font_size_override(&"font_size", font_size)
	label.text = text
	parent.add_child(label)
	return label


func _process(_delta: float) -> void:
	var frame_ms: float = maxf(watch.last_frame_ms, 0.001)
	var fps := 1000.0 / frame_ms
	_fps_samples[_sample_at] = fps
	_sample_at = (_sample_at + 1) % SAMPLES
	_sample_count = mini(_sample_count + 1, SAMPLES)
	var physics: float = watch.last_physics_ms
	var parts := PackedFloat32Array([watch.last_scripts_ms, physics, watch.last_render_ms, watch.last_other_ms])
	var gpu: float = watch.last_gpu_ms
	for i in 4:
		_part_sums[i] += parts[i]
	_part_sums[4] += gpu

	# The graphs' tops follow a new peak at once but come down slowly, so they don't jump about.
	_fps_graph.push(PackedFloat32Array([fps]))
	var fps_max := 0.0
	for value in _fps_graph.series[0]:
		fps_max = maxf(fps_max, value)
	_fps_peak = fps_max if fps_max >= _fps_peak else maxf(_fps_peak - 1.0, fps_max)
	_fps_graph.top = maxf(_fps_peak, GOOD_FPS * 1.1)
	_fps_graph.levels[2][0] = _average_fps()

	_frame_graph.push(parts, gpu)
	var ms_max := 0.0
	for column in GRAPH_POINTS:
		var total := 0.0
		for ring in _frame_graph.series:
			total += ring[column]
		ms_max = maxf(ms_max, maxf(total, _frame_graph.line[column]))
	_ms_peak = ms_max if ms_max >= _ms_peak else maxf(_ms_peak * 0.995, ms_max)
	_frame_graph.top = maxf(_ms_peak, 1000.0 / CAUTION_FPS * 1.1)

	_recent.queue_redraw()
	_text_time += frame_ms / 1000.0
	_text_frames += 1
	if _text_time >= 1.0 / TEXT_RATE:
		_update_text()


func _update_text() -> void:
	var fps := _text_frames / _text_time
	_fps_label.text = "%d" % roundi(fps)
	_ms_label.text = "%.1f ms" % (_text_time * 1000.0 / _text_frames)
	_color(_fps_label, fps)
	_color(_ms_label, fps)
	var average := _average_fps()
	var sorted := _fps_samples.slice(0, _sample_count)
	sorted.sort()
	var worst := maxi(1, _sample_count / 100)
	var low := 0.0
	for i in worst:
		low += sorted[i]
	low /= worst
	var lowest: float = sorted[0] if _sample_count > 0 else 0.0
	_avg_label.text = "AVG %d" % roundi(average)
	_one_percent_label.text = "1%% %d" % roundi(low)
	_zero1_percent_label.text = "0.1%% %d" % roundi(lowest)
	_color(_avg_label, average)
	_color(_one_percent_label, low)
	_color(_zero1_percent_label, lowest)

	var names := ["Scripts", "Physics", "Render", "GPU", "Other"]
	var order := [0, 1, 2, 4, 3]
	for i in 5:
		_part_labels[i].text = "%.1f %s" % [_part_sums[order[i]] / _text_frames, names[i]]
	_frame_label.text = "%.1f ms" % (_text_time * 1000.0 / _text_frames)
	_color(_frame_label, fps)
	_part_sums.fill(0.0)
	_text_time = 0.0
	_text_frames = 0

	var render: PackedInt64Array = watch.last_render
	if render.size() == RenderReport.DRAW_KINDS.size() * RenderReport.DRAW_STRIDE:
		var stride := RenderReport.DRAW_STRIDE
		_draws_label.text = "%d" % RenderReport.sum_kinds(render, RenderReport.DRAWS)
		_tris_label.text = "%.0fk tris" % (RenderReport.sum_kinds(render, RenderReport.DRAW_TRIS) / 1000.0)
		_draw_kinds_label.text = "scene %d  shadows %d  2D %d" % [render[RenderReport.DRAWS],
				render[stride + RenderReport.DRAWS], render[2 * stride + RenderReport.DRAWS]]
	var vram: PackedFloat64Array = watch.last_vram
	_vram_label.text = "VRAM %.0f MB: tex %.0f, buf %.0f" % [vram[0] / 1048576.0, vram[1] / 1048576.0, vram[2] / 1048576.0]

	var count: int = watch.hitch_count
	_hitch_count_label.text = "%d" % count
	_hitch_count_label.add_theme_color_override(&"font_color", GOOD if count == 0 else CRITICAL)
	var hitch: Dictionary = watch.last_hitch
	if hitch.is_empty():
		return
	_worst_hitch = maxf(_worst_hitch, hitch.frame)
	_worst_label.text = "Worst %d ms" % roundi(_worst_hitch)
	_worst_label.add_theme_color_override(&"font_color", CRITICAL)
	var ago := (Time.get_ticks_usec() - int(watch.last_hitch_usec)) / 1000000.0
	_last_label.text = "Last %d ms, %s, %s ago" % [roundi(hitch.frame), hitch.cause, _ago(ago)]
	_last_label.add_theme_color_override(&"font_color", CAUTION if ago > 10.0 else CRITICAL)


func _average_fps() -> float:
	if _sample_count == 0:
		return 0.0
	var total := 0.0
	for i in _sample_count:
		total += _fps_samples[i]
	return total / _sample_count


static func _ago(seconds: float) -> String:
	if seconds < 60.0:
		return "%ds" % int(seconds)
	return "%dm" % int(seconds / 60.0)


func _color(label: Label, fps: float) -> void:
	var color := CRITICAL
	if roundi(fps) >= GOOD_FPS:
		color = GOOD
	elif roundi(fps) >= CAUTION_FPS:
		color = CAUTION
	label.add_theme_color_override(&"font_color", color)
