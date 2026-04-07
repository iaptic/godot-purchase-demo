extends TileMap

var horizontalSize = 3
var verticalSize = 4
var dic = {}

# Called when the node enters the scene tree for the first time.
func _ready():
	for x in range(horizontalSize):
		for y in range(verticalSize):
			dic[str(Vector2(x, y))] = {
				"block": null
			}
			set_cell(0, Vector2(x , y), 3, Vector2i(0, 0), 0)
	
func _get_overlapping_tiles(points:Array):
	var overlappingTiles = []
	for point in points: 
		var tile = local_to_map(point - global_position)
		if(tile.x in range(horizontalSize) && tile.y in range(verticalSize)):
			overlappingTiles.append(tile)
	
	if (overlappingTiles.size() == points.size()):
		return overlappingTiles
	return []

func _are_tiles_filled(overlappingTiles: Array):
	var filled = false
	for tile in overlappingTiles:
		if dic[str(tile)].block != null:
			filled = true
	return filled
	
func select_overlapping_tiles(points: Array):
	# delete existing selection
	for x in range(horizontalSize):
		for y in range(verticalSize):
			erase_cell(1, Vector2(x, y))

	var overlappingTiles = _get_overlapping_tiles(points)
	if (!_are_tiles_filled(overlappingTiles)):
		for tile in overlappingTiles:
			if dic.has(str(tile)):
				set_cell(1, tile, 4, Vector2i(0, 0), 0)
			
func should_place_piece(points: Array):
	var overlappingTiles = _get_overlapping_tiles(points)
	
	if (!_are_tiles_filled(overlappingTiles)):	
		if overlappingTiles.size() > 0:
			return true
	
	return false
	
func where_place_piece(points: Array)-> Vector2:
	var overlappingTiles = _get_overlapping_tiles(points)
	if (!_are_tiles_filled(overlappingTiles)):
		# Initialize variables to store the highest left coordinate
		var highest_left_coordinate = overlappingTiles[0]
		
		# Iterate over each coordinate in the array
		for coord in overlappingTiles:
			if coord.x < highest_left_coordinate.x:
				highest_left_coordinate = coord
			elif coord.y < highest_left_coordinate.y:
				highest_left_coordinate = coord
		# Return the highest left coordinate found
		return highest_left_coordinate
	return Vector2(0, 0)
	
func place_piece(pointsToPlace: Array):
	for pointToPlace in pointsToPlace: 
		var tile = local_to_map(pointToPlace.point - global_position)
		if(tile.x in range(horizontalSize) && tile.y in range(verticalSize)):
			dic[str(tile)].block = pointToPlace.block
	
func remove_piece_from_board(points: Array):
	var overlappingTiles = _get_overlapping_tiles(points)
	for tile in overlappingTiles:
		dic[str(tile)].block = null
		
# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(delta):
	pass
	
func check_if_done(level: Dictionary):
	if(level == dic):
		print("done")
