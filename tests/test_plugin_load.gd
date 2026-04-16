extends SceneTree

func _init():
    var ok := true

    # Class exists?
    if ClassDB.class_exists("IapStore"):
        print("[godot-purchase:test] IapStore class: FOUND")
    else:
        print("[godot-purchase:test] IapStore class: NOT FOUND")
        ok = false

    # Instantiable?
    if ok:
        var iap = ClassDB.instantiate("IapStore")
        if iap:
            print("[godot-purchase:test] Instantiation: OK")
            var marker = iap._phase4_skeleton_marker()
            print("[godot-purchase:test] Skeleton marker: " + str(marker))
            if marker != "iap_store_alive":
                print("[godot-purchase:test] Marker mismatch!")
                ok = false
            iap.free()
        else:
            print("[godot-purchase:test] Instantiation: FAILED")
            ok = false

    print("[godot-purchase:test] " + ("PASS" if ok else "FAIL"))
    quit(0 if ok else 1)
