extends SubViewport
## A small lit stage for drawing one model, used by thumbnails and by the viewer.

var camera: Camera3D
var orbit := Vector2(0.6, 0.3)
var distance := 3.0
var home := 3.0   # The distance that shows the whole model.
var centre := Vector3.ZERO


func build(transparent: bool) -> void:
	own_world_3d = true
	msaa_3d = Viewport.MSAA_4X
	var env := Environment.new()
	env.background_mode = Environment.BG_CLEAR_COLOR if transparent else Environment.BG_COLOR
	env.background_color = Color("2c3035")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color.WHITE
	env.ambient_light_energy = 0.75
	var world := WorldEnvironment.new()
	world.environment = env
	add_child(world)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-42, 40, 0)
	sun.light_energy = 1.1
	add_child(sun)
	camera = Camera3D.new()
	camera.fov = 30
	add_child(camera)


func frame_model(node: Node3D) -> void:
	frame_box(bounds(node))


func frame_box(box: AABB) -> void:
	centre = box.get_center()
	distance = maxf(box.size.length(), 0.0001) * 2.0
	home = distance
	orbit = Vector2(0.6, 0.3)
	aim()


func aim() -> void:
	var offset := Vector3(sin(orbit.x) * cos(orbit.y), sin(orbit.y), cos(orbit.x) * cos(orbit.y)) * distance
	camera.near = distance * 0.01
	camera.far = maxf(distance, home) * 20.0
	camera.look_at_from_position(centre + offset, centre)


func turn(by: Vector2) -> void:
	orbit.x -= by.x * 0.01
	orbit.y = clampf(orbit.y + by.y * 0.01, -1.4, 1.4)
	aim()


## Moves the view so the model follows the pointer. `height` is how tall the stage is on screen.
func pan(by: Vector2, height: float) -> void:
	var unit := 2.0 * distance * tan(deg_to_rad(camera.fov) / 2.0) / maxf(height, 1.0)
	centre += (camera.global_basis.y * by.y - camera.global_basis.x * by.x) * unit
	aim()


func zoom(factor: float) -> void:
	distance = clampf(distance / factor, home * 0.02, home * 10.0)
	aim()


func shoot() -> Image:
	render_target_update_mode = SubViewport.UPDATE_ONCE
	await RenderingServer.frame_post_draw
	return get_texture().get_image()


## Skinned meshes report the size of their rest pose, so measure the posed vertices instead.
static func bounds(root: Node3D) -> AABB:
	var box := AABB()
	var first := true
	for mesh_node: MeshInstance3D in root.find_children("*", "MeshInstance3D", true, false):
		if mesh_node.mesh == null or not mesh_node.is_visible_in_tree():
			continue
		var skeleton := mesh_node.get_node_or_null(mesh_node.skeleton) as Skeleton3D
		var part := AABB()
		if skeleton != null and mesh_node.skin != null and mesh_node.mesh is ArrayMesh:
			part = _posed(mesh_node, skeleton)
		if part.size.length() <= 0.0:
			part = mesh_node.global_transform * mesh_node.get_aabb()
		box = part if first else box.merge(part)
		first = false
	return box


static func _posed(mesh_node: MeshInstance3D, skeleton: Skeleton3D) -> AABB:
	var skin := mesh_node.skin
	var moves: Array[Transform3D] = []
	for i in skin.get_bind_count():
		var bone := skin.get_bind_bone(i)
		if bone < 0:
			bone = skeleton.find_bone(skin.get_bind_name(i))
		var pose := skeleton.get_bone_global_pose(bone) if bone >= 0 else Transform3D.IDENTITY
		moves.append(skeleton.global_transform * pose * skin.get_bind_pose(i))
	var box := AABB()
	var first := true
	for surface in mesh_node.mesh.get_surface_count():
		var arrays := mesh_node.mesh.surface_get_arrays(surface)
		var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if arrays[Mesh.ARRAY_BONES] == null or arrays[Mesh.ARRAY_WEIGHTS] == null or points.is_empty():
			continue
		var bones: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
		var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
		var per := bones.size() / points.size()
		for v in range(0, points.size(), maxi(1, points.size() / 600)):
			var at := Vector3.ZERO
			for k in per:
				var weight := weights[v * per + k]
				if weight > 0.0 and bones[v * per + k] < moves.size():
					at += (moves[bones[v * per + k]] * points[v]) * weight
			if first:
				box = AABB(at, Vector3.ZERO)
				first = false
			else:
				box = box.expand(at)
	return box
