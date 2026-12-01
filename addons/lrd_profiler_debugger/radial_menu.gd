extends Control
## The LRD Profiler Debugger's debug menu: a ring of options around the middle of the screen,
## shown while [kbd]`[/kbd] (backtick) is held. Moving the mouse points at an option and letting
## go of the key picks it; letting go with the pointer still in the middle, or pressing
## [kbd]Esc[/kbd], picks nothing. The mouse stays captured, so the pointer is steered by how far
## the mouse moves rather than where the cursor is.
##
## An option with [code]options[/code] of its own is a sub-menu, marked with a notch on its rim:
## pushing the pointer out to the rim (or clicking) opens it, with a Back slice at the top.
##
## Styled like the overlay, after Profily: translucent black, Roboto, the good colour for the
## option pointed at. The ring-with-a-highlighted-arc layout follows godot-radial-menu by Will
## Whitty (MIT), drawn here on the CPU.

const Overlay := preload("overlay.gd")
## Outer radius as a share of the screen's height, and the hole in the middle as a share of that.
const RADIUS := 0.3
const HOLE := 0.42
## How far into the hole the pointer must go before it points at anything.
const DEAD_ZONE := 0.35
## How far out, as a share of the outer radius, the pointer must be pushed to open a sub-menu.
const RIM := 0.92
const ARC_POINTS := 32
const DIVIDER := Color(1.0, 1.0, 1.0, 0.12)
const HINT := Color(1.0, 1.0, 1.0, 0.6)
## Profily's black, a little denser: the menu sits over the middle of the scene, often sky.
const BACKGROUND := Color(0.0, 0.0, 0.0, 0.5)

## Each option's [code]label[/code] and [code]action[/code] (or [code]options[/code] for a
## sub-menu), clockwise from the top.
var items: Array[Dictionary] = []
## The option pointed at, or -1.
var hovered := -1
## The sub-menu open now, as the labels leading to it, top level first; empty at the top.
var path: PackedStringArray = []

## The rings above the one shown, for Back.
var _parents: Array = []

var _pointer := Vector2.ZERO


## Which of [param count] options, laid clockwise from the top, a pointer [param offset] from the
## middle points at, or -1 inside [param dead_zone].
static func index_at(offset: Vector2, count: int, dead_zone: float) -> int:
	if count <= 0 or offset.length() < dead_zone:
		return -1
	var angle := fposmod(offset.angle() + PI / 2.0, TAU)
	return roundi(angle / (TAU / count)) % count


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)
	visible = false


## Shows the menu with [param options], pointing at nothing.
func open(options: Array[Dictionary]) -> void:
	items = options
	_parents.clear()
	path.clear()
	_pointer = Vector2.ZERO
	hovered = -1
	visible = true
	queue_redraw()


## Whether [param item] opens a ring rather than running something.
static func is_submenu(item: Dictionary) -> bool:
	return item.has("options") or item.get("back", false)


## Opens the sub-menu pointed at, or goes back up on Back. Does nothing on a plain option.
func enter() -> void:
	if hovered < 0 or hovered >= items.size() or not is_submenu(items[hovered]):
		return
	var item := items[hovered]
	if item.get("back", false):
		items = _parents.pop_back()
		path.remove_at(path.size() - 1)
	else:
		_parents.append(items)
		path.append(item.label)
		var ring: Array[Dictionary] = [{label = "Back", back = true}]
		ring.append_array(item.options)
		items = ring
	_pointer = Vector2.ZERO
	hovered = -1
	queue_redraw()


## Hides the menu and gives back the option pointed at, or an empty dictionary.
func close() -> Dictionary:
	visible = false
	if hovered < 0 or hovered >= items.size() or is_submenu(items[hovered]):
		return {}
	return items[hovered]


## Moves the pointer by a mouse movement.
func move(relative: Vector2) -> void:
	_pointer = (_pointer + relative).limit_length(_outer())
	hovered = index_at(_pointer, items.size(), _inner() * DEAD_ZONE)
	if hovered >= 0 and is_submenu(items[hovered]) and _pointer.length() >= _outer() * RIM:
		enter()
	queue_redraw()


func _outer() -> float:
	return maxf(size.y, 360.0) * RADIUS


func _inner() -> float:
	return _outer() * HOLE


func _draw() -> void:
	var middle := size / 2.0
	var outer := _outer()
	var inner := _inner()
	var count := items.size()
	var font_size := roundi(outer * 0.085)
	var step := TAU / maxi(count, 1)
	for i in count:
		var from := -PI / 2.0 + step * (i - 0.5)
		var to := from + step
		var ring := PackedVector2Array()
		for p in ARC_POINTS + 1:
			ring.append(middle + Vector2.from_angle(lerpf(from, to, float(p) / ARC_POINTS)) * outer)
		for p in range(ARC_POINTS, -1, -1):
			ring.append(middle + Vector2.from_angle(lerpf(from, to, float(p) / ARC_POINTS)) * inner)
		var lit := i == hovered
		var fill := Overlay.GOOD if lit else BACKGROUND
		if lit:
			fill.a = 0.55
		draw_colored_polygon(ring, fill)
		if lit:
			draw_arc(middle, outer - 3.0, from, to, ARC_POINTS, Overlay.GOOD, 6.0, true)
		if is_submenu(items[i]):
			# A notch on the rim: push out through it to open the ring.
			var mid := from + step / 2.0
			var out := 1.0 if items[i].has("options") else -1.0
			var tip := middle + Vector2.from_angle(mid) * (outer - 10.0 + 8.0 * out)
			var base := middle + Vector2.from_angle(mid) * (outer - 10.0 - 8.0 * out)
			var side := Vector2.from_angle(mid + PI / 2.0) * 9.0
			draw_colored_polygon(PackedVector2Array([tip, base + side, base - side]), Color.WHITE if lit else HINT)
		if count > 1:
			draw_line(middle + Vector2.from_angle(from) * inner, middle + Vector2.from_angle(from) * outer, DIVIDER, 2.0, true)
		# The label, wrapped to fit across its slice.
		var centre := middle + Vector2.from_angle(from + step / 2.0) * (inner + outer) / 2.0
		var width := minf(outer - inner, 2.0 * sin(minf(step, PI) / 2.0) * (inner + outer) / 2.0) * 0.95
		var font: Font = Overlay.font(true) if lit else Overlay.font(false)
		var text: String = items[i].label
		var text_size := font.get_multiline_string_size(text, HORIZONTAL_ALIGNMENT_CENTER, width, font_size)
		draw_multiline_string(font, centre - Vector2(width / 2.0, text_size.y / 2.0 - font.get_ascent(font_size)),
				text, HORIZONTAL_ALIGNMENT_CENTER, width, font_size, -1, Color.WHITE)

	# The middle: what's pointed at, and how to pick it.
	var disc := PackedVector2Array()
	for p in ARC_POINTS * 2:
		disc.append(middle + Vector2.from_angle(TAU * p / (ARC_POINTS * 2)) * (inner - 8.0))
	draw_colored_polygon(disc, BACKGROUND)
	var title: String = items[hovered].label if hovered >= 0 else (path[path.size() - 1] if not path.is_empty() else "Debug")
	var hint := "Point at an option"
	if hovered >= 0:
		if items[hovered].get("back", false):
			hint = "Push out to go back"
		elif is_submenu(items[hovered]):
			hint = "Push out to open"
		else:
			hint = "Let go to pick"
	var title_size := roundi(font_size * 1.15)
	var title_width := (inner - 8.0) * 1.7
	var title_height := Overlay.font(true).get_multiline_string_size(title, HORIZONTAL_ALIGNMENT_CENTER, title_width, title_size).y
	draw_multiline_string(Overlay.font(true), middle - Vector2(title_width / 2.0, title_height / 2.0 + font_size * 0.4 - Overlay.font(true).get_ascent(title_size)),
			title, HORIZONTAL_ALIGNMENT_CENTER, title_width, title_size, -1, Overlay.GOOD if hovered >= 0 else Color.WHITE)
	var hint_size := roundi(font_size * 0.7)
	draw_string(Overlay.font(false), middle + Vector2(-title_width / 2.0, title_height / 2.0 + font_size * 0.2 + Overlay.font(false).get_ascent(hint_size) * 0.5),
			hint, HORIZONTAL_ALIGNMENT_CENTER, title_width, hint_size, HINT)
	# The pointer.
	draw_circle(middle + _pointer, 6.0, Color.WHITE, true, -1.0, true)
	draw_circle(middle + _pointer, 6.0, Color(0.0, 0.0, 0.0, 0.5), false, 2.0, true)
