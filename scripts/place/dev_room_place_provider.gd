extends PlaceProvider
class_name DevRoomPlaceProvider


func _fill_identity(place: Place, _gen: MapGenerator) -> void:
	place.place_id = DevRoom.PLACE_ID
	place.display_name = "Dev Room"
	var tags: Array[String] = ["place.dev"]
	place.tags = tags
