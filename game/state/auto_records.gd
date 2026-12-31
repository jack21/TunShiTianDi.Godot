## 自动存档的文件层。每种设备只写自己的一格，别台的那几格只从云端取来读，所以不会互相覆盖。
## 不经过三个档位的事务日志：日志每次写入都永久留一份副本，旧版也不认得多出来的档位。
class_name AutoRecords
extends RefCounted

## 换成更早的进度时，原本那份至少玩了这么久才另外保留。
const KEEP_SECONDS := 600.0
const REWIND_SECONDS := 60.0
const LABELS := {"tv": "电视", "phone": "手机", "mac": "Mac"}

static var _pattern := RegEx.create_from_string("^auto-([a-z]+)(-old)?\\.json$")


class Entry extends RefCounted:
	var name := ""
	var label := ""
	var info: RecordRules.RecordSlotInfo


var directory: String
var device: String


func _init(folder: String, kind := device_kind()) -> void:
	directory = folder
	device = kind


static func device_kind() -> String:
	match OS.get_name():
		"Android":
			return "phone" if GameDisplay.touch_enabled else "tv"
		"macOS":
			return "mac"
	return "pc"


static func is_name(name: String) -> bool:
	return _pattern.search(name) != null


static func label_of(name: String) -> String:
	var found := _pattern.search(name)
	return LABELS.get(found.get_string(1), "其他") + ("自动" if found.get_string(2).is_empty() else "备份")


func current_name() -> String:
	return "auto-%s.json" % device


func previous_name() -> String:
	return "auto-%s-old.json" % device


func own_names() -> Array[String]:
	return [current_name(), previous_name()]


func path_of(name: String) -> String:
	return directory.path_join(name)


func read_bytes(name: String) -> PackedByteArray:
	var path := path_of(name)
	return FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else PackedByteArray()


## 新的在前。突然断电写坏时改读上一份。
func entries() -> Array[Entry]:
	var result: Array[Entry] = []
	if not DirAccess.dir_exists_absolute(directory):
		return result
	for name in DirAccess.get_files_at(directory):
		if not is_name(name):
			continue
		var state = SaveStore.decode(read_bytes(name))
		if state == null:
			state = SaveStore.decode(read_bytes(name + ".backup"))
		if state == null:
			push_warning("The automatic record cannot be read: " + name)
			continue
		var entry := Entry.new()
		entry.name = name
		entry.label = label_of(name)
		entry.info = RecordRules.RecordSlotInfo.new()
		entry.info.kind = RecordRules.RecordSlotKind.STARTED
		entry.info.state = state
		entry.info.saved_at = state.saved_at_unix
		result.append(entry)
	result.sort_custom(func(a: Entry, b: Entry) -> bool: return a.info.saved_at > b.info.saved_at)
	return result


## 这段旅程上次手动存在哪一档，存档时光标停在那里。
func slot_of(name: String) -> int:
	return int(_fields(read_bytes(name)).get("recordSlot", 0))


## 写这台的自动存档。只处理字典和文件，不碰游戏对象，可以在工作线程执行。
func write(data: Dictionary) -> bool:
	var bytes := JSON.stringify(data, "    ").to_utf8_buffer()
	var path := path_of(current_name())
	var before := read_bytes(current_name())
	if not before.is_empty():
		var played := float(_fields(before).get("playSeconds", 0.0))
		# 新游戏或读回旧档后，原本走得较远的那份移到备份，不能直接盖掉。
		if played >= KEEP_SECONDS and played - float(data["playSeconds"]) >= REWIND_SECONDS \
				and not store(previous_name(), before):
			return false
		DirAccess.copy_absolute(path, path + ".backup")
	return store(current_name(), bytes)


## 先写临时文件并回读比对，再一次换掉正式文件。
func store(name: String, bytes: PackedByteArray) -> bool:
	var temporary := path_of(name) + ".writing"
	return SaveFiles.ensure_directory(directory) and SaveFiles.write_bytes(temporary, bytes) \
			and FileAccess.get_file_as_bytes(temporary) == bytes and SaveFiles.replace(temporary, path_of(name))


static func _fields(bytes: PackedByteArray) -> Dictionary:
	var parsed: Variant = JSON.parse_string(bytes.get_string_from_utf8()) if not bytes.is_empty() else null
	return parsed if parsed is Dictionary else {}
