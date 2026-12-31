## 自动存档的时机与读档画面。使用正式场景和单独的测试目录，云端是内存仓库。
## 截图目录可用 -- --output <dir> 指定。
extends SceneTree

const Fake := preload("res://tests/unit/state/cloud_saves_selfcheck.gd").FakeRepository

var app: GameApplication
var auto: AutoSave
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
	check(app.auto_save == null, "测试启动时不写玩家的存档目录")
	app.saves = SaveStore.new("user://test_auto_save/%s" % OS.get_process_id())
	auto = AutoSave.new(app, "tv")
	app.auto_save = auto
	app.add_child(auto)
	app.cloud = CloudSaves.new(GameRecords.record_directory(app), "me/saves")
	app.cloud.autos.device = "tv"
	app.cloud.transport = repo.request
	app.add_child(app.cloud)
	await _timing()
	await _background()
	await _loading()
	await _closing()
	print("SMOKE AUTO SAVE %s FAILS=%d" % ["OK" if errors == 0 else "FAILED", errors])
	quit(0 if errors == 0 else 1)


func _timing() -> void:
	enter_village()
	await wait_frames(3)
	auto._since_save = 1000
	await settle()
	check(saved() == null, "刚进地图、没有进度时不存")
	app.state.gold = 101
	auto._since_save = AutoSave.INTERVAL - 1
	await wait_frames(5)
	check(auto._task == -1 and saved() == null, "未满间隔不存")
	auto._since_save = AutoSave.INTERVAL
	await settle()
	check(saved() != null and saved().gold == 101, "满间隔后存档")
	var stamp := FileAccess.get_file_as_bytes(auto.files.path_of("auto-tv.json"))
	auto._since_save = 1000
	await settle()
	check(FileAccess.get_file_as_bytes(auto.files.path_of("auto-tv.json")) == stamp, "停着不动时不重复写")
	# 连续走路时也能存，位置是刚踩到的那一格。
	var start := Vector2i(app.state.x, app.state.y)
	auto._since_save = 0.0
	var walking := false
	for direction in ["move_right", "move_left", "move_down"]:
		Input.action_press(direction)
		await create_timer(0.3).timeout
		walking = app.moving
		auto._since_save = 1000
		await create_timer(0.3).timeout
		walking = walking and auto._since_save < 1000
		Input.action_release(direction)
		await create_timer(0.3).timeout
		if walking:
			break
	await settle()
	check(walking and start != Vector2i(app.state.x, app.state.y) and Vector2i(saved().x, saved().y) != start, "走路途中存档")
	# 换地图后提早存。
	app.state.gold = 102
	auto._since_save = AutoSave.EVENT_GAP
	await wait_frames(5)
	check(saved().gold != 102, "同一张地图等满间隔")
	auto._place = 1
	await settle()
	check(saved().gold == 102, "换地图后提早存")
	# 不能存的时候。
	app.state.gold = 103
	app.moving = true
	auto.save_now()
	app.moving = false
	GameDialogue.say(app, "测试", -1, app.return_to_world)
	auto._since_save = 1000
	await wait_frames(5)
	app.propagate_notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(saved().gold == 102, "走到一半和对白中不存")
	app.return_to_world()
	auto._since_save = 0.0
	GameBattle.start_fixed_battle(app, 0)
	await wait_mode(ScreenMode.BATTLE)
	auto._since_save = 1000
	await wait_frames(10)
	app.propagate_notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(app.battle != null and saved().gold == 102 and auto._due, "战斗中不存，打完后补存")


func _background() -> void:
	enter_village()
	await wait_frames(3)
	app.state.gold = 201
	repo.calls.clear()
	auto._unsent = false
	app.propagate_notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(saved().gold == 201, "切到后台时当场写完")
	check(repo.calls == ["%d auto-tv.json" % HTTPClient.METHOD_PUT], "切到后台时当场上传")
	await wait_frames(5)
	app.propagate_notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(repo.calls.size() == 1, "没有新进度时不重复上传")
	# 行军菜单里按下主画面键。
	app.state.gold = 202
	GameMenus.show_commands(app)
	await wait_frames(3)
	app.propagate_notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(saved().gold == 202, "行军菜单中切到后台也存")
	app.return_to_world()
	# 平常几分钟才上传一次。
	app.state.gold = 203
	repo.calls.clear()
	auto._since_upload = 0.0
	auto._since_save = AutoSave.INTERVAL
	await settle()
	await wait_frames(5)
	check(saved().gold == 203 and repo.calls.is_empty(), "本机先存，还不上传")
	auto._since_upload = AutoSave.UPLOAD_INTERVAL
	await wait_frames(5)
	check(repo.calls.size() == 1 and SaveStore.decode(repo.files["auto-tv.json"]).gold == 203, "满几分钟后上传")


func _loading() -> void:
	# 手动存档后切到后台，不再多存一份。
	app.active_slot = 2
	GameRecords.open_save(app, app.return_to_world, app.return_to_world)
	await wait_frames(3)
	await press("fc_confirm")
	await wait_question()
	await press("fc_confirm")
	app.propagate_notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	var state: GameState = GameRecords.record_directory(app).try_load(2)[1]
	check(state.gold == 203 and saved().saved_at_unix <= state.saved_at_unix and not auto._unsent, "手动存档后不重复自动存")
	# 另一台较新的自动存档。
	var other := GameState.new_game(true)
	other.gold = 555
	other.level = 12
	var data := SaveStore._to_dict(other)
	data["savedAtUnix"] = int(Time.get_unix_time_from_system()) + 600
	data["playSeconds"] = 5000.0
	data["recordSlot"] = 3
	repo.files["auto-mac.json"] = JSON.stringify(data).to_utf8_buffer()
	app.state.gold = 204
	app.state.play_seconds = 4000.0
	GameRecords.show_load(app)
	await wait_question()
	check(labels() == ["存档 1", "存档 2", "存档 3", "Mac自动", "电视自动"], "读档页列出自动存档")
	check(app.menu.selection == 3, "光标停在最新的进度")
	await shot("1_load_newest")
	app.menu.selection = 0
	await shot("2_load_top")
	app.menu.selection = 4
	await shot("3_load_bottom")
	app.menu.selection = 3
	await press("fc_confirm")
	check("读取Mac自动存档" in app.menu.question, "行军中读取前确认")
	await shot("4_confirm")
	app.menu.back.call()
	check(app.menu.selection == 3, "取消后光标留在原位")
	await press("fc_confirm")
	app.menu.selection = 0
	await press("fc_confirm")
	await wait_mode(ScreenMode.WORLD)
	check(app.state.gold == 555 and app.active_slot == 3, "接着另一台的进度玩，记得原本的档位")
	check(saved().gold == 204, "离开前的进度留在自动存档")
	# 从标题开新游戏，之前的进度移到备份格。
	GameOpening.return_from_field(app)
	check(app.state == null and app.records_active, "返回标题")
	enter_village()
	await wait_frames(3)
	app.state.gold = 1
	auto.save_now()
	check(saved().gold == 1 and auto.entries().any(func(entry): return entry.label == "电视备份" and entry.info.state.gold == 204),
			"新游戏不会盖掉原本的自动存档")
	# 标题画面直接读取。
	GameOpening.return_from_field(app)
	GameRecords.show_load(app)
	await wait_question()
	check(labels().size() == 6, "标题读档页也列出全部")
	await shot("5_title_load")
	app.menu.selection = labels().find("电视自动")
	await press("fc_confirm")
	await wait_mode(ScreenMode.WORLD)
	check(app.state.gold == 1, "从标题读取自动存档")
	# 保存页仍只有三个位置。
	GameRecords.open_save(app, app.return_to_world, app.return_to_world)
	check(labels() == ["存档 1", "存档 2", "存档 3"], "自动存档格不能手动写入")
	app.return_to_world()


func _closing() -> void:
	await wait_frames(3)
	app.state.gold = 301
	repo.delay = self
	app.propagate_notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	check(saved().gold == 301 and not auto_accept_quit and app.cloud._quitting, "关闭窗口时存档，等上传完才退出")
	# 不让游戏真的退出，只看上传结果。
	app.cloud._quitting = false
	await app.cloud.finished
	check(SaveStore.decode(repo.files["auto-tv.json"]).gold == 301 and auto_accept_quit, "上传完成")
	repo.delay = null


func enter_village() -> void:
	var saves := app.saves
	app.battle = null
	app.battle_controller = null
	app.records_active = false
	app.start_village_preview()
	app.saves = saves


func saved():
	return SaveStore.decode(auto.files.read_bytes("auto-tv.json"))


func labels() -> Array:
	return app.menu.slots.map(func(row): return row.label)


## 等工作线程写完。
func settle() -> void:
	await wait_frames(3)
	for i in 300:
		if auto._task == -1:
			return
		await process_frame


func wait_question() -> void:
	for i in 300:
		await process_frame
		if app.menu is RecordPanel and not "…" in app.menu.question:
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
		await wait_frames(40)
		await app.capture_frame_async(output.path_join(name + ".png"))


func check(cond: bool, label: String) -> void:
	if cond:
		print("  ok  ", label)
	else:
		errors += 1
		printerr("  FAIL ", label, " mode=", app.mode, " labels=", labels() if app.menu is RecordPanel else null)
