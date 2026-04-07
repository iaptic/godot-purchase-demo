extends Piece

class_name Domino

const CONFIG := preload("res://scenes/game/config.gd")

var block_parameters = CONFIG.block_parameters

# Define the coordinates and sizes for each square in the domino
var width = 200
var height = 100
var domino_sprite = Sprite2D.new()
var block1: String
var block2: String

# Define a constructor method with parameters
func _init(b1: String, b2: String): 
	self.block1 = b1
	self.block2 = b2

func _ready():
	domino_sprite.texture = preload("res://assets/domino.png") # Set the texture for the domino
	add_child(domino_sprite) # Add the sprite as a child to the domino node

	domino_sprite.position = Vector2(0, 0) * Vector2(width, height) # Adjust position as needed
	
	# Create and add the sprite for the number 1
	var block1_sprite = Sprite2D.new()
	block1_sprite.texture = load(block_parameters[block1].texture_path) # Set the texture for block 1
	block1_sprite.scale = block_parameters[block1].scale  # Scale down the block 1 sprite
	block1_sprite.position = Vector2(-40, 0) # Adjust position relative to the domino
	domino_sprite.add_child(block1_sprite) # Add block 1 sprite as a child to the domino sprite

	# Create and add the sprite for the number 2
	var block2_sprite = Sprite2D.new()
	block2_sprite.texture = load(block_parameters[block2].texture_path) # Set the texture for block 2
	block2_sprite.scale = block_parameters[block2].scale  # Scale down the block 2 sprite
	block2_sprite.position = Vector2(40, 0) # Adjust position relative to the domino
	domino_sprite.add_child(block2_sprite) # Add block 2 sprite as a child to the domino sprite

	var square = RectangleShape2D.new()
	square.extents = Vector2(width, height)

	collision_shape = CollisionShape2D.new()
	collision_shape.shape = RectangleShape2D.new()  # Create a new RectangleShape2D
	collision_shape.shape.extents = Vector2(width, height) / 2  # Set the extents of the collision shape to half the size of the domino sprite
	collision_shape.transform = domino_sprite.global_transform  # Set the transform of the collision shape to match the transform of the domino sprite
	add_child(collision_shape) # Add the collision shape as a child to the domino node

# Check if the mouse position is inside the domino
func is_mouse_inside_piece(mouse_position: Vector2) -> bool:
	# Loop over each sprite in the domino to check if the mouse position is inside any of them
	for child in get_children():
		if child is Sprite2D:  # Check if the child is a Sprite2D
			var sprite = child as Sprite2D  # Cast the child to Sprite2D type
			var sprite_rect = Rect2(sprite.position - sprite.texture.get_size() / 2, sprite.texture.get_size())  # Calculate the bounding rectangle of the sprite
			if sprite_rect.has_point(to_local(mouse_position)):  # Check if the mouse position is inside the bounding rectangle
				return true  # Mouse position is inside the domino sprite
	return false  # Mouse position is outside the domino
	
func get_potential_overlapping_points() -> Array:
	var centers = []

	var size = domino_sprite.texture.get_size()
	var half_size = size / 2

	# Calculate the rotation in radians
	var rotation_radians = deg_to_rad(rotation_degrees)
	var cos_theta = cos(rotation_radians)
	var sin_theta = sin(rotation_radians)

	# Calculate the positions of the centers of the halves relative to the sprite's center
	var relative_centers = [
		Vector2(-half_size.x / 2, 0),  # Center of the left half
		Vector2(half_size.x / 2, 0)     # Center of the right half
	]

	# Rotate and translate each relative center to get the absolute position
	for center in relative_centers:
		var rotated_x = center.x * cos_theta - center.y * sin_theta
		var rotated_y = center.x * sin_theta + center.y * cos_theta
		var absolute_position = domino_sprite.global_position + Vector2(rotated_x, rotated_y)
		centers.append(absolute_position)

	return centers

func place_at(newPosition: Vector2):
	place_piece()
	var rotation_radians = deg_to_rad(rotation_degrees)
	var cos_theta = cos(rotation_radians)
	var sin_theta = sin(rotation_radians)	
	position.x = newPosition.x + abs(cos_theta) * domino_sprite.texture.get_size().x / 2 + abs(sin_theta) * domino_sprite.texture.get_size().y /2
	position.y = newPosition.y + abs(cos_theta) * domino_sprite.texture.get_size().y / 2 + abs(sin_theta) * domino_sprite.texture.get_size().x / 2

func get_points_to_place():
	var centers = []

	var size = domino_sprite.texture.get_size()
	var half_size = size / 2

	# Calculate the rotation in radians
	var rotation_radians = deg_to_rad(rotation_degrees)
	var cos_theta = cos(rotation_radians)
	var sin_theta = sin(rotation_radians)

	# Calculate the positions of the centers of the halves relative to the sprite's center
	var relative_centers = [
		{ "point": Vector2(-half_size.x / 2, 0), "block": block1},  # Center of the left half
		{ "point": Vector2(half_size.x / 2, 0), "block": block2}    # Center of the right half
	]

	# Rotate and translate each relative center to get the absolute position
	for center in relative_centers:
		var rotated_x = center.point.x * cos_theta - center.point.y * sin_theta
		var rotated_y = center.point.x * sin_theta + center.point.y * cos_theta
		var absolute_position = domino_sprite.global_position + Vector2(rotated_x, rotated_y)
		centers.append({ "point": absolute_position, "block": center.block})

	return centers
