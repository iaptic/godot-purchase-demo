# gameConfig.gd

# Define parameters for different types of pieces
# Each entry in the dictionary represents a piece type
const block_parameters = {
	"lock": {
		"texture_path": "res://assets/lock.png",
		"scale": Vector2(0.125, 0.125)
	},
	"home": {
		"texture_path": "res://assets/home-button.png",
		"scale": Vector2(0.25, 0.25)
	},
	# Add parameters for other piece types as needed
}

const levels = {
	"0": {
		"(0, 0)": { "block": null },
		"(0, 1)": { "block": "home" },
		"(0, 2)": { "block": "lock" },
		"(0, 3)": { "block": "home" },
		"(1, 0)": { "block": "lock" },
		"(1, 1)": { "block": "lock" },
		"(1, 2)": { "block": "lock" },
		"(1, 3)": { "block": "home" },
		"(2, 0)": { "block": "home" },
		"(2, 1)": { "block": null },
		"(2, 2)": { "block": "lock" },
		"(2, 3)": { "block": "home" }
	}
}
