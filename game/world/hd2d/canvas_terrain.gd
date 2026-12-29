class_name CanvasTerrain
extends Node2D
## 在原图分辨率记录可见物件的轮廓和高度。只在换格时更新，镜头和流水每帧只改参数。

const FOCUS := preload("res://game/world/hd2d/canvas_focus.tres")
const ATLAS := preload("res://assets/tilesets/scenery_cutouts.png")
const DETAIL := StitchedMap.DETAIL
const TILE := 16
const LENS_SHADER := preload("res://game/world/hd2d/canvas_projection.gdshader")
const ACTOR_SHADER := preload("res://game/world/hd2d/canvas_actor.gdshader")
## 分批光照使用的网格。地面只做一次透视，立面按底边由远到近叠放。
const FLOOR_SHADER := preload("res://game/world/hd2d/canvas_floor.gdshader")
const CARD_SHADER := preload("res://game/world/hd2d/canvas_card.gdshader")
const FILL_SHADER := preload("res://game/world/hd2d/canvas_fill.gdshader")
const BEAM_SHADER := preload("res://game/world/hd2d/canvas_beams.gdshader")
var cache: CanvasLightCache
var beams: MeshInstance2D
var _floor: MeshInstance2D
var _cards: MeshInstance2D
var _fill: SubViewport
var _fill_material: ShaderMaterial
var _feet: Dictionary[Vector2i, int] = {}
var _grid_size := Vector2.ZERO
var surface_material := ShaderMaterial.new()
var actor_material := ShaderMaterial.new()
var _projection_key := Vector4i.ZERO
var _last_lens := Vector4.ZERO
static var _cutouts: Image
static var _masks: Dictionary[Vector2i, Image] = {}

@onready var light_map: SubViewport = $LightMap
@onready var ground: ColorRect = $LightMap/Ground
@onready var lit_surface: Sprite2D = $LitSurface
@onready var petals: MultiMeshInstance2D = $Petals
@onready var contact_template: ColorRect = $Foot
@onready var contact_material: ShaderMaterial = contact_template.material
var _shadows: Array[ColorRect] = []
var _tiles: Dictionary[Vector2i, Vector2i] = {}
var _town: Dictionary[Vector2i, Image] = {}
var _area: Rect2i
var _base: Vector2i
var _relief: Image
var _spare: Image
var _height_map: ImageTexture
var _stamp := Image.create_empty(TILE, TILE, false, Image.FORMAT_RGBA8)


func _ready() -> void:
	surface_material.shader = LENS_SHADER
	actor_material.shader = ACTOR_SHADER
	lit_surface.texture = light_map.get_texture()
	lit_surface.scale = Vector2.ONE * DETAIL
	if GameDisplay.cached_light:
		cache = CanvasLightCache.new(light_map)


## 地形视口必须先于光照图绘制。
func map_host() -> SubViewport:
	return cache.back if cache != null else light_map


func _mesh_layer(shader: Shader) -> MeshInstance2D:
	var node := MeshInstance2D.new()
	node.material = ShaderMaterial.new()
	node.material.shader = shader
	node.scale = Vector2.ONE * DETAIL
	add_child(node)
	move_child(node, lit_surface.get_index() + 1)
	return node


func _build_layers() -> void:
	beams = _mesh_layer(BEAM_SHADER)
	_cards = _mesh_layer(CARD_SHADER)
	_floor = _mesh_layer(FLOOR_SHADER)
	lit_surface.hide()
	_fill = SubViewport.new()
	_fill.name = "GroundFill"
	_fill.disable_3d = true
	_fill.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_fill)
	var paint := ColorRect.new()
	_fill_material = ShaderMaterial.new()
	_fill_material.shader = FILL_SHADER
	paint.material = _fill_material
	_fill.add_child(paint)
	_floor.material.set_shader_parameter("ground_fill", _fill.get_texture())


## 顶点上的明暗和光束需要足够密的网格，地面坐标本身在任意网格上都精确。
func _build_grid(extent: Vector2) -> void:
	_grid_size = extent
	var columns := 80
	var rows := 24
	var points := PackedVector2Array()
	var indices := PackedInt32Array()
	for y in rows + 1:
		for x in columns + 1:
			points.append(extent * Vector2(float(x) / columns, float(y) / rows))
	for y in rows:
		for x in columns:
			var i := y * (columns + 1) + x
			indices.append_array([i, i + 1, i + columns + 1, i + 1, i + columns + 2, i + columns + 1])
	var data := []
	data.resize(Mesh.ARRAY_MAX)
	data[Mesh.ARRAY_VERTEX] = points
	data[Mesh.ARRAY_INDEX] = indices
	var grid := ArrayMesh.new()
	grid.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, data)
	_floor.mesh = grid
	beams.mesh = grid


## 换格后重建。同一格可能有几段立面，分属不同底边，由片元按高度图裁切。
func _build_cards() -> void:
	var queue: Array[Vector4i] = []
	for cell in _feet:
		var mask := _feet[cell]
		var local := cell - _area.position
		var rows := 1
		while mask >> rows:
			if mask >> rows & 1:
				queue.append(Vector4i(local.y + rows, local.y, local.x, 0))
			rows += 1
	queue.sort()
	var points := PackedVector2Array()
	var feet := PackedVector2Array()
	var indices := PackedInt32Array()
	points.resize(queue.size() * 4)
	feet.resize(queue.size() * 4)
	indices.resize(queue.size() * 6)
	for n in queue.size():
		var card := queue[n]
		var at := Vector2(card.z, card.y) * TILE
		var i := n * 4
		points[i] = at
		points[i + 1] = at + Vector2(TILE, 0)
		points[i + 2] = at + Vector2(TILE, TILE)
		points[i + 3] = at + Vector2(0, TILE)
		var foot := Vector2(card.x * TILE, 0)
		feet[i] = foot
		feet[i + 1] = foot
		feet[i + 2] = foot
		feet[i + 3] = foot
		var j := n * 6
		indices[j] = i
		indices[j + 1] = i + 1
		indices[j + 2] = i + 2
		indices[j + 3] = i
		indices[j + 4] = i + 2
		indices[j + 5] = i + 3
	if points.is_empty():
		_cards.mesh = null
		return
	var data := []
	data.resize(Mesh.ARRAY_MAX)
	data[Mesh.ARRAY_VERTEX] = points
	data[Mesh.ARRAY_TEX_UV] = feet
	data[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, data)
	mesh.custom_aabb = AABB(Vector3(-4096, -4096, -1), Vector3(8192, 8192, 2))
	_cards.mesh = mesh


## 地图光照的分批更新，全图像素坐标不随房间基准变化。
func update_light(material: ShaderMaterial, whole: bool) -> void:
	var pixels := _area.size * TILE
	cache.update(material, pixels, _area.position * TILE, Vector2(pixels + Vector2i.ONE), whole)
	var shift := cache.shift(_area.position * TILE)
	for layer in [_floor, _cards]:
		layer.material.set_shader_parameter("light_cache", cache.front.get_texture())
		layer.material.set_shader_parameter("area_shift", shift)


## 地面明暗、水纹和云层在原画像素中心计算。多留一行一列覆盖非整数镜头的边界。
func size_ground(dimensions: Vector2i, moving_camera: bool) -> void:
	if cache != null:
		return
	var pixels := dimensions / DETAIL
	if moving_camera:
		pixels += Vector2i.ONE
	light_map.size = pixels
	ground.size = Vector2(pixels)


## 光照图保留原分辨率。只给地图的底图、角色和脚影绑定同一套投影参数。
func prepare_lens(projection: HdProjection, place: int, category: int,
		focus: ShaderMaterial, particles: ShaderMaterial) -> void:
	var key := Vector4i(place, category, int(projection.extent.x), int(projection.extent.y))
	if key == _projection_key and _last_lens == projection.lens:
		return
	_projection_key = key
	_last_lens = projection.lens
	# 陵墓内的石像和柱子跨两格，投影必须能从上半格找到下半格的落脚点。
	var low_cave := (category == 2 or place == 17) and not CaoCaoTomb.contains(place)
	var rows := 4 if category == 5 else (1 if low_cave else 2)
	lit_surface.material = null if projection.lens == HdProjection.FLAT else surface_material
	for material: ShaderMaterial in [surface_material, actor_material, contact_material, petals.material, particles]:
		projection.apply_to(material)
	for material: ShaderMaterial in [surface_material, actor_material, contact_material]:
		material.set_shader_parameter("card_rows", 0 if lit_surface.material == null else rows)
	if cache != null:
		if _floor == null:
			_build_layers()
		if _grid_size != projection.extent:
			_build_grid(projection.extent)
		for layer in [_floor, _cards]:
			projection.apply_to(layer.material)
			layer.material.set_shader_parameter("card_rows", 0 if projection.lens == HdProjection.FLAT else rows)
		beams.material.set_shader_parameter("view_size", projection.extent)
		_cards.visible = projection.lens != HdProjection.FLAT
	petals.material.set_shader_parameter("detail", float(DETAIL))
	focus.set_shader_parameter("perspective", projection.lens.z / HdProjection.TOWN.z)


## 建筑会跨格延伸。换地点或编辑后一次性生成每格的高度，实际轮廓仍由当帧图块裁切。
func prepare_town(layout: PlaceTerrain) -> void:
	_town = layout.building_heights
	if layout.category == 5 and _town.is_empty():
		_base = layout.pages[0].bounds.position
		HdVillage.paint_town(layout, _paint_strip.bind(true))


func begin_tiles(area: Rect2i, shared: Rect2i) -> void:
	_tiles.clear()
	if _cutouts == null:
		_cutouts = ATLAS.get_image()
		if _cutouts.is_compressed():
			_cutouts.decompress()
	# 交替使用两张图，避免同一张图向右或向下搬移时覆盖尚未拷贝的行。
	var old := _relief
	if shared.has_area():
		_relief = _spare
		_spare = old
	if _relief == null or _relief.get_size() != area.size * TILE:
		_relief = Image.create_empty(area.size.x * TILE, area.size.y * TILE, false, Image.FORMAT_RGBA8)
	else:
		_relief.fill(Color(0, 0, 0, 0))
	if shared.has_area():
		var src := Rect2i((shared.position - _area.position) * TILE, shared.size * TILE)
		_relief.blit_rect(old, src, (shared.position - area.position) * TILE)
	_area = area
	if cache != null:
		if not shared.has_area():
			_feet.clear()
		else:
			for cell: Vector2i in _feet.keys():
				if not shared.has_point(cell):
					_feet.erase(cell)


func set_tile(cell: Vector2i, uv: Vector2i) -> void:
	_tiles[cell] = uv
	if cache != null:
		_feet.erase(cell)


func build_relief(layout: PlaceTerrain, blocks: Dictionary[Vector2i, int], base: Vector2,
		material: ShaderMaterial, focus: ShaderMaterial) -> void:
	_base = Vector2i(base)
	if layout.category == 5:
		for cell in _tiles:
			if _town.has(cell):
				var dest := (cell - _area.position) * TILE
				_relief.blit_rect_mask(_town[cell], _mask(_tiles[cell]), Rect2i(0, 0, TILE, TILE), dest)
				if cache != null:
					_feet[cell] = _town[cell].get_meta(&"feet", 0)
	else:
		HdTerrain.build(layout, blocks, _tiles, base, _paint_strip)
	if _height_map == null or _height_map.get_size() != Vector2(_area.size * TILE):
		_height_map = ImageTexture.create_from_image(_relief)
		material.set_shader_parameter("relief", _height_map)
		focus.set_shader_parameter("relief", _height_map)
		surface_material.set_shader_parameter("relief", _height_map)
		actor_material.set_shader_parameter("relief", _height_map)
		contact_material.set_shader_parameter("relief", _height_map)
		contact_material.set_shader_parameter("detail", float(DETAIL))
		contact_material.set_shader_parameter("clip_to_ground", true)
		if cache != null:
			for layer in [_floor, _cards]:
				layer.material.set_shader_parameter("relief", _height_map)
			_fill_material.set_shader_parameter("relief", _height_map)
			_fill.size = _area.size * TILE
			(_fill.get_child(0) as ColorRect).size = _fill.size
	else:
		_height_map.update(_relief)
	if cache != null:
		_build_cards()


func _mask(uv: Vector2i) -> Image:
	if not _masks.has(uv):
		_masks[uv] = _cutouts.get_region(Rect2i(uv * TILE, Vector2i(TILE, TILE)))
	return _masks[uv]


func _paint_strip(kind: int, bounds: Rect2, north: float, south: float,
		foot_y := -1.0, bake_town := false) -> void:
	var start := Vector2i((bounds.position * TILE).round()) + _base * TILE
	var end := Vector2i((bounds.end * TILE).round()) + _base * TILE
	var part := Rect2i(start, end - start)
	if not part.has_area():
		return
	# R 保存表面类型，GB 是条带起始高度和斜率。
	var slope := (south - north) / bounds.size.y
	var first := Vector2i((Vector2(part.position) / TILE).floor())
	var last := Vector2i((Vector2(part.end) / TILE).ceil())
	for y in range(first.y, last.y):
		var row := maxi(y * TILE, start.y)
		var height := north + float(row - start.y) * slope / TILE
		# A 减一后，低四位是条带起点，高四位是从格顶到立面底部的格数。零仍为空地。
		var rows := roundi(foot_y + _base.y - y) if foot_y >= 0.0 else 0
		var stamp := (rows << 4) + row - y * TILE + 1
		var ink := Color(kind / 255.0, height * 0.25, 0.5 + slope / 8.0, stamp / 255.0)
		if not bake_town:
			_stamp.fill(ink)
		for x in range(first.x, last.x):
			var tile := Vector2i(x, y)
			var dest := part.intersection(Rect2i(tile * TILE, Vector2i(TILE, TILE)))
			var src := Rect2i(dest.position - tile * TILE, dest.size)
			if bake_town:
				if not _town.has(tile):
					_town[tile] = Image.create_empty(TILE, TILE, false, Image.FORMAT_RGBA8)
				_town[tile].fill_rect(src, ink)
				_town[tile].set_meta(&"feet", int(_town[tile].get_meta(&"feet", 0)) | (1 << rows))
			elif _tiles.has(tile):
				if cache != null and rows > 0:
					_feet[tile] = _feet.get(tile, 0) | (1 << rows)
				_relief.blit_rect_mask(_stamp, _mask(_tiles[tile]), src, dest.position - _area.position * TILE)


func scatter(points: PackedVector2Array) -> void:
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE * 3.0
	var batch := MultiMesh.new()
	batch.transform_format = MultiMesh.TRANSFORM_2D
	batch.mesh = quad
	batch.instance_count = points.size()
	for i in points.size():
		var pos := points[i] * TILE
		batch.set_instance_transform_2d(i, Transform2D(0.0, pos))
	petals.multimesh = batch


func bind_actors(ink: ShaderMaterial, origin: Vector2, base: Vector2, clock: float) -> void:
	ink.set_shader_parameter("ground_origin", origin - Vector2(_area.position * TILE))
	ink.set_shader_parameter("scene_origin", origin - base * TILE)
	ink.set_shader_parameter("seconds", clock)
	ink.set_shader_parameter("snap_actor", GameplaySettings.actor_outline())


func present(origin: Vector2, base: Vector2, actors: Array[FieldActor], clock: float) -> void:
	var sample_origin := origin - Vector2(_area.position * TILE)
	contact_material.set_shader_parameter("ground_origin", sample_origin)
	if cache != null:
		_floor.material.set_shader_parameter("ground_origin", sample_origin)
		_cards.material.set_shader_parameter("ground_origin", sample_origin)
	if lit_surface.material != null:
		lit_surface.position = Vector2.ZERO
		surface_material.set_shader_parameter("ground_origin", sample_origin)
		bind_actors(actor_material, origin, base, clock)
	else:
		lit_surface.position = (origin.floor() - origin) * DETAIL
	var root: Node2D = $Actors
	root.scale = Vector2.ONE * DETAIL
	root.position = -origin * DETAIL
	if petals.multimesh:
		petals.scale = root.scale
		petals.position = (base * TILE - origin) * DETAIL
		petals.material.set_shader_parameter("seconds", clock)
	var count := 0
	for actor in actors:
		if actor.visible and actor.casts_ground_shadow:
			contact(count, actor.position - origin + HdProjection.FOOT * actor.scale.y, false,
					actor.scale.y, actor.self_modulate.a)
			count += 1
	hide_unused(count)


func contact(index: int, point: Vector2, fallen: bool, factor := 1.0, opacity := 1.0) -> void:
	if index == _shadows.size():
		var shadow := contact_template.duplicate() as ColorRect
		shadow.material = contact_material
		add_child(shadow)
		_shadows.append(shadow)
	var node := _shadows[index]
	if node.self_modulate.a != opacity:
		node.self_modulate.a = opacity
	# Control 从左右边距反算宽度。统一到二进制小数，复用脚影与新建快照的边缘才逐像素一致。
	var extent := (Vector2(26, 8) if fallen else Vector2(22, 10)) * DETAIL * factor
	var pos := ((point + Vector2(2.5 * factor, 0)) * DETAIL - extent * 0.5).round()
	extent = extent.snapped(Vector2.ONE / 1024.0)
	if node.position != pos:
		node.position = pos
	if node.size != extent:
		node.size = extent
	node.show()


func set_air(amount: float) -> void:
	for layer in [_floor, _cards]:
		layer.material.set_shader_parameter("air_light", amount)


## 换格时重算一次露出地面的取色位置，方向以当时的镜头中线为准。
func update_fill(middle: float) -> void:
	_fill_material.set_shader_parameter("middle", middle)
	_fill.render_target_update_mode = SubViewport.UPDATE_ONCE


func hide_unused(count: int) -> void:
	for i in range(count, _shadows.size()):
		_shadows[i].hide()
