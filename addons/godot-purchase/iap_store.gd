# iap_store.gd — autoload shim wrapping the native _IapStore class.
# Registered as autoload `IapStore` in project.godot. The native Swift class is
# `_IapStore` (internal) to avoid a global-name collision with this autoload.
# Provides default arguments that SwiftGodot @Callable can't express.
extends _IapStore

func _ready() -> void:
	print("[godot-purchase:boot] autoload ready")

func order(offer: IapOffer, additional_data: Dictionary = {}) -> IapError:
	return super.order(offer)

func get_product(product_id: String, platform: int = -1) -> IapProduct:
	return super.get_product(product_id, platform)
