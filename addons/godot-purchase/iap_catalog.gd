class_name IapCatalog extends Resource

@export var entries: Array[IapCatalogEntry] = []

func to_register_array() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e in entries:
		if e: out.append_array(e.to_register_dicts())
	return out
