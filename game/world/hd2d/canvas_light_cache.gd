class_name CanvasLightCache
extends RefCounted
## 填充率低的设备分批计算地面光照。两张环形贴图轮流写入，一轮写完再换上屏，
## 镜头滚动时只补新露出的几格。原来的整屏光照着色器不变，只减少每帧计算的像素。

const TILE := 16
## 每轮的帧数。水纹、云影和火光每秒更新约七次。
const BANDS := 8

var front: SubViewport
var back: SubViewport
var clock := 0.0
var _items: Array[RID] = []
var _views: Array[SubViewport] = []
var _materials: Array[RID] = []
var _size := Vector2i.ZERO
var _origin := Vector2i.ZERO
var _spare := 0
var _band := BANDS
var _drawn := -1
var _whole := false


func _init(first: SubViewport) -> void:
	# 地形视口挂在最里层，两张光照图总在它之后绘制。
	var second := SubViewport.new()
	second.name = "LightMapBack"
	second.disable_3d = true
	first.add_child(second)
	first.get_node("Ground").hide()
	for view: SubViewport in [first, second]:
		view.render_target_clear_mode = SubViewport.CLEAR_MODE_NEVER
		view.render_target_update_mode = SubViewport.UPDATE_DISABLED
		var anchor := Node2D.new()
		view.add_child(anchor)
		var item := RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_parent(item, anchor.get_canvas_item())
		_items.append(item)
		_views.append(view)
		_materials.append(RID())
	front = first
	back = second


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		for item in _items:
			RenderingServer.free_rid(item)


## 一轮之内水纹和云影共用同一时刻，换批时才取新的时钟。
func tick(now: float) -> float:
	if _band >= BANDS or now < clock or now - clock > 0.5:
		clock = now
	return clock


func _wrap(point: Vector2i) -> Vector2i:
	return Vector2i(posmod(point.x, _size.x), posmod(point.y, _size.y))


func shift(area_origin: Vector2i) -> Vector2:
	return Vector2(_wrap(area_origin)) if _size != Vector2i.ZERO else Vector2.ZERO


## pixels 是地图区域的原图像素，origin 是区域左上角的地图像素，uv_size 为着色器的坐标范围。
## 返回 true 时前景贴图已更换。
func update(material: Material, pixels: Vector2i, origin: Vector2i, uv_size: Vector2, whole: bool) -> bool:
	var frame := Engine.get_frames_drawn()
	var repeated := frame == _drawn
	if pixels != _size:
		_size = pixels
		for view in _views:
			view.size = pixels
		whole = true
	if repeated:
		# 同一帧内再次摆放镜头时，前一次的绘制指令还没有执行。
		if not whole and origin == _origin:
			return false
		whole = whole or _whole or origin != _origin
	_drawn = frame
	_whole = whole
	var moved := origin - _origin
	_origin = origin
	for i in 2:
		RenderingServer.canvas_item_clear(_items[i])
		if _materials[i] != material.get_rid():
			_materials[i] = material.get_rid()
			RenderingServer.canvas_item_set_material(_items[i], _materials[i])
	if whole or absi(moved.x) >= pixels.x or absi(moved.y) >= pixels.y:
		_whole = true
		_paint(_spare, Rect2i(Vector2i.ZERO, pixels), uv_size)
		_swap()
		return true
	var swapped := false
	if _band >= BANDS:
		_swap()
		swapped = true
	# 新露出的行列两张图都要补齐，否则换图时会露出上一圈的旧地面。
	if moved != Vector2i.ZERO:
		var kept := Rect2i(-moved, pixels).intersection(Rect2i(Vector2i.ZERO, pixels))
		for strip in WorldScene._outside_strips(Rect2i(Vector2i.ZERO, pixels), kept):
			_paint(0, strip, uv_size)
			_paint(1, strip, uv_size)
	var top := pixels.y * _band / BANDS
	var end := pixels.y * (_band + 1) / BANDS
	_band += 1
	var local := posmod(top - origin.y, pixels.y)
	var height := mini(end - top, pixels.y - local)
	_paint(_spare, Rect2i(0, local, pixels.x, height), uv_size)
	if height < end - top:
		_paint(_spare, Rect2i(0, 0, pixels.x, end - top - height), uv_size)
	return swapped


func _swap() -> void:
	front = _views[_spare]
	_spare = 1 - _spare
	back = _views[_spare]
	_band = 0


func _paint(index: int, rect: Rect2i, uv_size: Vector2) -> void:
	var view := _views[index]
	view.render_target_update_mode = SubViewport.UPDATE_ONCE
	var start := _wrap(rect.position + _origin)
	var y := 0
	while y < rect.size.y:
		var ty := posmod(start.y + y, _size.y)
		var h := mini(rect.size.y - y, _size.y - ty)
		var x := 0
		while x < rect.size.x:
			var tx := posmod(start.x + x, _size.x)
			var w := mini(rect.size.x - x, _size.x - tx)
			var at := Vector2(tx, ty)
			var uv := Vector2(rect.position + Vector2i(x, y))
			RenderingServer.canvas_item_add_primitive(_items[index],
				[at, at + Vector2(w, 0), at + Vector2(w, h), at + Vector2(0, h)], [Color.WHITE],
				[uv / uv_size, (uv + Vector2(w, 0)) / uv_size, (uv + Vector2(w, h)) / uv_size, (uv + Vector2(0, h)) / uv_size],
				RID())
			x += w
		y += h
