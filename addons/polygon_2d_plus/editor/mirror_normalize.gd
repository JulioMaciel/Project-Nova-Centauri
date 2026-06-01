@tool
extends RefCounted

# Mirror Mode normalize pass.
#
# Authoritative-half model (Blender Mirror Modifier style): the left half
# (x <= axis_x) is the source of truth; the right half (x > axis_x) is
# auto-generated as an exact mirror of the left every time geometry
# commits. Vertices within `EPS` of the axis are treated as on-axis
# singletons — kept once, not duplicated, and pinned to x = axis_x.
#
# The normalize is a pure transformation: take a (possibly asymmetric)
# state plus the axis, return a fully-mirrored state plus a vertex remap
# so callers can re-route selection / locks / active-layer index.

const LAYER_KIND_BLENDER := 0  # mirrors editor/edit_session.gd's const
const LAYER_KIND_POLYGON := 1

const EPS := 0.5  # world-pixels: vertex within this of the axis is treated as on-axis


# Returns a dictionary with keys:
#   polygon:        PackedVector2Array — new vertex bag (left + axis + mirrored right).
#   vertex_colors:  PackedColorArray  — parallel to polygon.
#   uv:             PackedVector2Array — parallel to polygon; empty if input was empty.
#   polygons:       Array[PackedInt32Array] — flat layer entries (left/axis + mirrored).
#   layer_kind:     PackedByteArray — parallel to polygons.
#   vertex_remap:   PackedInt32Array — for each old vertex index, the new index
#                   (or -1 if dropped because it was on the right half).
#   entry_remap:    PackedInt32Array — for each old flat-entry index, the new
#                   index of the *authoritative* (left/axis) entry, or -1 if
#                   the entry was dropped.
#   mirror_index:   PackedInt32Array — for each NEW vertex index, the new index
#                   of its mirror counterpart (== self for on-axis verts).
#
# `axis_x`: the mirror axis in world coordinates.
# `default_color`: used for any vertex that's missing a color slot.
static func build_mirrored_state(
		polygon: PackedVector2Array,
		vertex_colors: PackedColorArray,
		uv: PackedVector2Array,
		polygons: Array,
		layer_kind: PackedByteArray,
		axis_x: float,
		default_color: Color = Color(1.0, 1.0, 1.0, 1.0),
		blender_group: PackedInt32Array = PackedInt32Array()) -> Dictionary:
	var n: int = polygon.size()
	var has_uv: bool = uv.size() > 0

	# Step 1: classify and assign authoritative slots.
	# class: 0 = LEFT (will spawn mirror), 1 = AXIS (kept singleton), 2 = RIGHT (dropped).
	var cls := PackedByteArray()
	cls.resize(n)
	var new_polygon := PackedVector2Array()
	var new_colors := PackedColorArray()
	var new_uv := PackedVector2Array()
	var vertex_remap := PackedInt32Array()
	vertex_remap.resize(n)
	for i in n:
		vertex_remap[i] = -1
	# Authoritative-old-index → new-index of its mirror counterpart in new_polygon.
	# For AXIS verts, the mirror is itself. We fill this in Step 2.
	var left_old_indices: Array[int] = []

	for i in n:
		var p: Vector2 = polygon[i]
		var dx: float = p.x - axis_x
		if dx > EPS:
			cls[i] = 2  # RIGHT — drop
			continue
		var new_idx: int = new_polygon.size()
		vertex_remap[i] = new_idx
		if dx >= -EPS:
			# AXIS — clamp x to the axis line so mirror invariant is exact.
			cls[i] = 1
			new_polygon.append(Vector2(axis_x, p.y))
		else:
			cls[i] = 0
			new_polygon.append(p)
			left_old_indices.append(i)
		# Carry color (default if missing).
		var c: Color = default_color
		if i < vertex_colors.size():
			c = vertex_colors[i]
		new_colors.append(c)
		if has_uv and i < uv.size():
			new_uv.append(uv[i])
		elif has_uv:
			new_uv.append(Vector2.ZERO)

	# Step 2: append mirror copies of every LEFT vertex.
	# mirror_index[new_idx] holds the partner.
	var mirror_index := PackedInt32Array()
	mirror_index.resize(new_polygon.size())
	for i in mirror_index.size():
		mirror_index[i] = i  # default: own partner (AXIS); fixed below for LEFT.
	# Map left-vert's new authoritative idx → new mirror idx.
	var left_new_to_mirror_new: Dictionary = {}
	for old_idx in left_old_indices:
		var src_new: int = vertex_remap[old_idx]
		var src_pos: Vector2 = new_polygon[src_new]
		var mirror_pos := Vector2(2.0 * axis_x - src_pos.x, src_pos.y)
		var mirror_new: int = new_polygon.size()
		new_polygon.append(mirror_pos)
		new_colors.append(new_colors[src_new])
		if has_uv:
			new_uv.append(new_uv[src_new])
		left_new_to_mirror_new[src_new] = mirror_new
		# Extend mirror_index with the new pair.
		mirror_index.append(src_new)
		mirror_index[src_new] = mirror_new

	# Step 2.5: rescue RIGHT verts whose position matches the mirror of an
	# existing LEFT vert (within EPS). They get remapped to that LEFT's
	# spawned mirror instead of being dropped. This keeps entries that span
	# the axis (e.g. the starter equilateral triangle from add_polygon_layer)
	# intact across the toggle-on normalize.
	#
	# Each spawned mirror is claimed by at most one RIGHT vert. Without this,
	# two LEFT verts at the same position (e.g. the user dragged one vertex
	# onto another) share a single mirror position, and every RIGHT vert at
	# that mirror position collapses onto the first LEFT's mirror — silently
	# re-routing later edits through the wrong triangle's vertex.
	var claimed_mirrors: Dictionary = {}
	for i in n:
		if cls[i] != 2:
			continue
		var rp: Vector2 = polygon[i]
		# Find a LEFT vert whose mirror matches rp and whose spawned mirror
		# hasn't already been claimed by a prior rescue.
		var matched_mirror_new: int = -1
		for old_idx in left_old_indices:
			var lp: Vector2 = polygon[old_idx]
			if absf(lp.x + rp.x - 2.0 * axis_x) <= EPS and absf(lp.y - rp.y) <= EPS:
				var candidate: int = left_new_to_mirror_new[vertex_remap[old_idx]]
				if claimed_mirrors.has(candidate):
					continue
				matched_mirror_new = candidate
				break
		if matched_mirror_new >= 0:
			vertex_remap[i] = matched_mirror_new
			claimed_mirrors[matched_mirror_new] = true

	# Step 3: rebuild flat layer entries.
	# Each authoritative entry stays; entries with any LEFT vertex spawn a
	# reverse-wound mirror; entries with any RIGHT vertex drop entirely.
	var new_polygons: Array = []
	var new_kind := PackedByteArray()
	# Parallel to new_polygons: each authoritative entry keeps its source
	# Blender group; its spawned mirror copy carries the same group so the two
	# hide / recolor together. Polygon entries carry -1.
	var new_groups := PackedInt32Array()
	var entry_remap := PackedInt32Array()
	entry_remap.resize(polygons.size())
	for i in entry_remap.size():
		entry_remap[i] = -1

	for entry_idx in polygons.size():
		var entry: Variant = polygons[entry_idx]
		if not (entry is PackedInt32Array):
			continue
		var pe: PackedInt32Array = entry
		# Skip if any vertex was dropped.
		var all_kept := true
		for vi in pe:
			if vi < 0 or vi >= n or vertex_remap[vi] == -1:
				all_kept = false
				break
		if not all_kept:
			continue
		var k_tag: int = layer_kind[entry_idx] if entry_idx < layer_kind.size() else _infer_kind(pe)
		var src_group: int = -1
		if k_tag == LAYER_KIND_BLENDER:
			src_group = blender_group[entry_idx] if entry_idx < blender_group.size() else 0

		# Authoritative entry: remap indices.
		var remapped := PackedInt32Array()
		var has_left := false
		var has_axis := false
		var has_right := false
		var entry_member: Dictionary = {}
		for vi in pe:
			var ni: int = vertex_remap[vi]
			remapped.append(ni)
			entry_member[ni] = true
			if cls[vi] == 0:
				has_left = true
			elif cls[vi] == 1:
				has_axis = true
			else:
				has_right = true
			# Rescued RIGHT verts (cls 2, vertex_remap → a mirror_new) count
			# toward has_right but not has_left / has_axis.
		# Self-mirroring detection: an entry whose vertex set already
		# contains every member's mirror partner is its own reflection (e.g.
		# the starter equilateral triangle spanning the axis). Such entries
		# are legitimate authoritative geometry and must NOT be dropped even
		# though they contain originally-RIGHT verts.
		var is_self_mirror := true
		for ni in remapped:
			if not entry_member.has(mirror_index[ni]):
				is_self_mirror = false
				break

		# Drop any entry that contains an originally-RIGHT vert (rescued or
		# not) unless it's a legitimate self-mirroring polygon. Covers:
		#   • stale right-half entries left by a previous normalize — the
		#     matching LEFT entry's freshly-spawned mirror below replaces
		#     them. Without this, every left-side edit that splices the
		#     LEFT outline appends a duplicate mirror entry.
		#   • right-half entries whose on-axis anchor was just dragged off
		#     the axis (now cls=LEFT). The entry would otherwise stay as
		#     a torn mix of left + right verts; the LEFT entry's mirror
		#     replaces it.
		# Entries entirely on-axis (no LEFT, no RIGHT, axis only) are
		# self-mirroring polygons and stay.
		if has_right and not is_self_mirror:
			continue
		var all_axis: bool = not has_left
		entry_remap[entry_idx] = new_polygons.size()
		new_polygons.append(remapped)
		new_kind.append(k_tag)
		new_groups.append(src_group)

		# Skip the mirror copy for entries that are entirely on-axis (the
		# entry mirrors back to itself).
		if all_axis:
			continue
		# Only spawn a mirror if there's at least one LEFT vert — otherwise
		# the entry would alias the authoritative one.
		if not has_left:
			continue
		if is_self_mirror:
			continue

		# Build the mirror entry: replace each new index with its partner;
		# axis verts stay; left verts swap to their right copy. Reverse to
		# flip winding (mirroring across an axis inverts orientation).
		var mirror_entry := PackedInt32Array()
		for ni in remapped:
			mirror_entry.append(mirror_index[ni])
		mirror_entry.reverse()
		new_polygons.append(mirror_entry)
		new_kind.append(k_tag)
		new_groups.append(src_group)

	return {
		"polygon": new_polygon,
		"vertex_colors": new_colors,
		"uv": new_uv,
		"polygons": new_polygons,
		"layer_kind": new_kind,
		"blender_group": new_groups,
		"vertex_remap": vertex_remap,
		"entry_remap": entry_remap,
		"mirror_index": mirror_index,
	}


# True if the state at `(polygon, polygons, layer_kind)` already matches its
# own normalization — i.e. running the normalize would be a no-op. Used as
# a fast-path to avoid emitting an empty undo action on every commit.
static func is_already_normalized(
		polygon: PackedVector2Array,
		polygons: Array,
		layer_kind: PackedByteArray,
		vertex_colors: PackedColorArray,
		uv: PackedVector2Array,
		axis_x: float,
		default_color: Color = Color(1.0, 1.0, 1.0, 1.0)) -> bool:
	var result: Dictionary = build_mirrored_state(
		polygon, vertex_colors, uv, polygons, layer_kind, axis_x, default_color)
	if (result.polygon as PackedVector2Array) != polygon:
		return false
	if (result.vertex_colors as PackedColorArray) != vertex_colors:
		return false
	if (result.uv as PackedVector2Array) != uv:
		return false
	if (result.layer_kind as PackedByteArray) != layer_kind:
		return false
	var new_polys: Array = result.polygons
	if new_polys.size() != polygons.size():
		return false
	for i in polygons.size():
		var a: Variant = polygons[i]
		var b: Variant = new_polys[i]
		if not (a is PackedInt32Array) or not (b is PackedInt32Array):
			return false
		if (a as PackedInt32Array) != (b as PackedInt32Array):
			return false
	return true


# Mirror an X coordinate across the axis. Convenience for input clamping
# and counterpart lookup.
static func mirror_x(x: float, axis_x: float) -> float:
	return 2.0 * axis_x - x


# True if `x` is within EPS of the axis (i.e. the vertex would be treated
# as on-axis and pinned).
static func is_on_axis(x: float, axis_x: float) -> bool:
	return absf(x - axis_x) <= EPS


# Returns the side of the axis a vertex sits on:
#   -1 = LEFT (authoritative)
#    0 = AXIS (pinned, both halves)
#    1 = RIGHT (read-only mirror)
static func side_of(x: float, axis_x: float) -> int:
	var dx: float = x - axis_x
	if dx > EPS:
		return 1
	if dx < -EPS:
		return -1
	return 0


static func _infer_kind(entry: PackedInt32Array) -> int:
	return LAYER_KIND_BLENDER if entry.size() == 3 else LAYER_KIND_POLYGON


# Apply Mirror-Mode movement constraints to a candidate vertex position.
# `orig` is the pre-edit position (used to decide which half the vertex
# belongs to). `cand` is the candidate post-edit position. Returns the
# constrained position:
#   • on-axis vertices stay on the axis (x = axis_x);
#   • left vertices can't cross into the right half;
#   • right vertices can't cross into the left half (defensive — they
#     shouldn't be editable in the first place).
# `inset` widens the keep-out band on each side by that many world units, so a
# bordered layer's outward stroke (which extends `inset` past the geometry) also
# stays on its own half instead of bleeding across the mirror seam.
static func clamp_to_authoritative_side(orig: Vector2, cand: Vector2,
		axis_x: float, inset: float = 0.0) -> Vector2:
	var orig_side: int = side_of(orig.x, axis_x)
	if orig_side == 0:
		# On-axis vert dragged off the axis: route to the LEFT (authoritative)
		# half. Movement onto the right half is folded back across the axis
		# since right is read-only and gets regenerated by normalize. The
		# normalize pass also drops any right-half polygon_layer entry that
		# still referenced this vertex (now LEFT) and respawns it as the
		# mirror of the matching LEFT entry.
		if cand.x > axis_x:
			return Vector2(2.0 * axis_x - cand.x, cand.y)
		return cand
	if orig_side < 0:
		if cand.x > axis_x - EPS - inset:
			return Vector2(axis_x - EPS - inset, cand.y)
	else:
		if cand.x < axis_x + EPS + inset:
			return Vector2(axis_x + EPS + inset, cand.y)
	return cand
