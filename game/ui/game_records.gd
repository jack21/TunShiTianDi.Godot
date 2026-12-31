class_name GameRecords
extends RefCounted
## 标题、城市记录官和行军菜单使用相同的选档与确认逻辑。

const Kind := RecordRules.RecordSlotKind
const Action := RecordRules.RecordAction
const TITLE_CARD := preload("res://assets/resources/Opening/title_card.png")
static var _logo: AtlasTexture


static func record_directory(app) -> RecordStore:
	if app.record_store == null or app.record_backing != app.saves:
		app.record_backing = app.saves
		app.record_store = RecordStore.new(app.saves)
	return app.record_store


static func enter_original_records(app) -> void:
	cancel_records(app)
	app.records_active = true
	app.dialogue = null
	app.menu = null
	if _recover(app, app.restart_title):
		show_original_records_main(app)


static func cancel_records(app) -> void:
	app.records_generation += 1
	app.record_officer_generation += 1
	app.record_officer_retained_menu = null
	app.clear_record_officer_caller()
	if app.menu is RecordPanel:
		app.menu = null
	app.records_active = false


static func _recover(app, back: Callable) -> bool:
	var recovery: Array = record_directory(app).try_recover()
	if not recovery[0]:
		record_storage_error(app, recovery[1], back)
	return recovery[0]


static func _present(app, panel: RecordPanel) -> void:
	# 对话、转场或取消后，旧菜单即使仍被输入队列引用，也不能再写入。
	var owner := panel.get_instance_id()
	var guard := func(action: Callable) -> Callable:
		return func() -> void:
			if app.mode == ScreenMode.MENU and app.menu != null and app.menu.get_instance_id() == owner:
				action.call()
	for entry in panel.entries:
		entry.selected = guard.call(entry.selected)
	panel.back = guard.call(panel.back)
	app.menu = panel
	app.mode = ScreenMode.MENU


static func show_original_records_main(app, selected: int = 0) -> void:
	var listing := record_directory(app).list_slots()
	var actions := RecordRules.main_actions(listing.valid_mask, listing.occupied_mask)
	var free := listing.free_slots()
	var panel := RecordPanel.new("", app.restart_title)
	for action in actions:
		match action:
			Action.CREATE:
				panel.entries.append(MenuEntry.new("新的游戏", func() -> void:
					app.active_slot = 1 if free.is_empty() else free[0]
					start_original_record_new_game(app)))
			Action.START:
				panel.entries.append(MenuEntry.new("读取存档", func(): show_load(app)))
			Action.COPY:
				panel.entries.append(MenuEntry.new("复制存档", func(): _copy_source(app)))
			Action.DELETE:
				panel.entries.append(MenuEntry.new("删除存档", func(): _delete(app)))
	panel.selection = clampi(selected, 0, panel.entries.size() - 1)
	_present(app, panel)


## 标题上方沿用工程的标志，读档时把整个画面留给队伍和资源。
static func draw_original_records(app, target) -> void:
	if not app.menu is RecordPanel or not app.menu.slots.is_empty():
		return
	if _logo == null:
		_logo = AtlasTexture.new()
		_logo.atlas = TITLE_CARD
		_logo.region = Rect2(8, 8, 240, 88)
	target.blit_ui_sprite(_logo, 0, Rect2i(8, 8, 240, 88), Color.WHITE)


static func _slots(app, heading: String, preferred: int, choose: Callable, back: Callable,
		listing: RecordStore.SlotList = null, autos: Array[AutoRecords.Entry] = []) -> void:
	var panel := RecordPanel.new(heading, back)
	if listing == null:
		listing = record_directory(app).list_slots()
	var latest := -1
	var rows := listing.slots.duplicate()
	var labels := rows.map(func(info): return "存档 %d" % info.slot)
	for entry in autos:
		entry.info.slot = rows.size() + 1
		rows.append(entry.info)
		labels.append(entry.label)
	for info in rows:
		var slot: int = info.slot
		panel.slots.append(RecordPanel.snapshot(app.database, info, labels[slot - 1]))
		if preferred <= 0 and info.can_start and info.saved_at > latest:
			latest = info.saved_at
			panel.selection = slot - 1
		var pick := func() -> void:
			if info.kind == Kind.UNREADABLE:
				record_storage_error(app, info.error, func(): _slots(app, heading, slot, choose, back))
			else:
				choose.call(slot, info.kind)
		panel.entries.append(MenuEntry.new(labels[slot - 1], pick))
	if preferred >= 1 and preferred <= rows.size():
		panel.selection = preferred - 1
	_present(app, panel)


static func _dialog(app, message: String, back: Callable, action: String = "", accept: Callable = Callable()) -> void:
	var previous = app.menu
	var panel := RecordPanel.new("", back)
	if previous is RecordPanel:
		panel.title = previous.title
		panel.slots = previous.slots
		panel.focus_slot = previous.focus_slot if previous.focus_slot > 0 else previous.selection + 1
	panel.question = _question(message)
	if accept.is_valid():
		panel.entries.append(MenuEntry.new(action, accept))
		panel.entries.append(MenuEntry.new("取消", back))
		panel.selection = 1
	else:
		panel.entries.append(MenuEntry.new("确定", back))
	_present(app, panel)


static func record_storage_error(app, error, back: Callable) -> void:
	var message := str(error) if error != null and str(error) != "" else "无法读取存档，原文件已保留。"
	_dialog(app, message, back)


static func show_load(app, preferred: int = 0) -> void:
	var from_title: bool = app.records_active
	var back := func(): show_original_records_main(app, 1)
	if not from_title:
		back = GameMenus.show_commands.bind(app, GameMenus.FieldCommand.LOAD)
		if not _recover(app, back):
			return
	# 从菜单进来时先取回另一台的进度。选档途中返回列表不必重来。
	if preferred <= 0 and _cloud(app) != null:
		_sync_before_load(app, func(): _load_slots(app, 0, back), back)
	else:
		_load_slots(app, preferred, back)


static func _load_slots(app, preferred: int, back: Callable) -> void:
	var from_title: bool = app.records_active
	var autos: Array[AutoRecords.Entry] = []
	if _auto(app) != null:
		autos = _auto(app).entries()
	var choose := func(slot: int, kind: int) -> void:
		if slot > RecordRules.UI_SLOT_COUNT:
			var entry := autos[slot - RecordRules.UI_SLOT_COUNT - 1]
			var resume := func(): GameMenus.load_auto_record(app, entry)
			if from_title:
				resume.call()
			else:
				_dialog(app, "读取%s存档？\n未保存的进度将丢失。" % entry.label,
						func(): show_load(app, slot), "读取", resume)
		elif not from_title:
			# 行军中只允许恢复已有进度，旧版空白记录不能触发新游戏。
			if kind != Kind.STARTED:
				return
			_dialog(app, "读取存档 %d？\n未保存的进度将丢失。" % slot,
					func(): show_load(app, slot), "读取", func(): app.load_record(slot))
		elif kind == Kind.STARTED:
			app.load_record(slot)
		elif kind == Kind.ESTABLISHED_UNSTARTED:
			# 旧版可以先建空白记录，继续此类存档仍然进入开场。
			app.active_slot = slot
			start_original_record_new_game(app)
	_slots(app, "读取存档", preferred, choose, back, null, autos)


## 测试和试玩会换掉存档目录，这时不能碰云端。
static func _cloud(app) -> CloudSaves:
	return app.cloud if app.cloud != null and app.cloud.records == record_directory(app) else null


static func _auto(app) -> AutoSave:
	return app.auto_save if app.auto_save != null and app.auto_save.is_active() else null


static func _push_changes(app) -> void:
	if _cloud(app) != null:
		_cloud(app).sync(false)


static func _is_showing(app, panel) -> bool:
	return app.mode == ScreenMode.MENU and app.menu == panel


static func _question(message: String) -> String:
	return "\n".join(FieldTextLayout.wrap_chinese(message, 18))


## 等待时可以跳过。连不上云端就用本机的进度，不挡住游戏。
static func _sync_before_load(app, next: Callable, back: Callable) -> void:
	_dialog(app, "正在同步云端进度…", back, "跳过", next)
	var panel: RecordPanel = app.menu
	panel.selection = 0
	var status: CloudSaves.Status = await _cloud(app).sync(true)
	if not _is_showing(app, panel):
		return
	match status:
		CloudSaves.Status.OFFLINE:
			_dialog(app, "暂时连不上云端，\n先显示本机的进度。", next)
		CloudSaves.Status.DENIED:
			_dialog(app, "云端授权无效，需要重新设置。\n先显示本机的进度。", next)
		_:
			_choose_version(app, next)


## 两边都有新进度时逐档询问，按返回就留到下次再决定。
static func _choose_version(app, next: Callable) -> void:
	var cloud := _cloud(app)
	if cloud == null or cloud.conflicts.is_empty():
		next.call()
		return
	var slot: int = cloud.conflicts.keys().min()
	var info := record_directory(app).get_slot(slot)
	var other = cloud.conflicts[slot].state
	var describe := func(state, stamp: int) -> String:
		return "%s 等级 %d" % [RecordPanel.local_date(stamp).right(11), state.level]
	var pick := func(use_cloud: bool) -> void:
		_dialog(app, "正在备份另一份进度…", next)
		var panel = app.menu
		var done: bool = await cloud.resolve(slot, use_cloud)
		if not _is_showing(app, panel):
			return
		if done:
			_choose_version(app, next)
		else:
			_dialog(app, "没有完成，两份进度都还在。\n下次读取存档时再选。", next)
	var message := "存档 %d 两边都有新进度\n本机：%s\n云端：%s" % [slot, describe.call(info.state, info.saved_at),
			describe.call(other, other.saved_at_unix)]
	_dialog(app, message, next, "用本机的", pick.bind(false))
	var panel: RecordPanel = app.menu
	panel.question = message # 日期多为半角字符，每行都放得下，不必再折行。
	panel.entries[1] = MenuEntry.new("用云端的", func() -> void:
		if _is_showing(app, panel):
			pick.call(true))
	panel.selection = 1 if other.saved_at_unix > info.saved_at else 0


## 成功提示停留时显示上传结果，玩家看到后再换到另一台。
static func _upload(app, message: String, slot: int) -> void:
	var cloud := _cloud(app)
	if cloud == null:
		return
	cloud.imported.erase(slot)
	var panel: RecordPanel = app.menu
	panel.question = _question(message + "\n正在上传云端…")
	var status: CloudSaves.Status = await cloud.sync(false)
	var note := "已同步到云端。"
	if cloud.conflicts.has(slot):
		note = "云端另有新进度，\n下次读取存档时选择。"
	elif status == CloudSaves.Status.OFFLINE:
		note = "暂时连不上云端，稍后自动上传。"
	elif status == CloudSaves.Status.DENIED:
		note = "云端授权无效，没有上传。"
	panel.question = _question(message + "\n" + note)


static func open_save(app, back: Callable, completed: Callable) -> void:
	if _recover(app, back):
		_save_slots(app, app.active_slot, back, completed)


## 通关后只在玩家选定的档位写入。优先停在空槽，覆盖仍需确认。
static func open_clear_save(app) -> void:
	var retry := func() -> void: open_clear_save(app)
	var back := func() -> void:
		_dialog(app, "放弃保存通关记录，返回标题？", retry, "返回标题", app.restart_title)
	if not _recover(app, back):
		return
	var listing := record_directory(app).list_slots()
	var free := listing.free_slots()
	var preferred: int = app.active_slot if free.is_empty() else free[0]
	_save_slots(app, preferred, back, app.restart_title, true, listing)


static func _save_slots(app, preferred: int, back: Callable, completed: Callable,
		cleared := false, listing: RecordStore.SlotList = null) -> void:
	var choose := func(slot: int, kind: int) -> void:
		var retry := func(): _save_slots(app, slot, back, completed, cleared)
		var save := func() -> void:
			var result: Array = record_directory(app).try_save(app.state, slot, kind == Kind.STARTED)
			if not result[0]:
				record_storage_error(app, result[1], retry)
				return
			app.active_slot = slot
			if _auto(app) != null:
				_auto(app).mark_saved()
			app.audio_player.effect(SoundRules.effect(SoundRules.SoundCue.RECORD_SAVED))
			# 成功提示下方立即显示刚写入的快照，不能继续显示被覆盖的队伍。
			app.menu.slots[slot - 1] = RecordPanel.snapshot(app.database, record_directory(app).get_slot(slot))
			var message := "已保存到存档 %d。" % slot
			if cleared:
				message = "通关记录已保存至存档 %d。\n读档后，去洛阳东北角找林克斯。" % slot
			_dialog(app, message, completed)
			_upload(app, message, slot)
		if kind == Kind.STARTED:
			var cloud := _cloud(app)
			var question := "是否覆盖存档 %d？" % slot
			if cloud != null and cloud.imported.has(slot):
				question = "存档 %d 是另一边的新进度，\n还没读取过。是否覆盖？" % slot
			_dialog(app, question, retry, "覆盖", save)
		else:
			save.call()
	_slots(app, "保存通关记录" if cleared else "保存进度", preferred, choose, back, listing)


static func _delete(app, preferred: int = 0) -> void:
	var choose := func(slot: int, kind: int) -> void:
		if kind == Kind.EMPTY:
			return
		var retry := func(): _delete(app, slot)
		var remove := func() -> void:
			var result: Array = record_directory(app).try_delete_confirmed(slot)
			if result[0]:
				_push_changes(app)
				show_original_records_main(app)
			else:
				record_storage_error(app, result[1], retry)
		_dialog(app, "是否删除存档 %d？" % slot, retry, "删除", remove)
	_slots(app, "删除存档", preferred, choose, func(): show_original_records_main(app, 3))


static func _copy_source(app, preferred: int = 0) -> void:
	var choose := func(slot: int, kind: int) -> void:
		if kind != Kind.EMPTY:
			_copy_target(app, slot)
	_slots(app, "复制存档", preferred, choose, func(): show_original_records_main(app, 2))


static func _copy_target(app, source: int) -> void:
	var back := func(): _copy_source(app, source)
	var listing := record_directory(app).list_slots()
	var free := listing.free_slots()
	if free.is_empty():
		record_storage_error(app, "没有空位。", back)
		return
	var choose := func(slot: int, kind: int) -> void:
		if kind != Kind.EMPTY:
			return
		var result: Array = record_directory(app).try_copy(source, slot)
		if result[0]:
			app.audio_player.effect(SoundRules.effect(SoundRules.SoundCue.RECORD_SAVED))
			_push_changes(app)
			show_original_records_main(app)
		else:
			record_storage_error(app, result[1], back)
	_slots(app, "复制到空位", free[0], choose, back, listing)


static func apply_original_record_paragraph_indent(app, id: int, text) -> String:
	if id != 0x071 and id != 0x072:
		return text
	var source: String = "" if text == null else String(text)
	var lines: PackedStringArray = source.replace("\r", "").split("\n")
	for i in range(1, lines.size()):
		if (id == 0x072 or i == 1) and lines[i].length() != 0 and not lines[i].begins_with(" "):
			lines[i] = " " + lines[i]
	return "\n".join(lines)


static func start_original_record_new_game(app) -> void:
	# 8B8D->9587 is three source ticks ofC439 black, with noC522.
	var generation: int = app.records_generation
	app.transition_music_held = false
	var stage := GameTransitions.VisualStage.new()
	stage.frames = 3
	stage.black = true
	app.begin_visual_transition([stage], func() -> void:
		if generation == app.records_generation and app.records_active:
			app.begin_new_game()
	)


static func start_original_record_resume_transition(app) -> void:
	# One native synchronous preparation tick is explicitly not the
	# original map-dependent22/26 PPU upload. The verifiedC51A tail
	# is four palette stages of three ticks, without anyC522 fadeout.
	var generation: int = app.records_generation
	app.transition_music_held = false
	var first := GameTransitions.VisualStage.new()
	first.frames = 1
	first.black = true
	first.enter = func() -> void: app.capture_transition_destination(ScreenMode.WORLD)
	var stages: Array = [first]
	app.add_screen_fade(stages, false, true, 3)
	app.begin_visual_transition(stages, func() -> void:
		if generation == app.records_generation:
			app.return_to_world()
	)


static func apply_original_record_resume_location(app) -> void:
	# Title8BA4->9FAB reconstructs the court's two return records.
	# This projects location only, never the defeat heal/gold/SP path.
	var destination = BattleOpeningRules.DefeatDestination.resolve(
			CampaignRuntime.current_court(app.state),
			app.state.flag(CampaignContracts.CampaignFlags.story_bit(0)))
	app.state.returns.clear()
	var world := GameState.WorldReturn.new()
	world.place = 0
	world.x = destination.world_x
	world.y = destination.world_y
	world.direction = 2
	app.state.returns.append(world)
	var town := GameState.WorldReturn.new()
	town.place = destination.town_place
	town.x = destination.town_x
	town.y = destination.town_y
	town.direction = 2
	app.state.returns.append(town)
	app.state.place = destination.place
	app.state.x = destination.x
	app.state.y = destination.y
	# Cold resume9FAB sets source87=0; facing is not part of the SRAM payload.
	app.state.direction = 0
	app.party_trail.reset(app.state, true)


static func validation_original_records_active(app) -> bool:
	return app.records_active
