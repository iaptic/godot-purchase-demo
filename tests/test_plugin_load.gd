extends SceneTree

func _init():
	var ok := ClassDB.class_exists("IapStore")
	print("[godot-purchase:test] IapStore class: " + ("FOUND" if ok else "NOT FOUND"))
	print("[godot-purchase:test] " + ("PASS" if ok else "FAIL"))
	quit(0 if ok else 1)
