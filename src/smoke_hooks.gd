# res://src/smoke_hooks.gd — harness-only checks for redeem_code() (FOV-2766).
#
# shop.gd adds this node only when GOD_SMOKE_REDEEM or GOD_SMOKE_ORDER is set,
# so the quickstart path is unchanged. Once the store is ready it:
#   GOD_SMOKE_ORDER=1  -> order() the first loaded consumable (dedupe check:
#                         exactly one `approved` per transaction_id)
#   GOD_SMOKE_REDEEM=1 -> redeem_code({}) — options passed explicitly, the
#                         native @Callable has no default argument
# and prints one `[smoke:*]` line per approved/error/finish event. shop.gd's
# own _on_approved finishes every transaction through IapTransaction.finish()
# (the adapter's _finisher), so `state=5` (FINISHED) on the approved line's
# follow-up proves the app-owned finish.
#
# Lines are mirrored to user://smoke-evidence.log: on iOS print() only reaches
# os_log, and a network-paired device has no idevicesyslog, so the file is
# pulled with `xcrun devicectl device copy from`.
extends Node

const EVIDENCE := "user://smoke-evidence.log"

var _approvals := {}
var _file: FileAccess

func _ready() -> void:
	_file = FileAccess.open(EVIDENCE, FileAccess.WRITE)
	if _file == null:
		_log("[smoke:warn] cannot open %s (error %d): evidence goes to stdout only" % [EVIDENCE, FileAccess.get_open_error()])
	IapStore.approved.connect(_on_approved)
	IapStore.error.connect(_on_error)
	IapStore.finished.connect(_on_finished)
	IapStore.store_ready.connect(_on_store_ready, CONNECT_ONE_SHOT)

func _log(line: String) -> void:
	print(line)
	if _file:
		_file.store_line(line)
		_file.flush()

func _on_store_ready() -> void:
	await get_tree().create_timer(2.0).timeout
	if OS.get_environment("GOD_SMOKE_ORDER") == "1":
		var product: IapProduct = get_parent()._first_loaded_product(true)
		if product == null:
			_log("[smoke:order] no loaded consumable to order")
		else:
			_log("[smoke:order] order(%s)" % product.product_id)
			IapStore.order(product.get_offer(""))
	if OS.get_environment("GOD_SMOKE_REDEEM") == "1":
		_log("[smoke:redeem] redeem_code({})")
		var err: IapError = IapStore.redeem_code({})
		_log("[smoke:redeem] returned %s" % ("null (sheet requested)" if err == null else "IapError %d: %s" % [err.code, err.message]))

func _on_approved(tx: IapTransaction) -> void:
	var n: int = int(_approvals.get(tx.transaction_id, 0)) + 1
	_approvals[tx.transaction_id] = n
	_log("[smoke:approved] transaction=%s products=%s approvals_for_tx=%d" % [tx.transaction_id, str(tx.products), n])

func _on_finished(tx: IapTransaction) -> void:
	_log("[smoke:finished] transaction=%s state=%d" % [tx.transaction_id, tx.state])

func _on_error(err: IapError) -> void:
	_log("[smoke:error] code=%d message=%s" % [err.code, err.message])
