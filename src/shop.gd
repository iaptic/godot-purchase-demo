# res://src/shop.gd — canonical 15-line quickstart from phase-3.md §4.
# _ready() carries the smoke-harness wiring; _on_buy_pressed() keeps the
# quickstart path first and adds a harness-only fallback, active solely when the
# harness injects GOD_SMOKE_CATALOG, so the snippet users copy stays canonical.
#
# Note: `get_product` is always called with an explicit platform. The autoload is
# statically typed, so GDScript binds the call to the native `@Callable`
# (2 parameters) and the shim's `platform: int = -1` default never applies — a
# 1-argument call errors with "Arguments accessed at index 1" and returns null.
extends Node

var _catalog: IapCatalog
var _smoke := false

func _ready():
	IapStore.approved.connect(_on_approved)
	IapStore.error.connect(_on_error)
	IapStore.store_ready.connect(_show_products)
	IapStore.pending.connect(_on_pending)
	IapStore.finished.connect(_on_finished)
	IapStore.receipts_ready.connect(_on_receipts_ready)
	# Your app's player id. Google Play sends md5() of it with each purchase so iaptic can
	# link the purchase to the player. Synthetic id for the demo.
	IapStore.application_username = "demo-player-1"
	# The smoke harness (scripts/smoke-test.sh) points GOD_SMOKE_CATALOG at the
	# known-good sandbox catalog (iap_catalog.smoke.tres); the quickstart default
	# is pro_unlock (iap_catalog.tres).
	var smoke := OS.get_environment("GOD_SMOKE_CATALOG")
	_smoke = smoke != ""
	_catalog = load(smoke) if _smoke else preload("res://iap_catalog.tres")
	# FOV-2766 harness-only redeem/order checks (src/smoke_hooks.gd).
	if OS.get_environment("GOD_SMOKE_REDEEM") != "" or OS.get_environment("GOD_SMOKE_ORDER") != "":
		add_child(preload("res://src/smoke_hooks.gd").new())
	IapStore.register(_catalog)
	IapStore.initialize([])  # default_platform(): APPLE_APPSTORE on macOS/iOS, GOOGLE_PLAY on Android

func _on_buy_pressed():
	var product = IapStore.get_product("pro_unlock", IapStore.Platform.UNKNOWN)
	if product == null and _smoke:
		# Harness-only fallback (FOV-622 review F8/F11/F12): the smoke catalog has
		# no pro_unlock, so without this the button is a silent no-op and the manual
		# transaction check has nothing to tap. Prefer a loaded CONSUMABLE
		# (one_token) — it leaves no entitlement on the shared sandbox account,
		# whereas the first catalogue entry is demo_weekly_basic, a subscription
		# that auto-renews and would change every later capture on that device.
		product = _first_loaded_product(true)
		if product == null:
			product = _first_loaded_product()
	if product == null:
		push_error("[shop] buy pressed but no registered product is loaded yet")
		return
	var offer = product.get_offer("")
	if offer:
		var offer_id: String = offer.offer_id
		if offer_id == "":
			offer_id = "<base>"
		print("[shop] ordering product=%s offer=%s" % [product.product_id, offer_id])
		IapStore.order(offer)

func _first_loaded_product(only_consumable := false) -> IapProduct:
	for entry in _catalog.entries:
		var candidate = IapStore.get_product(entry.id, IapStore.Platform.UNKNOWN)
		if candidate == null or candidate.get_offer("") == null:
			continue
		if only_consumable and candidate.type != IapStore.ProductType.CONSUMABLE:
			continue
		return candidate
	return null

# Lists every loaded catalogue product with its first offer's price, and adds one
# Buy button per product (the Android catalogue has no pro_unlock).
func _show_products() -> void:
	var lines: PackedStringArray = []
	for child in $ProductButtons.get_children():
		child.queue_free()
	for entry in _catalog.entries:
		var product = IapStore.get_product(entry.id, IapStore.Platform.UNKNOWN)
		if product == null:
			continue
		if product.get_offer("") != null:
			var button := Button.new()
			button.text = "Buy %s" % product.product_id
			button.custom_minimum_size = Vector2(0, 80)
			button.pressed.connect(_order_product.bind(product.product_id))
			$ProductButtons.add_child(button)
		var offer = product.get_offer("")
		var price := "-"
		if offer and offer.pricing_phases.size() > 0:
			price = offer.pricing_phases[0].price
		var line := "%s — %s (%d offer(s))%s" % [product.title, price, product.offers.size(), " ✓ owned" if product.owned else ""]
		print("[shop] product=%s %s" % [product.product_id, line])
		lines.append(line)
	$Products.text = "\n".join(lines) if not lines.is_empty() else "No products loaded"

func _order_product(product_id: String) -> void:
	var product = IapStore.get_product(product_id, IapStore.Platform.UNKNOWN)
	if product == null:
		return
	var offer = product.get_offer("")
	print("[shop] ordering product=%s offer=%s" % [product_id, offer.offer_id])
	IapStore.order(offer)

func _on_restore_pressed() -> void:
	print("[shop] restore")
	IapStore.restore_purchases()

func _on_approved(tx: IapTransaction) -> void:
	print("[shop] approved %s" % _tx_label(tx))
	if tx.has_product("pro_unlock"):
		SaveGame.unlocked = true
		print("[shop] Pro unlocked!")
	tx.finish()

func _on_pending(tx: IapTransaction) -> void:
	print("[shop] pending %s — waiting for the payment to complete" % _tx_label(tx))

func _on_finished(tx: IapTransaction) -> void:
	print("[shop] finished %s" % _tx_label(tx))
	_show_products()

func _on_receipts_ready() -> void:
	_show_products()

# Never log a full purchase token or order id.
func _tx_label(tx: IapTransaction) -> String:
	return "products=%s token=%s…" % [str(tx.products), tx.purchase_id.left(8)]

func _on_error(err: IapError) -> void:
	push_error("[iap] %d: %s" % [err.code, err.message])
