@tool
extends RefCounted
## Continuous distance-dependent LOD (Strugar 2010, "CDLOD") for the infinite sea surface.
##
## A single G x G grid mesh is drawn once per selected quadtree node through a [MultiMesh]
## (instance custom data = node origin x / z, size, LOD). Vertices near the outer edge of each LOD
## range geomorph toward the next coarser grid in the vertex shader, so there are never cracks or
## pops between levels. Port of Tidewater's core/CDLOD.js.

var grid := 32
var leaf_size := 8.0
var levels := 12
var range_factor := 2.5
var morph_start_ratio := 0.66
var min_y := -25.0
var max_y := 25.0
var max_instances := 1500

var mesh: ArrayMesh
var multimesh: MultiMesh
var ranges := PackedFloat32Array()
## Per LOD: (morph start, 1 / morph range, grid spacing, 0), for the shader.
var morph := PackedVector4Array()
var count := 0

var _nodes := PackedFloat32Array()
var _cam := Vector3.ZERO
var _planes: Array[Plane] = []
var _cull := true
var _sea_level := 0.0
var _buffer := PackedFloat32Array()


func configure(p_grid: int, p_leaf: float, p_levels: int, p_range_factor: float) -> void:
	grid = p_grid
	leaf_size = p_leaf
	levels = p_levels
	range_factor = p_range_factor
	ranges.resize(levels)
	morph.resize(levels)
	var prev := 0.0
	for l in levels:
		var r := leaf_size * pow(2.0, l) * range_factor
		ranges[l] = r
		var start := prev + (r - prev) * morph_start_ratio
		morph[l] = Vector4(start, 1.0 / maxf(1e-3, r - start), leaf_size * pow(2.0, l) / grid, 0.0)
		prev = r
	_build_mesh()
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data = true
	multimesh.mesh = mesh
	multimesh.instance_count = max_instances
	multimesh.visible_instance_count = 0
	_nodes.resize(max_instances * 4)
	_buffer.resize(max_instances * 16)
	# identity transforms, written once; the custom data changes every frame
	for i in max_instances:
		var o := i * 16
		_buffer[o] = 1.0
		_buffer[o + 5] = 1.0
		_buffer[o + 10] = 1.0


## The grid in [0, 1]² on XZ, triangulated in column strips of 8 (post-transform cache reuse) with
## alternating diagonals.
func _build_mesh() -> void:
	var g := grid
	var verts := PackedVector3Array()
	verts.resize((g + 1) * (g + 1))
	var p := 0
	for j in g + 1:
		for i in g + 1:
			verts[p] = Vector3(float(i) / g, 0.0, float(j) / g)
			p += 1
	var idx := PackedInt32Array()
	idx.resize(g * g * 6)
	p = 0
	const STRIP := 8
	for i0 in range(0, g, STRIP):
		for j in g:
			for i in range(i0, mini(i0 + STRIP, g)):
				var a := j * (g + 1) + i
				var b := a + 1
				var c := a + (g + 1)
				var d := c + 1
				if (i + j) % 2 == 0:
					idx[p] = a; idx[p + 1] = b; idx[p + 2] = c
					idx[p + 3] = b; idx[p + 4] = d; idx[p + 5] = c
				else:
					idx[p] = a; idx[p + 1] = d; idx[p + 2] = c
					idx[p + 3] = a; idx[p + 4] = b; idx[p + 5] = d
				p += 6
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_INDEX] = idx
	mesh = ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.custom_aabb = AABB(Vector3(-1e6, -1e3, -1e6), Vector3(2e6, 2e3, 2e6))


## Selects the quadtree nodes for [param camera_pos] and uploads them to the [MultiMesh].
## [param frustum] (outward planes) culls nodes outside the view; pass an empty array to keep all
## nodes within range (the editor, where several viewports share the surface).
func update(camera_pos: Vector3, frustum: Array[Plane], sea_level: float) -> void:
	_cam = camera_pos
	_planes = frustum
	_cull = not frustum.is_empty()
	_sea_level = sea_level
	count = 0
	var top := levels - 1
	var root := leaf_size * pow(2.0, top)
	var cx := floorf(_cam.x / root)
	var cz := floorf(_cam.z / root)
	for j in range(-1, 2):
		for i in range(-1, 2):
			_select((cx + i) * root, (cz + j) * root, root, top)

	# front-to-back order so early depth testing rejects hidden wave faces
	var order := []
	order.resize(count)
	for i in count:
		var x := _nodes[i * 4]
		var z := _nodes[i * 4 + 1]
		var s := _nodes[i * 4 + 2]
		var dx := maxf(maxf(x - _cam.x, 0.0), _cam.x - x - s)
		var dz := maxf(maxf(z - _cam.z, 0.0), _cam.z - z - s)
		order[i] = Vector2(dx * dx + dz * dz, i)
	order.sort()
	for k in count:
		var i := int(order[k].y)
		var o := k * 16 + 12
		_buffer[o] = _nodes[i * 4]
		_buffer[o + 1] = _nodes[i * 4 + 1]
		_buffer[o + 2] = _nodes[i * 4 + 2]
		_buffer[o + 3] = _nodes[i * 4 + 3]
	RenderingServer.multimesh_set_buffer(multimesh.get_rid(), _buffer)
	multimesh.visible_instance_count = count


func _box_min_dist2(x: float, z: float, size: float) -> float:
	var dx := maxf(maxf(x - _cam.x, 0.0), _cam.x - x - size)
	var dy := maxf(maxf(_sea_level + min_y - _cam.y, 0.0), _cam.y - _sea_level - max_y)
	var dz := maxf(maxf(z - _cam.z, 0.0), _cam.z - z - size)
	return dx * dx + dy * dy + dz * dz


func _in_frustum(x: float, z: float, size: float) -> bool:
	if not _cull:
		return true
	var mn := Vector3(x, _sea_level + min_y, z)
	var mx := Vector3(x + size, _sea_level + max_y, z + size)
	for p in _planes:
		# the box corner furthest along -normal: if it is outside, the whole box is
		var v := Vector3(mn.x if p.normal.x > 0.0 else mx.x, mn.y if p.normal.y > 0.0 else mx.y, mn.z if p.normal.z > 0.0 else mx.z)
		if p.distance_to(v) > 0.0:
			return false
	return true


func _add(x: float, z: float, size: float, lod: int) -> void:
	if count >= max_instances:
		return
	var o := count * 4
	_nodes[o] = x
	_nodes[o + 1] = z
	_nodes[o + 2] = size
	_nodes[o + 3] = lod
	count += 1


func _select(x: float, z: float, size: float, lod: int) -> bool:
	var r := ranges[lod]
	if _box_min_dist2(x, z, size) > r * r:
		return false
	if not _in_frustum(x, z, size):
		return true
	if lod == 0 or _box_min_dist2(x, z, size) > ranges[lod - 1] * ranges[lod - 1]:
		_add(x, z, size, lod)
		return true
	var h := size * 0.5
	for c in [Vector2(x, z), Vector2(x + h, z), Vector2(x, z + h), Vector2(x + h, z + h)]:
		if not _select(c.x, c.y, h, lod - 1):
			# quadrant outside the finer range: draw it at this node's LOD
			if _in_frustum(c.x, c.y, h):
				_add(c.x, c.y, h, lod)
	return true
