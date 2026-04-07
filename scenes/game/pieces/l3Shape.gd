extends Piece

# Define the coordinates and sizes for each square in the L shape
var shape_data = [
	{ "coord": Vector2(0, 0), "size": Vector2(32, 32) },
	{ "coord": Vector2(1, 0), "size": Vector2(32, 32) },
	{ "coord": Vector2(0, 1), "size": Vector2(32, 32) },
	{ "coord": Vector2(0, 2), "size": Vector2(32, 32) } # Adjust size and position as needed
]


func _ready():
	# Create and initialize the sprites and collision shapes for the L shape
	for data in shape_data:
		var square_sprite = Sprite2D.new()
		square_sprite.texture = preload("res://assets/clear-tile.png") # Set the texture for the square
		add_child(square_sprite) # Add the sprite as a child to the L shape node

		square_sprite.position = data["coord"] * data["size"] # Adjust position as needed

		var square = RectangleShape2D.new()
		square.extents = data["size"]

		var collision_shape = CollisionShape2D.new()
		collision_shape.shape = square
		add_child(collision_shape) # Add the collision shape as a child to the L shape node

# Check if the mouse position is inside the L shape
func is_mouse_inside_piece(mouse_position: Vector2) -> bool:
	# Convert the mouse position to local coordinates relative to the L shape
	var local_mouse_position = to_local(mouse_position)

	# Iterate over each square of the L shape
	for data in shape_data:
		var square_rect = Rect2(data["coord"] * data["size"], data["size"])

		# Check if the mouse position is inside the bounding rectangle of the square
		if square_rect.has_point(local_mouse_position):
			return true
	
	# If the mouse position is not inside any of the squares, return false
	return false
