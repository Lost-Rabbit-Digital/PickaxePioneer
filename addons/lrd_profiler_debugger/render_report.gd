extends RefCounted
## The LRD Profiler Debugger's two reports, logged from its debug menu: what the draw calls are
## spent on ([method draws], lines starting [code]DRAWS[/code]) and what holds video memory
## ([method vram], lines starting [code]VRAM[/code]).
##
## Godot counts every surface drawn as a call, but they don't cost the same: switching shader is
## the dearest (a new pipeline), then switching material (its textures and uniforms), then mesh.
## The same mesh and material drawn again is cheap, and cheaper still as one MultiMesh, drawn in a
## single call. Transparent surfaces are drawn back to front, so they can't be grouped by
## material, and every shadow-casting light draws its casters again (the sun once per split). So
## the draw report counts the scene by mesh and by shader, with shadows and transparency apart.
##
## Godot doesn't say what each texture or mesh takes on the GPU, only the totals, so the video
## memory report works each one out from its size and format, finding them by walking the scene's
## nodes and resources. What it can't find (render buffers for every viewport, shadow maps, GI,
## glow, and what scripts or GDExtensions such as Terrain3D upload themselves) is the rest of the
## totals, given as not found; the profiler's [code]measure_vram()[/code] times the biggest of
## those by turning each off for a moment.

## Bytes per pixel of each [enum Image.Format] on the GPU, by name. RGB formats are padded to RGBA
## there; compressed formats are per pixel of their blocks.
const BYTES_PER_PIXEL := {
	"L8": 1.0, "LA8": 2.0, "R8": 1.0, "RG8": 2.0, "RGB8": 4.0, "RGBA8": 4.0, "RGBA4444": 2.0,
	"RGB565": 2.0, "RF": 4.0, "RGF": 8.0, "RGBF": 16.0, "RGBAF": 16.0, "RH": 2.0, "RGH": 4.0,
	"RGBH": 8.0, "RGBAH": 8.0, "RGBE9995": 4.0, "DXT1": 0.5, "DXT3": 1.0, "DXT5": 1.0,
	"RGTC_R": 0.5, "RGTC_RG": 1.0, "BPTC_RGBA": 1.0, "BPTC_RGBF": 1.0, "BPTC_RGBFU": 1.0,
	"ETC": 0.5, "ETC2_R11": 0.5, "ETC2_R11S": 0.5, "ETC2_RG11": 1.0, "ETC2_RG11S": 1.0,
	"ETC2_RGB8": 0.5, "ETC2_RGBA8": 1.0, "ETC2_RGB8A1": 0.5, "ETC2_RA_AS_RG": 1.0,
	"DXT5_RA_AS_RG": 1.0, "ASTC_4x4": 1.0, "ASTC_4x4_HDR": 1.0, "ASTC_8x8": 0.25,
	"ASTC_8x8_HDR": 0.25, "R16": 2.0, "RG16": 4.0, "RGB16": 8.0, "RGBA16": 8.0, "R16I": 2.0,
	"RG16I": 4.0, "RGB16I": 8.0, "RGBA16I": 8.0,
}
## Uncompressed formats: a large texture in one of these is worth importing as VRAM Compressed.
const UNCOMPRESSED: PackedStringArray = ["RGB8", "RGBA8", "LA8", "RGBH", "RGBAH", "RGBF", "RGBAF"]
## Copies of one mesh as separate nodes from which a MultiMesh is worth suggesting.
const MULTIMESH_HINT := 16
## Bytes of a MultiMesh instance: a 3D transform, plus colour and custom data if used.
const INSTANCE_TRANSFORM := 48
const INSTANCE_EXTRA := 16

## What a viewport's drawing is split into, as Godot counts it: the 3D scene seen by the camera,
## the shadow maps (every shadow-casting light draws its casters again, the sun once per split),
## and 2D (UI, labels). [method render_counts] gives draw calls, objects and triangles for each.
const DRAW_KINDS: PackedStringArray = ["scene", "shadows", "2d"]
const DRAWS := 0
const DRAW_OBJECTS := 1
const DRAW_TRIS := 2
## Values per kind in [method render_counts].
const DRAW_STRIDE := 3
## Rows in each table of the reports.
const ROWS := 20

static var _format_names := PackedStringArray()
## The properties that can hold a resource, by class and script, as walking them needs only these.
static var _resource_properties := {}


## This frame's draw calls, objects and triangles in viewport [param rid], for each of
## [constant DRAW_KINDS] in turn.
static func render_counts(rid: RID) -> PackedInt64Array:
	var counts := PackedInt64Array()
	for type in [RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW,
			RenderingServer.VIEWPORT_RENDER_INFO_TYPE_CANVAS]:
		for info in [RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME,
				RenderingServer.VIEWPORT_RENDER_INFO_OBJECTS_IN_FRAME, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME]:
			counts.append(RenderingServer.viewport_get_render_info(rid, type, info))
	return counts


## [param counts]' value [param what] ([constant DRAWS], [constant DRAW_OBJECTS] or
## [constant DRAW_TRIS]) summed over every kind.
static func sum_kinds(counts: PackedInt64Array, what: int) -> int:
	var total := 0
	for kind in DRAW_KINDS.size():
		total += counts[kind * DRAW_STRIDE + what]
	return total


## [param counts] as in a log line: draw calls by kind, then triangles.
static func describe_draws(counts: PackedInt64Array) -> String:
	return "draws %d (scene %d  shadows %d  2d %d)  tris %.0fk (shadows %.0fk)" % [
			sum_kinds(counts, DRAWS), counts[DRAWS], counts[DRAW_STRIDE + DRAWS],
			counts[2 * DRAW_STRIDE + DRAWS], sum_kinds(counts, DRAW_TRIS) / 1000.0,
			counts[DRAW_STRIDE + DRAW_TRIS] / 1000.0]


## Video memory in use, in bytes: in all, textures, buffers. The rest of the total is the
## driver's own and whatever isn't a texture or buffer.
static func video_memory() -> PackedFloat64Array:
	return PackedFloat64Array([
			RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED),
			RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TEXTURE_MEM_USED),
			RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_BUFFER_MEM_USED)])


## The draw report: the last frame's draw calls by kind and by viewport, then everything in
## [param root] that draws, by mesh and by shader, before culling. [param frame] is the frame's
## counts and [param views] each viewport's (name: counts), as [method render_counts] gives them
## in the profiler.
static func draws(root: Node, frame: PackedInt64Array, views: Dictionary) -> PackedStringArray:
	var lines := PackedStringArray()
	lines.append("DRAWS last frame %s" % describe_draws(frame))
	for view: String in views:
		var counts: PackedInt64Array = views[view]
		if counts[DRAWS] + counts[DRAW_STRIDE] + counts[2 * DRAW_STRIDE] > 0:
			lines.append("DRAWS   in %-20s %s" % [view, describe_draws(counts)])

	var meshes := {}
	var shaders := {}
	var materials := {}
	var totals := {nodes = 0, draws = 0, shadow = 0, transparent = 0, extra = 0, tris = 0}
	var lights := 0
	var splits := 0
	for node: Node in root.find_children("*", "Light3D", true, false):
		var light := node as Light3D
		if light.is_visible_in_tree() and light.shadow_enabled:
			lights += 1
			if light is DirectionalLight3D:
				splits += [1, 2, 4][clampi((light as DirectionalLight3D).directional_shadow_mode, 0, 2)]
	for node: Node in root.find_children("*", "GeometryInstance3D", true, false):
		var geometry := node as GeometryInstance3D
		if not geometry.is_visible_in_tree():
			continue
		var mesh: Mesh = null
		var instances := 1
		var kind := geometry.get_class()
		if geometry is MeshInstance3D:
			mesh = (geometry as MeshInstance3D).mesh
		elif geometry is MultiMeshInstance3D:
			var multi := (geometry as MultiMeshInstance3D).multimesh
			if multi:
				mesh = multi.mesh
				instances = multi.visible_instance_count if multi.visible_instance_count >= 0 else multi.instance_count
			if instances == 0:
				continue
		elif geometry is GPUParticles3D:
			mesh = (geometry as GPUParticles3D).draw_pass_1
			instances = (geometry as GPUParticles3D).amount
		elif geometry is CPUParticles3D:
			mesh = (geometry as CPUParticles3D).mesh
			instances = (geometry as CPUParticles3D).amount
		var surfaces := mesh.get_surface_count() if mesh else 1
		var shadows := geometry.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var only_shadow := geometry.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		var key: Variant = mesh if mesh else kind
		if not meshes.has(key):
			meshes[key] = {label = _mesh_label(mesh, kind), kind = kind, nodes = 0, instances = 0,
					draws = 0, shadow = 0, transparent = 0, tris = 0, materials = {}, example = node_label(geometry),
					surface_tris = PackedInt32Array()}
			for surface in surfaces:
				meshes[key].surface_tris.append(_surface_triangles(mesh, surface))
		var row: Dictionary = meshes[key]
		row.nodes += 1
		row.instances += instances
		totals.nodes += 1
		for surface in surfaces:
			var material := _surface_material(geometry, mesh, surface)
			var passes := 0
			var pass_material := material
			while pass_material and passes < 8:
				passes += 1
				pass_material = pass_material.next_pass
			passes = maxi(passes, 1)
			if geometry.material_overlay:
				passes += 1
			var transparent := _is_transparent(material)
			var draws_here := 0 if only_shadow else passes
			row.draws += draws_here
			totals.draws += draws_here
			totals.extra += maxi(draws_here - 1, 0)
			if shadows and lights > 0 and not transparent:
				row.shadow += 1
				totals.shadow += 1
			if transparent and not only_shadow:
				row.transparent += 1
				totals.transparent += 1
			var tris: int = row.surface_tris[surface] * instances
			row.tris += tris
			totals.tris += tris
			if material:
				row.materials[material] = true
				materials[material] = true
			var shader := _shader_label(material, kind)
			if not shaders.has(shader):
				shaders[shader] = {draws = 0, materials = {}, meshes = {}}
			shaders[shader].draws += draws_here
			if material:
				shaders[shader].materials[material] = true
			shaders[shader].meshes[key] = true

	lines.append("DRAWS scene before culling: %d drawing nodes, %d meshes, %d materials, %d shaders; %d draws (%d extra passes: next_pass and overlays), %d transparent, %d casting shadows into %d lights (%d sun splits), %.0fk tris" % [
			totals.nodes, meshes.size(), materials.size(), shaders.size(), totals.draws, totals.extra,
			totals.transparent, totals.shadow, lights, splits, totals.tris / 1000.0])
	lines.append("DRAWS Shader switches cost the most, then materials, then meshes; a mesh repeated as many nodes could be one MultiMesh (one draw). Things drawn straight through RenderingServer (Terrain3D) aren't listed.")
	lines.append("DRAWS by mesh   draws  shadow  transp  nodes  instances  tris     materials  mesh (an example node)")
	var keys := meshes.keys()
	keys.sort_custom(func(a: Variant, b: Variant) -> bool:
		return meshes[a].draws + meshes[a].shadow > meshes[b].draws + meshes[b].shadow)
	for key: Variant in keys.slice(0, ROWS):
		var row: Dictionary = meshes[key]
		var hint := ""
		if row.kind == "MeshInstance3D" and row.nodes >= MULTIMESH_HINT:
			hint = "  <- %d copies: MultiMesh?" % row.nodes
		lines.append("DRAWS         %7d %7d %7d %6d %10d %7.0fk %10d  %s (%s)%s" % [row.draws, row.shadow,
				row.transparent, row.nodes, row.instances, row.tris / 1000.0, row.materials.size(), row.label,
				row.example, hint])
	lines.append("DRAWS by shader draws  materials  meshes  shader")
	var names := shaders.keys()
	names.sort_custom(func(a: String, b: String) -> bool: return shaders[a].draws > shaders[b].draws)
	for name: String in names.slice(0, ROWS):
		var row: Dictionary = shaders[name]
		lines.append("DRAWS         %7d %10d %7d  %s" % [row.draws, row.materials.size(), row.meshes.size(), name])
	return lines


## The video memory report: Godot's totals, then the textures and meshes found in [param root]
## (its nodes and every resource they hold), biggest first, with what's left over.
static func vram(root: Node) -> PackedStringArray:
	var totals: PackedFloat64Array = video_memory()
	var other := totals[0] - totals[1] - totals[2]
	var found := {}
	var holders := {}
	for node in [root] + root.find_children("*", "", true, false):
		_collect(node, node, found, holders, 0)

	var textures := {}
	var texture_bytes := 0.0
	var meshes := {}
	var mesh_bytes := 0.0
	for resource: Resource in found:
		if resource is Texture and not resource is ViewportTexture:
			var info := texture_info(resource as Texture)
			if info.bytes <= 0.0:
				continue
			texture_bytes += info.bytes
			# Textures made in code are grouped by size and format: they can't share memory.
			var key: String = resource.resource_path if _is_file(resource) else "(made in code) %s %s, in %s" % [info.size, info.format, holders[resource]]
			if not textures.has(key):
				textures[key] = {bytes = 0.0, count = 0, size = info.size, format = info.format, mips = info.mips, holder = holders[resource]}
			textures[key].bytes += info.bytes
			textures[key].count += 1
		elif resource is Mesh or resource is MultiMesh:
			var bytes := mesh_info(resource)
			if bytes <= 0.0:
				continue
			mesh_bytes += bytes
			var key: String = resource.resource_path if _is_file(resource) else "(%s made in code), in %s" % [resource.get_class(), holders[resource]]
			if not meshes.has(key):
				meshes[key] = {bytes = 0.0, count = 0, kind = resource.get_class()}
			meshes[key].bytes += bytes
			meshes[key].count += 1

	var lines := PackedStringArray()
	lines.append("VRAM %.0f MB in use: textures %.0f MB (%.0f MB found below, %.0f MB not: render buffers, shadow maps, GI, glow, Terrain3D's maps), buffers %.0f MB (%.0f MB of meshes and MultiMeshes found below, %.0f MB not: particles, uniforms, GI, LODs), other %.0f MB" % [
			_mb(totals[0]), _mb(totals[1]), _mb(texture_bytes), _mb(maxf(totals[1] - texture_bytes, 0.0)),
			_mb(totals[2]), _mb(mesh_bytes), _mb(maxf(totals[2] - mesh_bytes, 0.0)), _mb(other)])
	lines.append("VRAM What isn't found is mostly SDFGI, volumetric fog, shadow maps and each viewport's render buffers: Measure video memory (debug menu) times those.")
	lines.append("VRAM shadow maps (project settings): sun %s, lights %s" % [
			_shadow_map("rendering/lights_and_shadows/directional_shadow/size", "rendering/lights_and_shadows/directional_shadow/16_bits"),
			_shadow_map("rendering/lights_and_shadows/positional_shadow/atlas_size", "rendering/lights_and_shadows/positional_shadow/atlas_16_bits")])
	var viewports := PackedStringArray()
	for viewport: Node in root.find_children("*", "SubViewport", true, false):
		var sub := viewport as SubViewport
		viewports.append("%s %dx%d%s" % [node_label(sub), sub.size.x, sub.size.y, "" if sub.disable_3d else " 3D"])
	if not viewports.is_empty():
		lines.append("VRAM sub-viewports, each with its own render buffers (3D ones the most): %s" % ", ".join(viewports))
	lines.append("VRAM textures   MB   count  size         format       mips  texture (where found)")
	var keys := textures.keys()
	keys.sort_custom(func(a: String, b: String) -> bool: return textures[a].bytes > textures[b].bytes)
	for key: String in keys.slice(0, ROWS):
		var row: Dictionary = textures[key]
		var hint := ""
		if UNCOMPRESSED.has(row.format) and row.bytes / row.count >= 4.0 * 1048576.0 and _is_path(key):
			hint = "  <- uncompressed: VRAM Compressed would take a quarter or less"
		var where := " (%s)" % row.holder if _is_path(key) else ""
		lines.append("VRAM      %7.1f %6d  %-12s %-12s %-4s  %s%s%s" % [_mb(row.bytes), row.count, row.size,
				row.format, "yes" if row.mips else "no", key, where, hint])
	lines.append("VRAM meshes     MB   count  mesh")
	keys = meshes.keys()
	keys.sort_custom(func(a: String, b: String) -> bool: return meshes[a].bytes > meshes[b].bytes)
	for key: String in keys.slice(0, ROWS):
		var row: Dictionary = meshes[key]
		lines.append("VRAM      %7.1f %6d  %s %s" % [_mb(row.bytes), row.count, row.kind, key])
	return lines


## A texture's estimated size on the GPU: [code]bytes[/code], [code]size[/code] ("WxH", with
## layers or depth), [code]format[/code] (the [enum Image.Format] name) and [code]mips[/code].
static func texture_info(texture: Texture) -> Dictionary:
	var width := 0
	var height := 0
	var layers := 1
	var format := -1
	var mips := false
	if texture is Texture2D:
		var flat := texture as Texture2D
		width = flat.get_width()
		height = flat.get_height()
		format = flat.get_format()
		mips = flat.has_mipmaps()
	elif texture is TextureLayered:
		var layered := texture as TextureLayered
		width = layered.get_width()
		height = layered.get_height()
		layers = layered.get_layers()
		format = layered.get_format()
		mips = layered.has_mipmaps()
	elif texture is Texture3D:
		var deep := texture as Texture3D
		width = deep.get_width()
		height = deep.get_height()
		layers = deep.get_depth()
		format = deep.get_format()
		mips = deep.has_mipmaps()
	var name := format_name(format)
	var bytes := width * height * layers * float(BYTES_PER_PIXEL.get(name, 4.0))
	if mips:
		bytes *= 4.0 / 3.0
	var size := "%dx%d" % [width, height] + ("x%d" % layers if layers > 1 else "")
	return {bytes = bytes, size = size, format = name, mips = mips}


## A mesh's or MultiMesh's estimated size on the GPU, in bytes: its vertices and indices (not its
## LODs), or a MultiMesh's instance data. Meshes made by a [PrimitiveMesh] count as nothing.
static func mesh_info(resource: Resource) -> float:
	if resource is MultiMesh:
		var multi := resource as MultiMesh
		var stride := INSTANCE_TRANSFORM if multi.transform_format == MultiMesh.TRANSFORM_3D else 32
		if multi.use_colors:
			stride += INSTANCE_EXTRA
		if multi.use_custom_data:
			stride += INSTANCE_EXTRA
		return float(multi.instance_count * stride)
	if not resource is ArrayMesh:
		return 0.0
	var mesh := resource as ArrayMesh
	var bytes := 0.0
	for surface in mesh.get_surface_count():
		var format := mesh.surface_get_format(surface)
		var vertices := mesh.surface_get_array_len(surface)
		var indices := mesh.surface_get_array_index_len(surface)
		var stride := RenderingServer.mesh_surface_get_format_vertex_stride(format, vertices) \
				+ RenderingServer.mesh_surface_get_format_normal_tangent_stride(format, vertices) \
				+ RenderingServer.mesh_surface_get_format_attribute_stride(format, vertices) \
				+ RenderingServer.mesh_surface_get_format_skin_stride(format, vertices)
		bytes += vertices * stride * (1 + mesh.get_blend_shape_count())
		if indices > 0:
			bytes += indices * RenderingServer.mesh_surface_get_format_index_stride(format, vertices)
	return bytes


## The name of [enum Image.Format] [param format], such as [code]"BPTC_RGBA"[/code].
static func format_name(format: int) -> String:
	if _format_names.is_empty():
		for constant: String in ClassDB.class_get_enum_constants("Image", "Format"):
			_format_names.append(constant.trim_prefix("FORMAT_"))
	return _format_names[format] if format >= 0 and format < _format_names.size() - 1 else "?"


## Adds [param object]'s resources to [param found], and what holds them (named after
## [param holder]) to [param holders], following resources into theirs.
static func _collect(object: Object, holder: Node, found: Dictionary, holders: Dictionary, depth: int) -> void:
	if depth > 6:
		return
	if object is Mesh:
		var mesh := object as Mesh
		for surface in mesh.get_surface_count():
			_add(mesh.surface_get_material(surface), holder, found, holders, depth)
	if object is MultiMesh:
		_add((object as MultiMesh).mesh, holder, found, holders, depth)
	for name in _properties_of(object):
		var value: Variant = object.get(name)
		if value is Resource:
			_add(value, holder, found, holders, depth)
		elif value is Array:
			for item: Variant in (value as Array).slice(0, 4096):
				if item is Resource:
					_add(item, holder, found, holders, depth)
		elif value is Dictionary:
			for item: Variant in (value as Dictionary).values():
				if item is Resource:
					_add(item, holder, found, holders, depth)


## The names of [param object]'s properties that can hold resources. Kept by class and script,
## except for resources with properties of their own making (shader parameters).
static func _properties_of(object: Object) -> PackedStringArray:
	var script: Script = object.get_script()
	var key := "%s %s" % [object.get_class(), script.resource_path if script else ""]
	var cache := not object is ShaderMaterial
	if cache and _resource_properties.has(key):
		return _resource_properties[key]
	var names := PackedStringArray()
	for property in object.get_property_list():
		if not property.usage & (PROPERTY_USAGE_STORAGE | PROPERTY_USAGE_EDITOR | PROPERTY_USAGE_SCRIPT_VARIABLE):
			continue
		var type: int = property.type
		if type != TYPE_OBJECT and type != TYPE_ARRAY and type != TYPE_DICTIONARY:
			continue
		var name: String = property.name
		if name != "script" and name != "owner":
			names.append(name)
	if cache:
		_resource_properties[key] = names
	return names


static func _add(resource: Resource, holder: Node, found: Dictionary, holders: Dictionary, depth: int) -> void:
	if resource == null or found.has(resource) or resource is Script or resource is PackedScene:
		return
	found[resource] = true
	holders[resource] = node_label(holder)
	_collect(resource, holder, found, holders, depth + 1)


## The material surface [param surface] is drawn with: the node's override, the surface's
## override, or the mesh's own.
static func _surface_material(geometry: GeometryInstance3D, mesh: Mesh, surface: int) -> Material:
	if geometry.material_override:
		return geometry.material_override
	if geometry is MeshInstance3D and surface < (geometry as MeshInstance3D).get_surface_override_material_count():
		var override := (geometry as MeshInstance3D).get_surface_override_material(surface)
		if override:
			return override
	if mesh and surface < mesh.get_surface_count():
		return mesh.surface_get_material(surface)
	return null


## True when [param material] is drawn in the transparent pass, back to front.
static func _is_transparent(material: Material) -> bool:
	if material is BaseMaterial3D:
		return (material as BaseMaterial3D).transparency in [BaseMaterial3D.TRANSPARENCY_ALPHA,
				BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS]
	if material is ShaderMaterial and (material as ShaderMaterial).shader:
		var code := (material as ShaderMaterial).shader.code
		return code.contains("ALPHA =") or code.contains("ALPHA=") or code.contains("ALPHA *=") \
				or code.contains("blend_add") or code.contains("blend_mix")
	return false


## What a material's shader is, to group draws that share a pipeline: a shader's file, or a
## standard material's features (each set of them is a shader of its own).
static func _shader_label(material: Material, kind: String) -> String:
	if material == null:
		return "(%s's own)" % kind if kind in ["Label3D", "Sprite3D", "AnimatedSprite3D"] else "(no material: default)"
	if material is ShaderMaterial:
		var shader := (material as ShaderMaterial).shader
		if shader == null:
			return "(ShaderMaterial without a shader)"
		return shader.resource_path if not shader.resource_path.is_empty() else "(shader made in code)"
	if material is BaseMaterial3D:
		var base := material as BaseMaterial3D
		var features := PackedStringArray()
		if base.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED:
			features.append("unshaded")
		if base.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
			features.append(["", "alpha", "scissor", "hash", "prepass"][clampi(base.transparency, 0, 4)])
		if base.normal_enabled:
			features.append("normal map")
		if base.emission_enabled:
			features.append("emission")
		if base.uv1_triplanar:
			features.append("triplanar")
		if base.vertex_color_use_as_albedo:
			features.append("vertex colour")
		if base.billboard_mode != BaseMaterial3D.BILLBOARD_DISABLED:
			features.append("billboard")
		if base.cull_mode != BaseMaterial3D.CULL_BACK:
			features.append("two-sided" if base.cull_mode == BaseMaterial3D.CULL_DISABLED else "front culled")
		return "%s (%s)" % [material.get_class(), ", ".join(features) if not features.is_empty() else "plain"]
	return material.get_class()


static func _surface_triangles(mesh: Mesh, surface: int) -> int:
	if mesh is PrimitiveMesh:
		# Its faces are worked out once and kept.
		return mesh.get_faces().size() / 3 / maxi(mesh.get_surface_count(), 1)
	if mesh is ArrayMesh:
		var array_mesh := mesh as ArrayMesh
		if array_mesh.surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES:
			return 0
		var indices := array_mesh.surface_get_array_index_len(surface)
		return (indices if indices > 0 else array_mesh.surface_get_array_len(surface)) / 3
	return 0


static func _mesh_label(mesh: Mesh, kind: String) -> String:
	if mesh == null:
		return "(%s)" % kind
	if not mesh.resource_path.is_empty():
		return mesh.resource_path
	if not mesh.resource_name.is_empty():
		return "%s \"%s\"" % [mesh.get_class(), mesh.resource_name]
	return "(%s made in code)" % mesh.get_class()


## A node by its parent's name and its own, which says more than its own alone.
static func node_label(node: Node) -> String:
	var parent := node.get_parent()
	return "%s/%s" % [parent.name, node.name] if parent else str(node.name)


static func _is_file(resource: Resource) -> bool:
	return not resource.resource_path.is_empty() and not resource.resource_path.contains("::")


static func _is_path(key: String) -> bool:
	return key.begins_with("res://") or key.begins_with("user://")


static func _shadow_map(size_setting: String, bits_setting: String) -> String:
	var size := int(ProjectSettings.get_setting(size_setting, 4096))
	var bytes := 2.0 if ProjectSettings.get_setting(bits_setting, true) else 4.0
	return "%dx%d, %.0f MB" % [size, size, _mb(size * size * bytes)]


static func _mb(bytes: float) -> float:
	return bytes / 1048576.0
