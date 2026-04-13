extends Button

func _ready():
	pressed.connect(self._button_pressed)
	

func _button_pressed():
	var plugin = GodotIapticPlugin.new()
	print(plugin.diagnoseStoreKit())
	plugin.free()
	get_tree().change_scene_to_file("res://scenes/game/gameScreen.tscn")
	
