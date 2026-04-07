extends Node2D

@onready var pattern: Pattern = $pattern
@onready var board: Board = $board
@onready var pieces_container = $pieces

const CONFIG := preload("res://scenes/game/config.gd")
var levels = CONFIG.levels
var level
var screen_width
var screen_height
var vertical_space
var incremental_z_index = 0

# Called when the node enters the scene tree for the first time.
func _ready():
	
	screen_width = get_viewport().size.x
	screen_height = get_viewport().size.y
	vertical_space = (screen_height - board.get_height() - board.get_cell_height() * 5) / 8
	
	board.position = Vector2(screen_width / 2 - board.get_width() / 2, vertical_space)

	# Instantiate and add domino instances to the container
	pieces_container.add_child(Domino.new("lock", "home"))
	pieces_container.add_child(Domino.new("home", "home"))
	pieces_container.add_child(Domino.new("home", "lock"))
	pieces_container.add_child(Domino.new("lock", "lock"))
	pieces_container.add_child(Domino.new("lock", "home"))
	
	var i: int = 0
	for piece in pieces_container.get_children():
		piece.position = Vector2(screen_width / 2, board.get_cell_height()/2 + 3 * vertical_space + board.get_height() + i * (vertical_space + board.get_cell_height()))  # Set position based on index (adjust as needed)
		i = i + 1
		
	for piece in pieces_container.get_children():
		piece.connect("piece_position_changed", _on_piece_position_changed, 0)
		piece.connect("piece_mouse_released", _on_piece_mouse_released, 0)
		piece.connect("piece_removed_from_board", _on_piece_removed_from_board, 0)

	level = levels["0"]
	pattern.fill(level)
	
# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(delta):
	pass

func _on_back_button_pressed():
	pass # Replace with function body.

func _on_piece_position_changed(piece: Piece):
	var points = piece.get_potential_overlapping_points()
	board.select_overlapping_tiles(points)

func _on_piece_mouse_released(piece: Piece):
	# put the lately move piece above the others
	incremental_z_index = incremental_z_index + 1
	piece.set_z_index(incremental_z_index)
	
	_dont_allow_pieces_to_overlap(piece)
	
	# check if the piece should be placed in the board
	var points = piece.get_potential_overlapping_points()
	if (board.should_place_piece(points)):
		piece.place_at(board.where_place_piece(points) + board.position)
		var pointsToPlace = piece.get_points_to_place()
		board.place_piece(pointsToPlace)
		_check_if_done()
	else:
		pass

func _dont_allow_pieces_to_overlap(piece: Piece):
	for p in pieces_container.get_children():
		if (piece.position == p.position):
			piece.position = Vector2(piece.position.x, piece.position.y + board.get_cell_height())
	
func _check_if_done():
	board.check_if_done(level)
	
func _on_piece_removed_from_board(piece: Piece):
	var points = piece.get_potential_overlapping_points()
	board.remove_piece_from_board(points)
