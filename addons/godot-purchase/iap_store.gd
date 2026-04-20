# iap_store.gd — autoload shim wrapping the native IapStore class.
# Project Settings → Autoload → registers this script as `IapStore`.
# Provides default arguments that SwiftGodot @Callable can't express.
extends IapStore

func order(offer: IapOffer, additional_data: Dictionary = {}) -> IapError:
	return super.order(offer)

func get_product(product_id: String, platform: int = -1) -> IapProduct:
	return super.get_product(product_id, platform)
