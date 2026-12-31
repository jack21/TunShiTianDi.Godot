## 在玩家本来就能打开菜单存档的时刻自动存档。战斗、对白和转场中不存，等回到地图再补。
## 本机存得勤，云端合并成几分钟一次，切到后台或关闭游戏时补传。
class_name AutoSave
extends Node

## 换地图或打完仗后尽快存，进出房屋时不必每道门都写一次。
const EVENT_GAP := 15.0
const INTERVAL := 60.0
const UPLOAD_INTERVAL := 300.0
const FOCUS_UPLOAD_GAP := 60.0

var app
var files: AutoRecords

var _store: RecordStore
var _state: GameState
var _signature := 0
var _place := -1
var _due := false
var _since_save := 0.0
var _since_upload := 0.0
var _unsent := false
var _task := -1
var _written := false


func _init(application, device := AutoRecords.device_kind()) -> void:
	app = application
	_store = GameRecords.record_directory(app)
	files = AutoRecords.new(_store.directory_path, device)
	process_mode = Node.PROCESS_MODE_ALWAYS


## 测试和试玩会换掉存档目录，这时不能写入。
func is_active() -> bool:
	return GameRecords.record_directory(app) == _store


func _process(delta: float) -> void:
	_since_save += delta
	_since_upload += delta
	if _task != -1 and WorkerThreadPool.is_task_completed(_task):
		flush()
	_due = _due or app.battle != null
	if _is_free() and not app.moving:
		check()
	if _unsent and _since_upload >= UPLOAD_INTERVAL:
		upload()


## 停在格子上时调用。连续走路也会经过每一格的落脚点。
func check() -> void:
	if not _is_free() or app.state == null or not is_active():
		return
	if app.state != _state:
		mark_saved()
		return
	_due = _due or app.state.place != _place
	if _task == -1 and _since_save >= (EVENT_GAP if _due else INTERVAL):
		_save(false)


## 刚读档或刚手动存档，眼前的进度不必再存一次。
func mark_saved() -> void:
	if app.state == null or not is_active():
		return
	_signature = _capture().hash()
	_saved_here()


## 立即存好才返回。safe 表示调用方已确认这时可以存。
func save_now(safe := false) -> void:
	flush()
	if app.state == null or not is_active() or not (safe or _can_save()):
		return
	if app.state == _state:
		_save(true)


func entries() -> Array[AutoRecords.Entry]:
	flush()
	return files.entries()


## 等工作线程写完。
func flush() -> void:
	if _task != -1:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		_finish()


func upload() -> void:
	flush()
	if not _unsent or app.cloud == null or app.cloud.records != _store:
		return
	_unsent = false
	_since_upload = 0.0
	app.cloud.push_autos()


## 玩家在地图上可以自由行动，没有演到一半的剧情。
func _is_free() -> bool:
	return app.mode == ScreenMode.WORLD and app.battle == null and app.story_queue.is_empty()


func _can_save() -> bool:
	return (_is_free() and not app.moving) \
			or (app.mode == ScreenMode.MENU and app.menu != null and app.menu == app.field_overview_menu)


func _saved_here() -> void:
	_state = app.state
	_place = app.state.place
	_due = false
	_since_save = 0.0


## 时间不算进度，停着不动时不重复存。
func _capture() -> Dictionary:
	var data := SaveStore._to_dict(app.state)
	data["playSeconds"] = 0.0
	data["savedAtUnix"] = 0
	data["recordSlot"] = app.active_slot
	return data


func _save(wait: bool) -> void:
	_saved_here()
	if not app.state.validate():
		return
	var data := _capture()
	var signature := data.hash()
	if signature == _signature:
		return
	_signature = signature
	data["playSeconds"] = app.state.play_seconds
	data["savedAtUnix"] = int(Time.get_unix_time_from_system())
	if wait:
		_written = files.write(data)
		_finish()
	else:
		data = data.duplicate(true)
		_task = WorkerThreadPool.add_task(func() -> void: _written = files.write(data))


func _finish() -> void:
	if _written:
		_unsent = true
	else:
		push_warning("The automatic record was not written.")
		_signature = 0


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_APPLICATION_PAUSED:
			# 系统随时可能结束后台程序，必须在这里写完。
			save_now()
			upload()
		NOTIFICATION_APPLICATION_FOCUS_OUT:
			save_now()
			if _since_upload >= FOCUS_UPLOAD_GAP:
				upload()
		NOTIFICATION_WM_CLOSE_REQUEST:
			save_now()
			upload()
			if app.cloud != null:
				app.cloud.quit_when_done()
		NOTIFICATION_EXIT_TREE:
			flush()
