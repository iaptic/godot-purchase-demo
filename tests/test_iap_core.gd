# tests/test_iap_core.gd — headless smoke tests for phase-4 milestones.

extends SceneTree

var failures: Array[String] = []

func _init():
    print("[godot-purchase:test] phase-4 core flow smoke tests")
    _test_autoload_boots()
    _test_m1_class_loaded()
    _test_m2_enums_visible()
    _test_m2_iaperror_instantiable()
    _test_m3_runtime_types()
    _test_m4_register_dict()
    _test_m4_register_array()
    _test_m4_register_duplicate_emits_error()
    _test_m5_initialize_test_platform_not_implemented()
    _test_m5_initialize_idempotent()
    _test_m5_signals_exist()
    _test_m6_order_before_init()
    _test_m6_order_null_offer()
    _test_m6_get_product_empty()
    _test_m7_order_invalid_product()
    _test_m7_error_to_string_format()
    _test_fov1269_has_product()
    _test_fov1269_verify_fails_loudly()
    _test_fov1269_offer_order_unattached()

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

func _test_autoload_boots() -> void:
    # Regression for the IapStore native/autoload name-collision (FOV-469).
    # Native class is _IapStore; the autoload shim iap_store.gd extends it and is
    # registered as `IapStore`. Verifies the script path (load+new) AND the real boot
    # path (the autoload singleton + its inherited enum scope), per reviewer requirement.
    var script = load("res://addons/godot-purchase/iap_store.gd")
    _expect(script != null, "AUTOLOAD: iap_store.gd failed to load (native/autoload name collision?)")
    if script:
        var inst = script.new()
        _expect(inst != null, "AUTOLOAD: iap_store.gd failed to instantiate")
        if inst:
            inst.free()
    # The user-facing enum form must resolve through the autoload singleton — the real
    # boot path a game uses (not ClassDB). Parse-canary: if the collision returns this
    # line fails to resolve and the suite errors out instead of false-passing.
    _expect(IapStore.Platform.APPLE_APPSTORE == 0, "AUTOLOAD: IapStore.Platform.APPLE_APPSTORE must resolve via the singleton")

func _test_m1_class_loaded() -> void:
    _expect(ClassDB.class_exists("_IapStore"), "M1: _IapStore native class missing")

func _test_m2_enums_visible() -> void:
    # SwiftGodot binds nested enums both ways: as flat integer constants AND as a scoped
    # namespace. Assert both — the scoped form (IapStore.Platform.X) is the documented
    # user contract (phase-3 spec §3.2) and must resolve through the autoload singleton.
    _expect(ClassDB.class_has_integer_constant("_IapStore", "APPLE_APPSTORE"), "M2: _IapStore.APPLE_APPSTORE flat constant missing")
    _expect(ClassDB.class_get_integer_constant("_IapStore", "APPLE_APPSTORE") == 0, "M2: APPLE_APPSTORE should == 0")
    if ClassDB.class_has_integer_constant("_IapStore", "PAYMENT_CANCELLED"):
        _expect(ClassDB.class_get_integer_constant("_IapStore", "PAYMENT_CANCELLED") == 6777006, "M2: PAYMENT_CANCELLED has wrong value")
    # Scoped form via the autoload singleton (the spec API), not just the flat constant:
    _expect(IapStore.Platform.APPLE_APPSTORE == 0, "M2: scoped IapStore.Platform.APPLE_APPSTORE must resolve via the autoload")
    _expect(IapStore.ErrorCode.PAYMENT_CANCELLED == 6777006, "M2: scoped IapStore.ErrorCode.PAYMENT_CANCELLED must resolve via the autoload")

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

func _test_m4_register_dict() -> void:
    var iap = ClassDB.instantiate("_IapStore")
    if iap == null:
        failures.append("M4: _IapStore instantiate failed")
        return
    # Use array for ref-capture in lambda (GDScript captures by value for plain vars)
    var errors: Array = []
    iap.error.connect(func(e): errors.append(e))
    iap.register({"id": "pro", "type": 1, "platform": 0})  # NON_CONSUMABLE, APPLE_APPSTORE
    _expect(errors.is_empty(), "M4: single-dict register triggered error (got " + str(errors.size()) + ")")
    iap.free()

func _test_m4_register_array() -> void:
    var iap = ClassDB.instantiate("_IapStore")
    if iap == null: return
    var errors: Array = []
    iap.error.connect(func(e): errors.append(e))
    iap.register([
        {"id": "a", "type": 0, "platform": 0},
        {"id": "b", "type": 0, "platform": 0},
    ])
    _expect(errors.is_empty(), "M4: array register triggered error (got " + str(errors.size()) + ")")
    iap.free()

func _test_m4_register_duplicate_emits_error() -> void:
    var iap = ClassDB.instantiate("_IapStore")
    if iap == null: return
    var errors: Array = []
    iap.error.connect(func(e): errors.append(e))
    iap.register({"id": "x", "type": 1, "platform": 0})
    iap.register({"id": "x", "type": 1, "platform": 0})  # duplicate!
    _expect(errors.size() == 1, "M4: duplicate should emit 1 error, got " + str(errors.size()))
    iap.free()

func _test_m5_initialize_test_platform_not_implemented() -> void:
    var iap = ClassDB.instantiate("_IapStore")
    if iap == null: return
    var got_setup_error := [false]
    iap.error.connect(func(e):
        if e and e.code == 6777001:  # SETUP
            got_setup_error[0] = true
    )
    iap.initialize([4])  # 4 = TEST platform
    _expect(got_setup_error[0], "M5: TEST platform should report SETUP error")
    iap.free()

func _test_m5_initialize_idempotent() -> void:
    var iap = ClassDB.instantiate("_IapStore")
    if iap == null: return
    var error_count := [0]
    iap.error.connect(func(_e): error_count[0] += 1)
    iap.initialize([4])  # TEST
    var first_count: int = error_count[0]
    iap.initialize([4])  # second call: no-op
    _expect(error_count[0] == first_count, "M5: second initialize should be no-op")
    iap.free()

func _test_m5_signals_exist() -> void:
    var iap = ClassDB.instantiate("_IapStore")
    if iap == null: return
    _expect(iap.has_signal("store_ready"), "M5: store_ready signal missing")
    _expect(iap.has_signal("receipts_ready"), "M5: receipts_ready signal missing")
    _expect(iap.has_signal("product_updated"), "M5: product_updated signal missing")
    _expect(iap.has_signal("initiated"), "M5: initiated signal missing")
    _expect(iap.has_signal("pending"), "M5: pending signal missing")
    _expect(iap.has_signal("approved"), "M5: approved signal missing")
    _expect(iap.has_signal("finished"), "M5: finished signal missing")
    iap.free()

func _test_m6_order_before_init() -> void:
    var iap = ClassDB.instantiate("_IapStore")
    if iap == null: return
    var got_error := [false]
    iap.error.connect(func(e):
        if e and e.code == 6777008:  # PAYMENT_NOT_ALLOWED
            got_error[0] = true
    )
    var offer = ClassDB.instantiate("IapOffer")
    offer.product_id = "pro_unlock"
    offer.platform = 0  # APPLE_APPSTORE
    var ret = iap.order(offer)
    _expect(ret != null, "M6: order before init should return error")
    _expect(got_error[0], "M6: order before init should emit PAYMENT_NOT_ALLOWED")
    iap.free()

func _test_m6_order_null_offer() -> void:
    var iap = ClassDB.instantiate("_IapStore")
    if iap == null: return
    var got_error := [false]
    iap.error.connect(func(e):
        if e and e.code == 6777008:  # PAYMENT_NOT_ALLOWED
            got_error[0] = true
    )
    var ret = iap.order(null)
    _expect(ret != null, "M6: order(null) should return error")
    _expect(got_error[0], "M6: order(null) should emit PAYMENT_NOT_ALLOWED")
    iap.free()

func _test_m6_get_product_empty() -> void:
    var iap = ClassDB.instantiate("_IapStore")
    if iap == null: return
    # Before init, get_product should return null (no adapters loaded).
    var p = iap.get_product("pro_unlock", -1)
    _expect(p == null, "M6: get_product before init should return null")
    iap.free()

func _test_m7_order_invalid_product() -> void:
    var iap = ClassDB.instantiate("_IapStore")
    if iap == null: return
    # Initialize with TEST platform — emits SETUP error (expected, ignore)
    iap.initialize([4])

    var got_payment_error := [false]
    iap.error.connect(func(e):
        if e and e.code == 6777008:  # PAYMENT_NOT_ALLOWED
            got_payment_error[0] = true
    )

    # Order on TEST platform — no adapter registered for TEST, so PAYMENT_NOT_ALLOWED
    var offer = ClassDB.instantiate("IapOffer")
    offer.product_id = "nonexistent"
    offer.platform = 4  # TEST — no adapter is ever created for this
    var ret = iap.order(offer)
    _expect(ret != null, "M7: order on unregistered platform should return error")
    _expect(got_payment_error[0], "M7: should emit PAYMENT_NOT_ALLOWED for unregistered platform")
    iap.free()

func _test_m7_error_to_string_format() -> void:
    var err = ClassDB.instantiate("IapError")
    if err == null: return
    err.code = 6777006  # PAYMENT_CANCELLED
    err.message = "User cancelled"
    err.platform = 0  # APPLE_APPSTORE
    err.product_id = "pro_unlock"
    var s: String = str(err._to_string())
    _expect(s.contains("godot-purchase:error"), "M7: error string should contain 'godot-purchase:error'")
    _expect(s.contains("6777006"), "M7: error string should contain error code")
    _expect(s.contains("APPLE_APPSTORE"), "M7: error string should contain platform name")
    _expect(s.contains("pro_unlock"), "M7: error string should contain product_id")

# FOV-1269: has_product() looks up the transaction's products array.
func _test_fov1269_has_product() -> void:
    var tx = ClassDB.instantiate("IapTransaction")
    if tx == null: return
    _expect(not tx.has_product("pro_unlock"), "FOV-1269: has_product on empty products should be false")
    tx.products = ["coins_100", "pro_unlock"]
    _expect(tx.has_product("pro_unlock"), "FOV-1269: has_product should find a listed product")
    _expect(not tx.has_product("other"), "FOV-1269: has_product should be false for an unlisted product")

# FOV-1269: verify() is not implemented — it must return a SETUP error, not silently succeed.
# (Each call also push_error()s; that log line is expected in the test output.)
func _test_fov1269_verify_fails_loudly() -> void:
    for c in ["IapTransaction", "IapReceipt"]:
        var obj = ClassDB.instantiate(c)
        if obj == null: continue
        var ret = obj.verify()
        _expect(ret != null and ret.code == 6777001, "FOV-1269: " + c + ".verify() should return a SETUP error")

# FOV-1269: an offer not built by an IapStore adapter cannot order — SETUP error, not nil.
# (The call also push_error()s; that log line is expected in the test output.)
func _test_fov1269_offer_order_unattached() -> void:
    var offer = ClassDB.instantiate("IapOffer")
    if offer == null: return
    offer.product_id = "pro_unlock"
    offer.platform = 0  # APPLE_APPSTORE
    var ret = offer.order({})
    _expect(ret != null and ret.code == 6777001, "FOV-1269: unattached offer.order() should return a SETUP error")
    _expect(ret != null and ret.product_id == "pro_unlock", "FOV-1269: offer.order() error should carry the product id")
