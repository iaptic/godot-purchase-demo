extends Piece

# Create a single square sprite for the monomino
var square_sprite = Sprite2D.new()
	
func is_mouse_inside_piece(mouse_position: Vector2) -> bool:
	# Convert the mouse position to local coordinates relative to the monomino
	var local_mouse_position = to_local(mouse_position)
	
	# Check if the mouse position falls within the bounds of the square sprite
	var sprite_rect = square_sprite.get_rect()
	if sprite_rect.has_point(local_mouse_position):
		return true
	
	# If the mouse position is not inside the square sprite, return false
	return false

	
func _ready():
	square_sprite.texture = preload("res://assets/dark-tile.png") # Set the texture for the square
	add_child(square_sprite) # Add the sprite as a child to the monomino node

	# Adjust the position of the square sprite as needed
	square_sprite.position = Vector2(0, 0) # Example position, adjust as needed

	# Create a collision shape for the monomino
	var square = RectangleShape2D.new()
	square.extents = Vector2(32, 32) # Adjust size as needed
	var collision_shape = CollisionShape2D.new()
	collision_shape.shape = square
	add_child(collision_shape) # Add the collision shape as a child to the monomino node
