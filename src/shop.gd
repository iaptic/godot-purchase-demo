# res://src/shop.gd — canonical 15-line quickstart from phase-3.md §4.
extends Node

func _ready():
	IapStore.approved.connect(_on_approved)
	IapStore.error.connect(_on_error)
	# The smoke harness (scripts/smoke-test.sh) points GOD_SMOKE_CATALOG at the
	# known-good sandbox catalog (iap_catalog.smoke.tres); the quickstart default
	# is pro_unlock (iap_catalog.tres).
	var smoke := OS.get_environment("GOD_SMOKE_CATALOG")
	IapStore.register(load(smoke) if smoke != "" else preload("res://iap_catalog.tres"))
	IapStore.initialize([])  # default_platform() picks APPLE_APPSTORE on macOS/iOS

func _on_buy_pressed():
	var product = IapStore.get_product("pro_unlock")
	if product:
		var offer = product.get_offer("")
		if offer:
			IapStore.order(offer)

func _on_approved(tx: IapTransaction) -> void:
	if tx.has_product("pro_unlock"):
		SaveGame.unlocked = true
		print("[shop] Pro unlocked!")
	tx.finish()

func _on_error(err: IapError) -> void:
	push_error("[iap] %d: %s" % [err.code, err.message])
