extends Node2D

class_name Board

# Called when the node enters the scene tree for the first time.
func _ready():
	pass # Replace with function body.

# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(delta):
	pass

func select_overlapping_tiles(points: Array):
	$TileMap.select_overlapping_tiles(points)

func should_place_piece(points: Array) -> bool:
	return $TileMap.should_place_piece(points)

func where_place_piece(points: Array) -> Vector2:
	var cell = $TileMap.where_place_piece(points)
	var x = cell.x * $TileMap.tile_set.tile_size.x
	var y = cell.y * $TileMap.tile_set.tile_size.y
	return Vector2(x, y)
	
func place_piece(pointsToPlace: Array):
	$TileMap.place_piece(pointsToPlace)

func remove_piece_from_board(points: Array):
	$TileMap.remove_piece_from_board(points)

func check_if_done(level: Dictionary):
	$TileMap.check_if_done(level)

func get_width():
	return $TileMap.get_used_rect().size.x * $TileMap.tile_set.get_tile_size().x
	
func get_height():
	return $TileMap.get_used_rect().size.y * $TileMap.tile_set.get_tile_size().y

func get_cell_height():
	return $TileMap.tile_set.get_tile_size().y
