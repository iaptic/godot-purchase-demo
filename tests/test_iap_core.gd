# tests/test_iap_core.gd — headless smoke tests for phase-4 milestones.

extends SceneTree

var failures: Array[String] = []

func _init():
    print("[godot-purchase:test] phase-4 core flow smoke tests")
    _test_m1_class_loaded()
    _test_m2_enums_visible()
    _test_m2_iaperror_instantiable()
    _test_m3_runtime_types()

    if failures.is_empty():
        print("[godot-purchase:test] PASS (all milestones)")
        quit(0)
    else:
        for f in failures:
            print("[godot-purchase:test] FAIL: " + f)
        quit(1)

func _expect(condition: bool, label: String) -> void:
    if not condition:
        failures.append(label)

func _test_m1_class_loaded() -> void:
    _expect(ClassDB.class_exists("IapStore"), "M1: IapStore class missing")

func _test_m2_enums_visible() -> void:
    # SwiftGodot exposes nested enums as integer constants on the class.
    # The exact naming pattern may vary — check with ClassDB.class_has_integer_constant.
    # Try both "APPLE_APPSTORE" and "Platform_APPLE_APPSTORE" patterns.
    var has_enum := ClassDB.class_has_integer_constant("IapStore", "APPLE_APPSTORE") or \
                    ClassDB.class_has_integer_constant("IapStore", "Platform.APPLE_APPSTORE") or \
                    ClassDB.class_has_integer_constant("IapStore", "Platform_APPLE_APPSTORE")
    _expect(has_enum, "M2: IapStore.Platform.APPLE_APPSTORE constant not found (tried 3 naming patterns)")

    # Document the naming pattern: SwiftGodot registers enum cases as flat constants
    # on the class (no prefix). e.g. IapStore.APPLE_APPSTORE, not IapStore.Platform_APPLE_APPSTORE.
    # Note: enum case names must be unique across all enums on a class to avoid collisions.

    # If we found it, also verify the ErrorCode value.
    if ClassDB.class_has_integer_constant("IapStore", "PAYMENT_CANCELLED"):
        _expect(
            ClassDB.class_get_integer_constant("IapStore", "PAYMENT_CANCELLED") == 6777006,
            "M2: PAYMENT_CANCELLED has wrong value"
        )
    elif ClassDB.class_has_integer_constant("IapStore", "ErrorCode_PAYMENT_CANCELLED"):
        _expect(
            ClassDB.class_get_integer_constant("IapStore", "ErrorCode_PAYMENT_CANCELLED") == 6777006,
            "M2: ErrorCode_PAYMENT_CANCELLED has wrong value"
        )

func _test_m2_iaperror_instantiable() -> void:
    _expect(ClassDB.class_exists("IapError"), "M2: IapError class missing")
    if not ClassDB.class_exists("IapError"):
        return
    var err = ClassDB.instantiate("IapError")
    _expect(err != null, "M2: IapError instantiation failed")
    if err:
        err.code = 6777006
        err.message = "Test cancellation"
        _expect(err.code == 6777006, "M2: IapError.code roundtrip")
        _expect(err.message == "Test cancellation", "M2: IapError.message roundtrip")
        # RefCounted objects are reference-counted, do not call free() on them.

func _test_m3_runtime_types() -> void:
    var classes := [
        "IapPricingPhase", "IapStorefront", "IapOffer",
        "IapProduct", "IapTransaction", "IapReceipt",
    ]
    for c in classes:
        _expect(ClassDB.class_exists(c), "M3: " + c + " class missing")
        if ClassDB.class_exists(c):
            var inst = ClassDB.instantiate(c)
            _expect(inst != null, "M3: " + c + " instantiation failed")
            # RefCounted auto-frees; Resource too. No .free() calls.
