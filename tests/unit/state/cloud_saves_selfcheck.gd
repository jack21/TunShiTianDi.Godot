## 云端存档同步：两台机器共用一个内存仓库，走完上传、取回、冲突、断网和删除。
## 运行：Godot --headless --path <proj> -s res://tests/unit/state/cloud_saves_selfcheck.gd
extends SceneTree

const ROOT := "user://selfcheck_cloud"
const S := CloudSaves.Status


## 模拟 GitHub contents 接口，写入时比对 sha。
class FakeRepository extends RefCounted:
	var files := {"README.md": "x".to_utf8_buffer()}
	var forced := 0
	var writes := 0
	var before_write := Callable()
	var stale_listing = null
	var delay: SceneTree = null
	var calls: Array[String] = []

	func request(method: int, path: String, body: String) -> Array:
		calls.append("%d %s" % [method, path])
		if delay != null:
			await delay.process_frame
			await delay.process_frame
		if forced != 0:
			return [forced if forced > 0 else 0, PackedByteArray()]
		if method == HTTPClient.METHOD_GET:
			if path.is_empty():
				return [200, JSON.stringify(stale_listing if stale_listing != null else listing()).to_utf8_buffer()]
			return [200, files[path]] if files.has(path) else [404, PackedByteArray()]
		if before_write.is_valid():
			var hook := before_write
			before_write = Callable()
			hook.call()
		var data: Dictionary = JSON.parse_string(body)
		var current: String = CloudSaves.blob_sha(files[path]) if files.has(path) else ""
		if str(data.get("sha", "")) != current:
			return [409 if data.has("sha") else 422, PackedByteArray()]
		writes += 1
		if method == HTTPClient.METHOD_DELETE:
			files.erase(path)
			return [200, PackedByteArray()]
		files[path] = Marshalls.base64_to_raw(data["content"])
		return [200 if not current.is_empty() else 201, PackedByteArray()]

	func listing() -> Array:
		var rows := []
		for name in files:
			if not name.contains("/"):
				rows.append({"name": name, "sha": CloudSaves.blob_sha(files[name])})
		return rows


var _fails := 0
var repo: FakeRepository
var tv: CloudSaves
var mac: CloudSaves


func _check(cond: bool, label: String) -> void:
	if cond:
		print("  ok  ", label)
	else:
		_fails += 1
		printerr("  FAIL ", label)


func _device(folder: String) -> CloudSaves:
	var cloud := CloudSaves.new(RecordStore.new(SaveStore.new(ROOT.path_join(folder))), "me/saves")
	cloud.transport = repo.request
	cloud.autos.device = folder
	root.add_child(cloud)
	return cloud


func _reset() -> void:
	for cloud in [tv, mac]:
		if cloud != null:
			cloud.free()
	_purge(ROOT)
	repo = FakeRepository.new()
	tv = _device("tv")
	mac = _device("mac")
	await process_frame # 等两个节点进入场景树。


func _save(cloud: CloudSaves, slot: int, gold: int, when := 0) -> void:
	var state := GameState.new_game(true)
	state.gold = gold
	assert(cloud.records.try_save(state, slot)[0])
	if when != 0:
		# 固定保存时间，不依赖测试执行的快慢。
		var path := cloud.records.record_path(slot)
		var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
		data["savedAtUnix"] = when
		SaveFiles.write_bytes(path, JSON.stringify(data).to_utf8_buffer())


func _gold(cloud: CloudSaves, slot: int) -> int:
	var loaded := cloud.records.try_load(slot)
	return loaded[1].gold if loaded[0] else -1


func _backups() -> Array:
	return repo.files.keys().filter(func(name): return name.begins_with("backup/"))


func _backup_gold() -> Array:
	return _backups().map(func(name): return SaveStore.decode(repo.files[name]).gold)


func _initialize() -> void:
	_check(CloudSaves.blob_sha("hello\n".to_utf8_buffer()) == "ce013625030ba8dba906f756967f9e9ca394464a", "blob 编号与 git 相同")
	_check(CloudSaves.from_config(null, "res://missing.json") == null, "没有设置文件时关闭同步")
	await _handover()
	await _conflicts()
	await _late_conflict()
	await _offline()
	await _deleting()
	await _damaged()
	await _overlapping()
	await process_frame
	await _automatic()
	await _automatic_clash()
	await process_frame # 刚由信号唤醒，下一帧才能释放节点。
	for cloud in [tv, mac]:
		cloud.free()
	_purge(ROOT)
	print("SMOKE CLOUD SAVES %s FAILS=%d" % ["OK" if _fails == 0 else "FAILED", _fails])
	quit(0 if _fails == 0 else 1)


func _handover() -> void:
	await _reset()
	_save(tv, 1, 100, 1000)
	_check(await tv.sync(false) == S.SYNCED and repo.files.has("journey-1.json"), "电视存档后上传")
	_check(await mac.sync(false) == S.SYNCED and _gold(mac, 1) == -1, "游戏进行中不取回")
	_check(await mac.sync(true) == S.SYNCED and _gold(mac, 1) == 100 and mac.imported.has(1), "读档页取回并标记")
	_check(FileAccess.get_file_as_bytes(mac.records.record_path(1)) == repo.files["journey-1.json"], "取回内容逐字节相同")
	_save(mac, 1, 200, 2000)
	_save(mac, 3, 300, 2000)
	await mac.sync(false)
	await tv.sync(true)
	_check(_gold(tv, 1) == 200 and _gold(tv, 3) == 300, "换回电视接着玩")
	var count := repo.writes
	mac.free()
	mac = _device("mac")
	await mac.sync(true)
	await tv.sync(true)
	_check(repo.writes == count, "没有变动时不写云端，重开后仍记得版本")
	repo.stale_listing = repo.listing()
	_save(mac, 1, 250, 3000)
	repo.stale_listing = null
	var old := repo.listing()
	await mac.sync(false)
	repo.stale_listing = old
	_check(await mac.sync(true) == S.OFFLINE and _gold(mac, 1) == 250, "列表慢半拍时不倒退进度")
	repo.stale_listing = null
	_check(await mac.sync(true) == S.SYNCED and mac.conflicts.is_empty(), "列表更新后自动恢复")


func _conflicts() -> void:
	for use_cloud in [true, false]:
		await _reset()
		_save(tv, 2, 10, 1000)
		_save(mac, 2, 20, 2000)
		await tv.sync(true)
		_check(await mac.sync(true) == S.CONFLICT and mac.conflicts.has(2), "两边都有进度时询问")
		_check(_gold(mac, 2) == 20 and SaveStore.decode(repo.files["journey-2.json"]).gold == 10, "决定前两份都不动")
		repo.forced = 500
		_check(not await mac.resolve(2, use_cloud) and _gold(mac, 2) == 20 and mac.conflicts.has(2), "备份失败时不改")
		repo.forced = 0
		_check(await mac.resolve(2, use_cloud), "选定一份")
		var kept := 10 if use_cloud else 20
		_check(_backup_gold() == [30 - kept], "另一份留在云端备份")
		await tv.sync(true)
		_check(_gold(mac, 2) == kept and _gold(tv, 2) == kept and mac.conflicts.is_empty(), "两边一致：%d" % kept)


func _late_conflict() -> void:
	await _reset()
	_save(tv, 1, 1, 1000)
	await tv.sync(false)
	await mac.sync(true)
	_save(tv, 1, 2, 2000)
	_save(mac, 1, 3, 2500)
	# 列表取得之后、写入之前，另一台刚好存档。
	repo.before_write = func() -> void:
		repo.files["journey-1.json"] = FileAccess.get_file_as_bytes(tv.records.record_path(1))
	var status: int = await mac.sync(true)
	_check(status == S.CONFLICT and SaveStore.decode(repo.files["journey-1.json"]).gold == 2, "上传时撞上另一台，不覆盖对方")
	_check(_gold(mac, 1) == 3, "本机进度保留")
	# 选择期间本机又存档，旧的选择作废。
	_save(mac, 1, 4, 2600)
	_check(not await mac.resolve(1, true) and _gold(mac, 1) == 4, "选择期间有新存档就作废")


func _offline() -> void:
	await _reset()
	_save(mac, 1, 5, 1000)
	repo.forced = -1
	_check(await mac.sync(false) == S.OFFLINE and not mac._retry.is_stopped(), "断网时稍后重试")
	repo.forced = 401
	_check(await mac.sync(false) == S.DENIED and _gold(mac, 1) == 5, "授权失效时说明原因")
	repo.forced = 404
	_check(await mac.sync(true) == S.DENIED and _gold(mac, 1) == 5, "仓库读不到时不当成全部删除")
	repo.forced = 0
	_check(await mac.sync(false) == S.SYNCED and repo.files.has("journey-1.json") and mac._retry.is_stopped(), "恢复后补传")


func _deleting() -> void:
	await _reset()
	_save(tv, 1, 7, 1000)
	_save(tv, 2, 8, 1000)
	await tv.sync(true)
	await mac.sync(true)
	tv.records.try_delete_confirmed(1)
	tv.records.try_delete_confirmed(2)
	_save(mac, 2, 9, 2000)
	await tv.sync(false)
	_check(not repo.files.has("journey-1.json"), "删除同步到云端")
	await mac.sync(true)
	_check(_gold(mac, 1) == -1 and mac.records.get_slot(1).kind == RecordRules.RecordSlotKind.EMPTY, "另一台也变成空位")
	_check(_gold(mac, 2) == 9 and repo.files.has("journey-2.json"), "一边删除、一边有新进度时保留新进度")
	_save(mac, 3, 6, 1000)
	var before := repo.listing()
	await mac.sync(false)
	repo.stale_listing = before
	await mac.sync(true)
	_check(_gold(mac, 3) == 6, "列表还没出现新档时不会误删")


func _damaged() -> void:
	await _reset()
	_save(mac, 1, 11, 1000)
	await mac.sync(true)
	repo.files["journey-1.json"] = "{}broken".to_utf8_buffer()
	_check(await mac.sync(true) == S.OFFLINE and _gold(mac, 1) == 11, "云端内容损坏时不取回")
	await _reset()
	_save(mac, 1, 12, 1000)
	await mac.sync(true)
	SaveFiles.write_bytes(mac.records.record_path(1), "bad".to_utf8_buffer())
	await mac.sync(true)
	_check(SaveStore.decode(repo.files["journey-1.json"]).gold == 12, "本机坏档不会上传")


func _overlapping() -> void:
	await _reset()
	repo.delay = self
	_save(mac, 1, 1, 1000)
	mac.sync(true)
	await process_frame
	_save(mac, 1, 2, 2000)
	_check(await mac.sync(false) == S.SYNCED and SaveStore.decode(repo.files["journey-1.json"]).gold == 2, "同步途中再次存档，最后一份会上传")
	_check(auto_accept_quit, "同步结束后恢复正常关闭")
	_save(tv, 1, 5, 1500)
	tv.sync(true)
	_save(tv, 2, 6, 1500)
	var status: int = await tv.sync(true)
	_check(status == S.CONFLICT and repo.files.has("journey-2.json"), "一个档位冲突不影响其他档位")


func _auto(cloud: CloudSaves, gold: int, when: int, played := 0.0) -> void:
	var state := GameState.new_game(true)
	state.gold = gold
	var data := SaveStore._to_dict(state)
	data["savedAtUnix"] = when
	data["playSeconds"] = played
	assert(cloud.autos.write(data))


func _autos(cloud: CloudSaves) -> Array:
	return cloud.autos.entries().map(func(entry): return [entry.label, entry.info.state.gold])


## 两台各写自己的一格，互相只读。
func _automatic() -> void:
	await _reset()
	_auto(tv, 10, 1000)
	repo.calls.clear()
	await tv.push_autos()
	_check(repo.calls == ["%d auto-tv.json" % HTTPClient.METHOD_PUT], "自动存档第一个请求就是上传，不先取清单")
	_auto(mac, 20, 2000)
	_check(await mac.sync(false) == S.SYNCED and _autos(mac) == [["Mac自动", 20]], "游戏进行中不取回别台的自动存档")
	_check(await mac.sync(true) == S.SYNCED and _autos(mac) == [["Mac自动", 20], ["电视自动", 10]], "读档页列出两台的自动存档，新的在前")
	_auto(tv, 11, 3000)
	_check(await tv.sync(true) == S.SYNCED and tv.conflicts.is_empty(), "两台都有新进度时不询问")
	await mac.sync(true)
	_check(_autos(tv) == [["电视自动", 11], ["Mac自动", 20]] and _autos(mac) == _autos(tv), "两台看到相同的内容")
	_check(_backups().is_empty(), "正常往来不产生备份")
	var count := repo.writes
	mac.free()
	mac = _device("mac")
	await mac.push_autos()
	await mac.sync(true)
	_check(repo.writes == count, "没有新进度时不写云端，重开后仍记得版本")
	# 改玩别的进度，原本那份移到备份格，也传到另一台。
	_auto(tv, 12, 4000, 700.0)
	_auto(tv, 1, 5000, 0.0)
	await tv.push_autos()
	await mac.sync(true)
	_check(_autos(mac) == [["电视自动", 1], ["电视备份", 12], ["Mac自动", 20]], "新游戏不会盖掉原本的自动存档")
	_auto(tv, 2, 6000, 30.0)
	_check(["电视备份", 12] in _autos(tv), "备份格留着较久的旅程")
	# 三个档位和自动存档各走各的。
	_save(tv, 1, 77, 7000)
	await tv.sync(false)
	await mac.sync(true)
	_check(_gold(mac, 1) == 77 and ["电视自动", 2] in _autos(mac), "手动存档时一并补传")


func _automatic_clash() -> void:
	await _reset()
	_auto(tv, 10, 1000)
	await tv.push_autos()
	var second := _device("tv2")
	second.autos.device = "tv"
	_auto(second, 20, 2000)
	await second.push_autos()
	_check(SaveStore.decode(repo.files["auto-tv.json"]).gold == 20 and _backup_gold() == [10], "同一种设备有两台时，先备份再写")
	await tv.sync(true)
	_check(_autos(tv) == [["电视自动", 20]], "没有新进度的那台改用云端的")
	second.free()
	# 断网、授权失效和重试。
	_auto(tv, 30, 3000)
	repo.forced = -1
	await tv.push_autos()
	_check(not tv._retry.is_stopped(), "断网时稍后重试")
	repo.forced = 0
	await tv.sync(false)
	_check(SaveStore.decode(repo.files["auto-tv.json"]).gold == 30 and tv._retry.is_stopped(), "恢复后补传")
	_save(tv, 1, 5, 3500)
	repo.forced = -1
	await tv.sync(false)
	repo.forced = 0
	_auto(tv, 31, 3600)
	await tv.push_autos()
	_check(not tv._retry.is_stopped() and not repo.files.has("journey-1.json"), "自动存档传完后，三个档位仍会重试")
	# 清单慢半拍时不倒退，也不误删。
	await tv.sync(false)
	await mac.sync(true)
	var old := repo.listing()
	_auto(tv, 32, 4000)
	await tv.push_autos()
	await mac.sync(true)
	repo.stale_listing = old
	await mac.sync(true)
	await tv.sync(true)
	_check(_autos(tv) == [["电视自动", 32]] and _autos(mac) == [["电视自动", 32]], "清单慢半拍时不倒退")
	repo.stale_listing = null
	# 正在同步时要求上传，同一轮带上。
	repo.delay = self
	_save(tv, 2, 6, 4500)
	tv.sync(false)
	_auto(tv, 33, 5000)
	tv.push_autos()
	await tv.finished
	_check(SaveStore.decode(repo.files["auto-tv.json"]).gold == 33 and repo.files.has("journey-2.json"), "同步途中再次自动存档，也会上传")
	repo.delay = null
	# 坏档。
	repo.files["auto-mac.json"] = "{}broken".to_utf8_buffer()
	_check(await tv.sync(true) == S.SYNCED and _autos(tv) == [["电视自动", 33]], "别台的坏档不取回")
	_auto(tv, 34, 6000)
	SaveFiles.write_bytes(tv.autos.path_of("auto-tv.json"), PackedByteArray())
	_check(_autos(tv) == [["电视自动", 33]], "断电写坏时改读上一份")
	await tv.sync(false)
	_check(SaveStore.decode(repo.files["auto-tv.json"]).gold == 33, "写坏的内容不上传")


func _purge(path: String) -> void:
	var folder := DirAccess.open(path)
	if folder == null:
		return
	folder.include_hidden = true
	for name in folder.get_files():
		folder.remove(name)
	for name in folder.get_directories():
		_purge(path.path_join(name))
	DirAccess.remove_absolute(path)
