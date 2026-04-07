extends Node2D

class_name Piece

static var is_any_piece_dragging = 1

# Define properties for the piece
var is_placed: bool = false # Flag to track if the piece is placed on the board
var dragging: bool = false
var of = Vector2(0, 0)
var initial_mouse_position: Vector2  # Declare initial_mouse_position as a class variable
var collision_shape: CollisionShape2D

# Static variable to track if any piece is currently being dragged

signal piece_position_changed
signal piece_mouse_released
signal piece_removed_from_board

# Define methods for the piece

# Method to rotate the piece clockwise by 90 degrees
func rotate_clockwise() -> void:
	rotation_degrees += 90

# Method to check if the piece is placed on the board
func is_piece_placed() -> bool:
	return is_placed

# Method to mark the piece as placed on the board
func place_piece() -> void:
	is_placed = true

func remove_piece_from_board() -> void:
	is_placed = false

func _start_dragging():
	dragging = true
	z_index = 2000

func _stop_dragging():
	dragging = false

func _input(event):
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and is_mouse_inside_piece(event.position):
		if(is_piece_placed()):
			remove_piece_from_board()
			emit_signal("piece_removed_from_board", self)
		if event.pressed:  # Mouse button pressed
			_start_dragging()
			initial_mouse_position = event.position
		else:  # Mouse button released
			
			var distance = (event.position - initial_mouse_position).length()
			# It's a tap event
			if distance < 10:  # Set a threshold for tap vs drag
				rotate_clockwise()
				_stop_dragging()
				emit_signal("piece_position_changed", self)
				emit_signal("piece_mouse_released", self)
			# It's a drag release
			else:
				_stop_dragging()
				emit_signal("piece_mouse_released", self)
				scale = Vector2(1, 1)
		# The mouse is moving while the button is pressed
		if dragging:
			scale = Vector2(1.02, 1.02)
			position = get_global_mouse_position() - of
 
func _ready():
	pass

func is_mouse_inside_piece(mouse_position: Vector2) -> bool:
	return true;

func get_potential_overlapping_points() -> Array:
	return []

func place_at(_position: Vector2):
	pass

func get_points_to_place():
	pass

func _process(delta):
	if dragging:
		var new_position = get_global_mouse_position() - of
		if (new_position != position):
			# emit signal piece_position_changed in order to check whether the tilemap overlaps the piece
			emit_signal("piece_position_changed", self)
			position = new_position
