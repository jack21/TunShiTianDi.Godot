## 三个档位与 GitHub 私有仓库同步。没有 cloud_saves.json 时整个功能关闭。
## 每个档位记住上次同步的版本。只有一边变动时直接同步，两边都变动时交给玩家选择。
## 自动存档每台各写一份，不会冲突，见 AutoRecords。
class_name CloudSaves
extends Node

const CONFIG := "res://cloud_saves.json"
const STATE_FILE := "cloud-sync.json"
const TIMEOUT := 8.0
const RETRY_SECONDS := 60.0
const QUIT_GRACE := 5.0
const MAX_CLASHES := 3
const CLASH_DELAY := 0.5

## 数值越大越需要告诉玩家，一轮同步取最大值。
enum Status { SYNCED, CONFLICT, OFFLINE, DENIED }


class Conflict extends RefCounted:
	var sha := ""
	var bytes := PackedByteArray()
	var local_sha := ""
	var state = null


signal finished(status: Status)

var records: RecordStore
var autos: AutoRecords
## (method: int, path: String, body: String) -> [HTTP 状态码, PackedByteArray]。自检换成内存仓库。
var transport: Callable = _github
var conflicts: Dictionary[int, Conflict] = {}
## 从云端取回、玩家还没读过的档位。覆盖前要特别提醒。
var imported: Dictionary[int, bool] = {}

var _repository := ""
var _token := ""
var _base: Dictionary[int, String] = {}
var _auto_base: Dictionary[String, String] = {}
var _busy := false
var _again := false
var _importing := false
var _quitting := false
var _retry: Timer


static func from_config(store: RecordStore, path := CONFIG) -> CloudSaves:
	if not FileAccess.file_exists(path):
		return null
	var config: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not config is Dictionary or str(config.get("repository", "")).is_empty() \
			or str(config.get("token", "")).is_empty():
		push_warning("Cloud save settings are incomplete.")
		return null
	return CloudSaves.new(store, str(config["repository"]), str(config["token"]))


func _init(store: RecordStore, repository: String, token := "") -> void:
	records = store
	autos = AutoRecords.new(store.directory_path)
	_repository = repository
	_token = token
	process_mode = Node.PROCESS_MODE_ALWAYS
	_read_state()


func _ready() -> void:
	_retry = Timer.new()
	_retry.one_shot = true
	_retry.timeout.connect(func() -> void: sync(false))
	add_child(_retry)


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_RESUMED and _retry != null and not _retry.is_stopped():
		_retry.stop()
		sync(false)
	elif what == NOTIFICATION_WM_CLOSE_REQUEST:
		quit_when_done()


## 刚存完就关闭窗口时，稍等上传完成。
func quit_when_done() -> void:
	if _busy and not _quitting:
		_quitting = true
		get_tree().create_timer(QUIT_GRACE).timeout.connect(get_tree().quit)


## 取回会改动本机档位，只在标题和读档页面允许。
func sync(importing: bool) -> Status:
	_importing = _importing or importing
	if _busy:
		_again = true
		return await finished
	_begin()
	var status := await _run()
	_end(status)
	return status


## 只上传这台的自动存档，不取清单。切到后台时画面随即停住，第一个请求要当场送出。
func push_autos() -> void:
	if _busy:
		_again = true
		return
	var waiting := not _retry.is_stopped() # 三个档位还有没传完的，之后仍要重试。
	_begin()
	_again = false
	var status := Status.SYNCED
	for name in autos.own_names():
		var bytes := autos.read_bytes(name)
		var sha: String = _auto_base.get(name, "")
		if bytes.is_empty() or blob_sha(bytes) == sha:
			continue
		var code := await _push_auto(name, bytes, sha)
		if code == 409:
			_again = true # 云端不是上次那份，改走完整比对。
		else:
			status = maxi(status, code) as Status
	if _again:
		status = await _run()
	elif waiting:
		status = maxi(status, Status.OFFLINE) as Status
	_end(status)


func _run() -> Status:
	var status := Status.SYNCED
	var clashes := 0
	while true:
		_again = false
		var result: Array = await _pass()
		status = result[0]
		var clash: bool = result[1]
		clashes += int(clash)
		if not _again and (not clash or clashes >= MAX_CLASHES):
			if clash:
				status = Status.OFFLINE
			break
		if clash and is_inside_tree():
			await get_tree().create_timer(CLASH_DELAY).timeout
	return status


## 玩家选定一份。另一份先备份到云端，备份失败就什么都不改。
func resolve(slot: int, use_cloud: bool) -> bool:
	while _busy:
		await finished
	var conflict: Conflict = conflicts.get(slot)
	if conflict == null or _local_sha(slot) != conflict.local_sha:
		return false
	_begin()
	var local := FileAccess.get_file_as_bytes(records.record_path(slot))
	var loser := local if use_cloud else conflict.bytes
	var done := false
	var saved := await _back_up("journey-%d" % slot, loser, "备份存档 %d" % slot)
	if saved == 201:
		if use_cloud:
			done = _import(slot, conflict.bytes, conflict.sha, conflict.local_sha)
		else:
			var code := await _put(_name(slot), local, conflict.sha, "存档 %d" % slot)
			done = code == 200
			if done:
				_remember(slot, conflict.local_sha)
	if done:
		conflicts.erase(slot)
	_end(Status.SYNCED if done else Status.OFFLINE)
	return done


## Git 的 blob 编号。本机算出的值可以直接和仓库列表比较。
static func blob_sha(bytes: PackedByteArray) -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA1)
	var header := ("blob %d" % bytes.size()).to_ascii_buffer()
	header.append(0)
	context.update(header)
	if not bytes.is_empty():
		context.update(bytes)
	return context.finish().hex_encode()


func _begin() -> void:
	_busy = true
	if is_inside_tree():
		get_tree().auto_accept_quit = false


func _end(status: Status) -> void:
	_busy = false
	_importing = false
	if is_inside_tree():
		get_tree().auto_accept_quit = true
		if _quitting:
			get_tree().quit()
		if status == Status.OFFLINE:
			_retry.start(RETRY_SECONDS)
		else:
			_retry.stop()
	finished.emit(status)


## 返回 [状态, 是否撞上另一台刚写入的版本]。
func _pass() -> Array:
	var reply: Array = await transport.call(HTTPClient.METHOD_GET, "", "")
	if reply[0] in [401, 403, 404]:
		return [Status.DENIED, false]
	var listing: Variant = JSON.parse_string(reply[1].get_string_from_utf8()) if reply[0] == 200 else null
	if not listing is Array:
		return [Status.OFFLINE, false]
	var remote := {}
	for entry in listing:
		if entry is Dictionary:
			remote[str(entry.get("name", ""))] = str(entry.get("sha", ""))
	var status := Status.SYNCED
	var clash := false
	var codes: Array[int] = []
	for slot in range(1, RecordRules.UI_SLOT_COUNT + 1):
		codes.append(await _sync_slot(slot, remote.get(_name(slot), "")))
	for name in autos.own_names():
		codes.append(await _sync_own_auto(name, remote.get(name, "")))
	if _importing:
		for name: String in remote:
			if AutoRecords.is_name(name) and name not in autos.own_names():
				codes.append(await _fetch_auto(name, remote[name]))
	for code in codes:
		clash = clash or code == 409
		if code != 409:
			status = maxi(status, code) as Status
	return [status, clash]


func _sync_own_auto(name: String, remote: String) -> int:
	var bytes := autos.read_bytes(name)
	var local := blob_sha(bytes) if not bytes.is_empty() else ""
	var base: String = _auto_base.get(name, "")
	if local == remote:
		_remember_auto(name, local)
		return Status.SYNCED
	if local == base or local.is_empty():
		# 重新安装，或同一种设备有两台。
		return await _fetch_auto(name, remote) if _importing and not remote.is_empty() else Status.SYNCED
	if remote != base and not remote.is_empty():
		var reply: Array = await transport.call(HTTPClient.METHOD_GET, name, "")
		if reply[0] != 200:
			return Status.OFFLINE
		if await _back_up(name.get_basename(), reply[1], "备份自动存档") != 201:
			return Status.OFFLINE
	return await _push_auto(name, bytes, remote)


## 别台的自动存档只读，直接换成云端那份。清单慢半拍时可能是旧的，不倒退。
func _fetch_auto(name: String, remote: String) -> int:
	var bytes := autos.read_bytes(name)
	if not bytes.is_empty() and blob_sha(bytes) == remote:
		return Status.SYNCED
	var reply: Array = await transport.call(HTTPClient.METHOD_GET, name, "")
	if reply[0] != 200:
		return Status.OFFLINE
	if blob_sha(reply[1]) != remote:
		return 409
	var state = SaveStore.decode(reply[1])
	if state == null:
		push_warning("The cloud record %s cannot be read by this version." % name)
		return Status.SYNCED
	var known = SaveStore.decode(bytes) if not bytes.is_empty() else null
	if known != null and known.saved_at_unix > state.saved_at_unix:
		return Status.SYNCED
	if not autos.store(name, reply[1]):
		return Status.OFFLINE
	if name in autos.own_names():
		_remember_auto(name, remote)
	return Status.SYNCED


func _push_auto(name: String, bytes: PackedByteArray, remote: String) -> int:
	var code := await _put(name, bytes, remote, "自动存档")
	if code == 200 or code == 201:
		_remember_auto(name, blob_sha(bytes))
	return _outcome(code)


func _back_up(name: String, bytes: PackedByteArray, message: String) -> int:
	var stamp := Time.get_datetime_string_from_system(true).replace(":", "").replace("-", "")
	return await _put("backup/%s-%s-%s.json" % [name, stamp, blob_sha(bytes).left(8)], bytes, "", message)


## 返回 Status，或以 409 表示云端版本已变，需要重新比对。
func _sync_slot(slot: int, remote: String) -> int:
	var info := records.get_slot(slot)
	conflicts.erase(slot)
	if info.kind == RecordRules.RecordSlotKind.UNREADABLE:
		return Status.SYNCED # 坏档留给玩家处理，不上传也不覆盖。
	var local := _local_sha(slot)
	var base: String = _base.get(slot, "")
	if local == remote:
		_remember(slot, local)
		return Status.SYNCED
	# 只有一边变动，或另一边只是删除，都以有新进度的一边为准。
	if remote == base or (remote.is_empty() and local != base):
		return await _push(slot, local, remote)
	var take := local == base or local.is_empty()
	if take and not _importing:
		return Status.SYNCED
	if remote.is_empty():
		# 列表可能慢半拍，删除本机档位前再确认一次。删掉的档位仍留在恢复目录。
		var gone: Array = await transport.call(HTTPClient.METHOD_GET, _name(slot), "")
		if gone[0] != 404 or _local_sha(slot) != local:
			return Status.OFFLINE
		if not records.try_delete_confirmed(slot)[0]:
			return Status.OFFLINE
		_remember(slot, "")
		return Status.SYNCED
	var reply: Array = await transport.call(HTTPClient.METHOD_GET, _name(slot), "")
	if reply[0] != 200:
		return Status.OFFLINE
	var bytes: PackedByteArray = reply[1]
	if blob_sha(bytes) != remote:
		return 409
	var state = SaveStore.decode(bytes)
	if state == null:
		push_warning("The cloud record %d cannot be read by this version." % slot)
		return Status.OFFLINE
	# 云端比本机旧，多半是列表还没更新。交给玩家决定，不自动倒退进度。
	if take and (local.is_empty() or state.saved_at_unix >= info.saved_at):
		return Status.SYNCED if _import(slot, bytes, remote, local) else Status.OFFLINE
	var conflict := Conflict.new()
	conflict.sha = remote
	conflict.bytes = bytes
	conflict.local_sha = local
	conflict.state = state
	conflicts[slot] = conflict
	return Status.CONFLICT


func _push(slot: int, local: String, remote: String) -> int:
	var code: int
	if local.is_empty():
		var body := JSON.stringify({"message": "删除存档 %d（%s）" % [slot, OS.get_name()], "sha": remote})
		code = (await transport.call(HTTPClient.METHOD_DELETE, _name(slot), body))[0]
	else:
		var bytes := FileAccess.get_file_as_bytes(records.record_path(slot))
		local = blob_sha(bytes)
		code = await _put(_name(slot), bytes, remote, "存档 %d" % slot)
	if code == 200 or code == 201:
		_remember(slot, local)
	return _outcome(code)


static func _outcome(code: int) -> int:
	match code:
		200, 201:
			return Status.SYNCED
		409, 422:
			return 409
		401, 403, 404:
			return Status.DENIED
	return Status.OFFLINE


func _put(path: String, bytes: PackedByteArray, sha: String, message: String) -> int:
	var body := {"message": "%s（%s）" % [message, OS.get_name()], "content": Marshalls.raw_to_base64(bytes)}
	if not sha.is_empty():
		body["sha"] = sha
	return (await transport.call(HTTPClient.METHOD_PUT, path, JSON.stringify(body)))[0]


func _import(slot: int, bytes: PackedByteArray, sha: String, expected: String) -> bool:
	var unchanged := func() -> bool: return _local_sha(slot) == expected
	if not records.try_import(slot, bytes, unchanged)[0]:
		return false
	_remember(slot, sha)
	imported[slot] = true
	return true


func _local_sha(slot: int) -> String:
	var path := records.record_path(slot)
	return blob_sha(FileAccess.get_file_as_bytes(path)) if FileAccess.file_exists(path) else ""


static func _name(slot: int) -> String:
	return "journey-%d.json" % slot


func _state_path() -> String:
	return records.directory_path.path_join(STATE_FILE)


func _read_state() -> void:
	if not FileAccess.file_exists(_state_path()):
		return
	var saved: Variant = JSON.parse_string(FileAccess.get_file_as_string(_state_path()))
	if not saved is Dictionary or saved.get("repository") != _repository or not saved.get("slots") is Dictionary:
		return
	for slot in range(1, RecordRules.UI_SLOT_COUNT + 1):
		_base[slot] = str(saved["slots"].get(str(slot), ""))
	if saved.get("autos") is Dictionary: # 旧版写的文件没有这一项。
		for name in autos.own_names():
			_auto_base[name] = str(saved["autos"].get(name, ""))


func _remember(slot: int, sha: String) -> void:
	if _base.get(slot, "") == sha:
		return
	_base[slot] = sha
	_write_state()


func _remember_auto(name: String, sha: String) -> void:
	if _auto_base.get(name, "") != sha:
		_auto_base[name] = sha
		_write_state()


func _write_state() -> void:
	var slots := {}
	for key in _base:
		slots[str(key)] = _base[key]
	var temporary := _state_path() + ".writing"
	if SaveFiles.ensure_directory(records.directory_path) and SaveFiles.write_bytes(temporary,
			JSON.stringify({"repository": _repository, "slots": slots, "autos": _auto_base}, "    ").to_utf8_buffer()):
		SaveFiles.replace(temporary, _state_path())


func _github(method: int, path: String, body: String) -> Array:
	var http := HTTPRequest.new()
	http.timeout = TIMEOUT
	http.use_threads = true # 加密连线较重，不占用画面。切到后台后也能送完。
	add_child(http)
	var headers := PackedStringArray(["Authorization: Bearer " + _token, "User-Agent: TunShiTianDi",
		"X-GitHub-Api-Version: 2022-11-28", "Cache-Control: no-cache", "Accept: application/vnd.github"
		+ (".raw+json" if method == HTTPClient.METHOD_GET and not path.is_empty() else "+json")])
	var url := "https://api.github.com/repos/%s/contents/%s" % [_repository, path]
	var reply := [0, PackedByteArray()]
	if http.request(url, headers, method, body) == OK:
		var result: Array = await http.request_completed
		if result[0] == HTTPRequest.RESULT_SUCCESS:
			reply = [result[1], result[3]]
	http.queue_free()
	return reply
