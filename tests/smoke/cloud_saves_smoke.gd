## 用实际按键走读档、冲突选择和存档上传的画面。云端是内存仓库，存档写在单独的测试目录。
## 截图目录可用 -- --output <dir> 指定。
extends SceneTree

const Fake := preload("res://tests/unit/state/cloud_saves_selfcheck.gd").FakeRepository

var app: GameApplication
var repo := Fake.new()
var output := ""
var errors := 0


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.has("--output"):
		output = args[args.find("--output") + 1]
	app = load("res://game/main/main.tscn").instantiate()
	root.add_child(app)
	await process_frame
	var home := "user://test_cloud_saves/%s" % OS.get_process_id()
	app.saves = SaveStore.new(home)
	var cloud := CloudSaves.new(GameRecords.record_directory(app), "me/saves")
	cloud.transport = repo.request
	app.cloud = cloud
	app.add_child(cloud)
	repo.delay = self
	await _run()
	print("SMOKE CLOUD UI %s FAILS=%d" % ["OK" if errors == 0 else "FAILED", errors])
	quit(0 if errors == 0 else 1)


func _run() -> void:
	# 另一台留下的进度，本机还没有存档。
	_remote(1, 111, 5000)
	GameRecords.show_original_records_main(app, 1)
	await press("fc_confirm")
	await settle()
	check(app.menu.slots.size() == 3 and app.menu.slots[0].kind == RecordRules.RecordSlotKind.STARTED, "读档页取回云端进度")
	await shot("1_loaded")
	await press("fc_confirm")
	await wait_mode(ScreenMode.WORLD)
	check(app.state != null and app.state.gold == 111, "读出另一台的进度")
	# 存回第一档，等上传结果。
	app.state.gold = 222
	await save_here(1)
	check("已同步到云端" in app.menu.question, "存档后显示已同步")
	check(SaveStore.decode(repo.files["journey-1.json"]).gold == 222, "云端收到新进度")
	await shot("2_uploaded")
	# 断网时存档不受影响。
	repo.forced = -1
	await save_here(1)
	check("稍后自动上传" in app.menu.question, "断网时说明稍后上传")
	await shot("3_offline_save")
	repo.forced = 0
	# 两边都有新进度。
	app.state.gold = 333
	assert(GameRecords.record_directory(app).try_save(app.state, 1)[0])
	_remote(1, 444, int(Time.get_unix_time_from_system()) + 600)
	GameRecords.show_load(app)
	await settle()
	check("两边都有新进度" in app.menu.question and app.menu.selection == 1, "询问用哪一份，默认停在较新的")
	await shot("4_conflict")
	await press("fc_confirm")
	await settle()
	check(app.menu.question.is_empty() and app.menu.slots.size() == 3, "选完进入读档列表")
	check(GameRecords.record_directory(app).try_load(1)[1].gold == 444, "改用云端进度")
	check(repo.files.keys().any(func(name): return name.begins_with("backup/")), "本机那份已备份")
	# 没读过就想覆盖。
	GameRecords.open_save(app, app.return_to_world, app.return_to_world)
	await wait_frames(3)
	await press("fc_confirm")
	check("另一边的新进度" in app.menu.question, "覆盖前特别提醒")
	await shot("5_overwrite")
	# 断网时读档仍能继续。
	repo.forced = -1
	GameRecords.show_load(app)
	await settle()
	check("连不上云端" in app.menu.question, "断网时说明并继续")
	await shot("6_offline_load")
	await press("fc_confirm")
	check(app.menu.question.is_empty() and app.menu.slots.size() == 3, "断网仍可选档")
	repo.forced = 401
	GameRecords.show_load(app)
	await settle()
	check("授权无效" in app.menu.question, "授权失效时说明")
	await shot("7_denied")
	# 等待途中跳过。
	repo.forced = 0
	GameRecords.show_load(app)
	check("正在同步" in app.menu.question, "等待时显示进度")
	await shot("8_waiting")
	GameRecords.show_load(app)
	app.menu.entries[0].selected.call()
	check(app.menu.slots.size() == 3 and app.menu.question.is_empty(), "可以跳过等待")
	var skipped = app.menu
	await wait_frames(30)
	check(app.menu == skipped, "同步完成后不会抢走画面")


func _remote(slot: int, gold: int, when: int) -> void:
	var state := GameState.new_game(true)
	state.gold = gold
	state.level = 12
	var data := SaveStore._to_dict(state)
	data["savedAtUnix"] = when
	repo.files["journey-%d.json" % slot] = JSON.stringify(data).to_utf8_buffer()


func save_here(slot: int) -> void:
	app.active_slot = slot
	GameRecords.open_save(app, app.return_to_world, app.return_to_world)
	await wait_frames(3)
	await press("fc_confirm")
	app.menu.selection = 0
	await press("fc_confirm")
	await settle()


## 等到不再显示进行中的提示。
func settle() -> void:
	for i in 300:
		await process_frame
		if app.mode == ScreenMode.MENU and app.menu is RecordPanel and not "…" in app.menu.question:
			break
	await wait_frames(3)


func wait_mode(mode: int) -> void:
	for i in 600:
		if app.mode == mode:
			return
		await process_frame


func wait_frames(count: int) -> void:
	for i in count:
		await process_frame


func press(key: String) -> void:
	Input.action_press(key)
	await wait_frames(5)
	Input.action_release(key)
	await wait_frames(4)


func shot(name: String) -> void:
	if not output.is_empty():
		await wait_frames(40) # 等窗口淡入完成。
		await app.capture_frame_async(output.path_join(name + ".png"))


func check(cond: bool, label: String) -> void:
	if cond:
		print("  ok  ", label)
	else:
		errors += 1
		printerr("  FAIL ", label, " mode=", app.mode, " question=", app.menu.question if app.menu is RecordPanel else null)
