@tool
extends RefCounted
## Chat performance benchmark: a 200-turn chat (2 MB, with screenshots) opened windowed vs
## drawn whole, saving, and frame times while scrolling. Needs a window:
##   node scripts/godot-test.mjs --windowed perf_bench.gd

func run(p: EditorPlugin) -> void:
	var tree := p.get_tree()
	for i in 60:
		await tree.process_frame
	var dock: Control = p.dock
	var history: Array = []
	var img := Marshalls.raw_to_base64(PackedByteArray().resize(200000) if false else _bytes(150000))
	for i in 200:
		history.append({"role": "user", "content": [{"type": "text", "text": "question %d about the player controller and the camera" % i}]})
		history.append({"role": "assistant", "provider": "anthropic", "content": [
			{"type": "text", "text": "Checking.\n\n| A | B |\n|---|---|\n| `x` | y |\n\n" + "Some **markdown** text with `code`.\n".repeat(8)},
			{"type": "tool_use", "id": "t%d" % i, "name": "read_file", "input": {"path": "res://player.gd"}}]})
		history.append({"role": "user", "content": [{"type": "tool_result", "tool_use_id": "t%d" % i, "content": "extends Node\n".repeat(40), "images": [{"data": img, "mime_type": "image/png"}] if i % 20 == 0 else []}]})
		history.append({"role": "assistant", "provider": "anthropic", "content": [{"type": "text", "text": "**Done.** Fixed it."}]})
	var path := "user://dradron/chats/perf_test.json"
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"id": "perf_test", "title": "Perf", "history": history}))
	f.close()
	print("PERF chat file KB=", FileAccess.get_file_as_bytes(path).size() / 1024)
	# Lazy open (current behaviour).
	var t := Time.get_ticks_usec()
	dock._load_chat_file(path)
	await tree.process_frame
	print("PERF lazy open ms=", (Time.get_ticks_usec() - t) / 1000, " children=", dock._messages.get_child_count())
	# Full render for comparison.
	dock._messages.clear_messages()
	dock._cards.clear()
	t = Time.get_ticks_usec()
	dock._render_history(dock.agent.history, 0)
	await tree.process_frame
	print("PERF full render ms=", (Time.get_ticks_usec() - t) / 1000, " children=", dock._messages.get_child_count())
	# Saving the whole chat (done after every agent step).
	t = Time.get_ticks_usec()
	dock._save_chat()
	print("PERF save ms=", (Time.get_ticks_usec() - t) / 1000)
	# Frame time while scrolling the full transcript.
	var frames := 0
	t = Time.get_ticks_usec()
	for k in 60:
		dock._scroll.scroll_vertical += 200
		await tree.process_frame
		frames += 1
	print("PERF scroll full avg frame ms=", (Time.get_ticks_usec() - t) / 1000.0 / frames)
	dock._load_chat_file(path)
	for k in 5:
		await tree.process_frame
	t = Time.get_ticks_usec()
	for k in 60:
		dock._scroll.scroll_vertical = maxi(dock._scroll.scroll_vertical - 50, 400)
		await tree.process_frame
	print("PERF scroll lazy avg frame ms=", (Time.get_ticks_usec() - t) / 1000.0 / 60)
	# Scroll all the way up through the windowed chat: frame times and drawn turns.
	await tree.create_timer(0.8).timeout
	var worst := 0.0
	var total := 0.0
	var n := 0
	var most := 0
	var last := Time.get_ticks_usec()
	var until := Time.get_ticks_msec() + 30000
	while dock._render_from > 0 and Time.get_ticks_msec() < until:
		dock._scroll.scroll_vertical = maxi(0, dock._scroll.scroll_vertical - 120)
		await tree.process_frame
		var now := Time.get_ticks_usec()
		var ms := (now - last) / 1000.0
		last = now
		worst = maxf(worst, ms)
		total += ms
		n += 1
		most = maxi(most, dock._turn_heads().size())
	print("PERF window scroll-up avg frame ms=", total / maxf(1, n), " worst ms=", worst, " frames=", n, " most turns drawn=", most, " reached top=", dock._render_from == 0)
	DirAccess.remove_absolute(path)
	tree.quit(0)

func _bytes(n: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(n)
	return b
