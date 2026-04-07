extends TileMap

var horizontalSize = 3
var verticalSize = 4
var images = {
	"lock": 6,
	"home": 4
}

# Called when the node enters the scene tree for the first time.
func _ready():
	for x in range(horizontalSize):
		for y in range(verticalSize):
			set_cell(0, Vector2(x , y), 0, Vector2i(0, 0), 0)

# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(delta):
	pass

func fill(dic: Dictionary):
	for entry in dic:
		if (dic[entry].block):
			set_cell(1, string_to_vector2(entry), images[dic[entry].block], Vector2i(0, 0), 0)

func string_to_vector2(s: String) -> Vector2:
	# Remove the parentheses and split the string by comma
	var components = s.replace("(", "").replace(")", "").split(",")
	
	# Convert the components to integers
	var x = components[0].to_int()
	var y = components[1].to_int()
	
	# Create a Vector2 object
	var vector = Vector2(x, y)
	
	return vector


