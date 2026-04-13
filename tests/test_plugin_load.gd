extends SceneTree

func _init():
    var ok := true

    # Check class exists
    if ClassDB.class_exists("GodotIapticPlugin"):
        print("[godot-purchase:test] GodotIapticPlugin class: FOUND")
    else:
        print("[godot-purchase:test] GodotIapticPlugin class: NOT FOUND")
        ok = false

    # Try instantiation
    if ok:
        var plugin = ClassDB.instantiate("GodotIapticPlugin")
        if plugin:
            print("[godot-purchase:test] Instantiation: OK")
            # Try a simple callable
            var hello = plugin.sayHello()
            print("[godot-purchase:test] sayHello(): " + str(hello))
            plugin.free()
        else:
            print("[godot-purchase:test] Instantiation: FAILED")
            ok = false

    if ok:
        print("[godot-purchase:test] PASS")
    else:
        print("[godot-purchase:test] FAIL")

    quit()
