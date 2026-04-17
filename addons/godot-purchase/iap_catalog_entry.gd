class_name IapCatalogEntry extends Resource

@export var id: String = ""
@export_enum("CONSUMABLE", "NON_CONSUMABLE", "PAID_SUBSCRIPTION", "NON_RENEWING_SUBSCRIPTION", "APPLICATION") var type: int = 1
@export var platforms: Array[int] = []
@export var group: String = ""

@export_group("Test mode")
@export var test_title: String = ""
@export var test_description: String = ""
@export var test_pricing: IapPricingPhase = null

func to_register_dicts() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for p in platforms:
		var d := {"id": id, "type": type, "platform": p}
		if not group.is_empty(): d["group"] = group
		if p == 4:  # TEST platform
			if not test_title.is_empty(): d["title"] = test_title
			if not test_description.is_empty(): d["description"] = test_description
			if test_pricing:
				d["pricing"] = {"price": test_pricing.price, "price_micros": test_pricing.price_micros, "currency": test_pricing.currency}
		out.append(d)
	return out
