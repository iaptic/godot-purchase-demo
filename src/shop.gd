# res://src/shop.gd — canonical 15-line quickstart from phase-3.md §4.
# The buy handler keeps the quickstart's pro_unlock path first; the fallback and
# the ordering print exist so the smoke/manual device runs can drive a purchase
# (see the FOV-622 review F8 note there).
extends Node

var _catalog: IapCatalog

func _ready():
	IapStore.approved.connect(_on_approved)
	IapStore.error.connect(_on_error)
	# The smoke harness (scripts/smoke-test.sh) points GOD_SMOKE_CATALOG at the
	# known-good sandbox catalog (iap_catalog.smoke.tres); the quickstart default
	# is pro_unlock (iap_catalog.tres).
	var smoke := OS.get_environment("GOD_SMOKE_CATALOG")
	_catalog = load(smoke) if smoke != "" else preload("res://iap_catalog.tres")
	IapStore.register(_catalog)
	IapStore.initialize([])  # default_platform() picks APPLE_APPSTORE on macOS/iOS

func _on_buy_pressed():
	var product = IapStore.get_product("pro_unlock")
	# Harness affordance: the smoke catalog registers demo_weekly_basic /
	# monthly_with_intro / one_token, so pro_unlock is not loaded there and the
	# button would be a silent no-op — leaving a manual purchase test with
	# nothing to tap (FOV-622 review F8). Fall back to the first registered
	# product the store actually loaded.
	if product == null:
		for entry in _catalog.entries:
			var candidate = IapStore.get_product(entry.id)
			if candidate != null and candidate.get_offer("") != null:
				product = candidate
				break
	if product == null:
		push_error("[shop] buy pressed but no registered product is loaded yet")
		return
	var offer = product.get_offer("")
	if offer:
		print("[shop] ordering product=%s offer=%s" % [product.product_id, offer.offer_id])
		IapStore.order(offer)

func _on_approved(tx: IapTransaction) -> void:
	if tx.has_product("pro_unlock"):
		SaveGame.unlocked = true
		print("[shop] Pro unlocked!")
	tx.finish()

func _on_error(err: IapError) -> void:
	push_error("[iap] %d: %s" % [err.code, err.message])
