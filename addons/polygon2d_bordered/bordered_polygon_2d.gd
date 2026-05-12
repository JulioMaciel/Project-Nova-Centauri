@tool
extends Polygon2D

# BorderedPolygon2D — Polygon2D with per-edge customizable borders.
# Each edge (vertex i -> vertex i+1) is drawn as an independent perpendicular
# quad with its own color and width. Corners use butt-join: gaps appear on
# convex corners and overlaps on concave ones when adjacent widths differ.
# This is intentional for MVP — accepted as a styling decision.
#
# MVP limitations / future expansions:
# - Corner modes (MITER / MITER_CLAMPED / BEVEL / ROUND_FAN). MITER would
#   offset shared corner vertices by w / sin(theta/2) along the bisector.
# - Per-edge texture / gradient / width-curve.
# - internal_vertex_count (holes) is currently ignored — borders iterate the
#   full polygon array as one closed ring.
# - alignment enum { OUTSIDE, CENTERED, INSIDE } to replace inside.
# - Editor gizmos for clicking an edge in the viewport to edit it inline.
# - Performance path via RenderingServer.canvas_item_add_triangle_array.

@export var default_color: Color = Color.WHITE:
	set(value):
		default_color = value
		queue_redraw()

@export var default_width: float = 1.0:
	set(value):
		default_width = value
		queue_redraw()

@export var colors: PackedColorArray = PackedColorArray():
	set(value):
		colors = value
		queue_redraw()

@export var widths: PackedFloat32Array = PackedFloat32Array():
	set(value):
		widths = value
		queue_redraw()

# Per-edge draw priority. Higher values are drawn later (on top of lower ones
# at overlap regions). Missing entries default to 0. Used to decide which edge
# "wins" visually at a shared corner where adjacent border quads overlap.
@export var priorities: PackedInt32Array = PackedInt32Array():
	set(value):
		priorities = value
		queue_redraw()

@export var inside: bool = false:
	set(value):
		inside = value
		queue_redraw()

# When true, fills the gap at each corner with a single triangle sized to
# default_width. Cheap fix for visible butt-join gaps when adjacent
# edges share the default width. Edges wider/thinner than the default still
# show a step at the corner — accepted limitation.
@export var link: bool = false:
	set(value):
		link = value
		queue_redraw()

# Sub-option of link: adds a second triangle on top of the link
# triangle that extends along the corner bisector, producing a pointed cap.
# Tip sits at v + bisector * default_width.
# Only takes effect when link is also true.
@export var link_pointed: bool = false:
	set(value):
		link_pointed = value
		queue_redraw()

# Per-corner enable flag (corner i is at vertex i).
# - missing index → use default_width (corner enabled, fallback tip distance)
# - corner_widths[i] == 0 → corner is disabled (skip link + pointed triangles)
# - corner_widths[i] > 0  → corner enabled; the value is the default tip
#   distance for the pointed cap (overridden by pointed_widths if set).
@export var corner_widths: PackedFloat32Array = PackedFloat32Array():
	set(value):
		corner_widths = value
		queue_redraw()

@export var corner_colors: PackedColorArray = PackedColorArray():
	set(value):
		corner_colors = value
		queue_redraw()

# Per-pointed-cap override for the tip distance.
# - missing index → fall back to corner_widths[i] (then default_width)
# - 0             → pointed cap disabled at this corner (link still draws)
# - > 0           → explicit tip distance
@export var pointed_widths: PackedFloat32Array = PackedFloat32Array():
	set(value):
		pointed_widths = value
		queue_redraw()

# Per-pointed-cap override for the fill color.
# - missing index → fall back to corner_colors[i] (then default_color)
@export var pointed_colors: PackedColorArray = PackedColorArray():
	set(value):
		pointed_colors = value
		queue_redraw()

# When true, clips every border piece (edge quads + link triangles) against
# the polygon's own shape so the border never extends past where it should:
# - inside = false → clips OFF anything inside the polygon
# - inside = true  → keeps ONLY what is inside the polygon
# Uses Geometry2D so any concave / self-intersecting shape is handled.
@export var cut: bool = false:
	set(value):
		cut = value
		queue_redraw()

# Temporary diagnostic flag. When true, _draw() and _draw_piece() print a
# trace of edge / corner / clip decisions to the console. Leave off normally.
@export var border_debug: bool = false:
	set(value):
		border_debug = value
		queue_redraw()

func _draw() -> void:
	var pts := polygon
	var n := pts.size()
	if n < 2:
		return

	# Godot uses Y-down screen coordinates, so the standard shoelace sign
	# convention is flipped: a screen-CW polygon has negative signed area
	# but its outward-perpendicular sign is -1, not +1.
	var sa := _signed_area(pts)
	var outward_sign := 1.0 if sa > 0.0 else -1.0
	if inside:
		outward_sign = -outward_sign
	if border_debug:
		print("[BorderedPolygon2D] _draw n=", n, " signed_area=", sa,
			" outward_sign=", outward_sign, " inside=", inside, " link=", link,
			" cut=", cut, " default_width=", default_width)

	var edge_order: Array[int] = _edge_draw_order(n)
	for i in edge_order:
		var a := pts[i]
		var b := pts[(i + 1) % n]
		var edge := b - a
		if edge.length() < 0.0001:
			continue
		var dir := edge.normalized()
		var offset := Vector2(-dir.y, dir.x) * outward_sign

		var width := widths[i] if i < widths.size() else default_width
		if width <= 0.0:
			continue
		var color := colors[i] if i < colors.size() else default_color

		var quad := PackedVector2Array([
			a,
			b,
			b + offset * width,
			a + offset * width,
		])
		_draw_piece(quad, color, pts)

	if link and n >= 3 and default_width > 0.0:
		for i in n:
			var prev_v := pts[(i - 1 + n) % n]
			var v := pts[i]
			var next_v := pts[(i + 1) % n]
			var prev_edge := v - prev_v
			var next_edge := next_v - v
			if prev_edge.length() < 0.0001 or next_edge.length() < 0.0001:
				if border_debug:
					print("[BorderedPolygon2D] corner ", i, ": degenerate adjacent edge, skip")
				continue

			# cross(dir_prev, dir_next) shares sign with outward_sign on the
			# inside of the turn — that's a concave corner where adjacent edge
			# quads overlap. The other case is a convex corner with a wedge gap.
			var dir_prev := prev_edge.normalized()
			var dir_next := next_edge.normalized()
			var offset_prev := Vector2(-dir_prev.y, dir_prev.x) * outward_sign
			var offset_next := Vector2(-dir_next.y, dir_next.x) * outward_sign
			var turn := dir_prev.cross(dir_next)
			var is_concave := turn * outward_sign >= 0.0

			# corner_widths[i] is the per-corner enable flag + pointed-cap tip
			# distance — not a corner-triangle size. 0 disables the corner.
			var corner_emphasis := default_width
			if i < corner_widths.size():
				corner_emphasis = corner_widths[i]
			if corner_emphasis <= 0.0:
				if border_debug:
					print("[BorderedPolygon2D] corner ", i, ": disabled (corner_widths=0), skip")
				continue

			# Each side of the corner triangle pulls from its own adjacent
			# edge's width.
			var prev_edge_idx := (i - 1 + n) % n
			var prev_side_w := default_width
			if prev_edge_idx < widths.size():
				prev_side_w = widths[prev_edge_idx]
			var next_side_w := default_width
			if i < widths.size():
				next_side_w = widths[i]
			var p_prev := v + offset_prev * prev_side_w
			var p_next := v + offset_next * next_side_w

			if is_concave:
				# Completion triangle: covers a small corner of the LOSER
				# strip near v, painting it in the winner edge's color so
				# the winner visibly "wraps around" the polygon vertex,
				# suppressing the lower-priority edge at the corner. Winner
				# = higher priority, with the higher edge index breaking
				# ties (matches the natural draw order — later edges sit on
				# top).
				var prev_pri: int = 0
				if prev_edge_idx < priorities.size():
					prev_pri = priorities[prev_edge_idx]
				var next_pri: int = 0
				if i < priorities.size():
					next_pri = priorities[i]
				var winner_idx: int = i
				if prev_pri > next_pri:
					winner_idx = prev_edge_idx
				elif prev_pri == next_pri and prev_edge_idx > i:
					winner_idx = prev_edge_idx
				var winner_color := default_color
				if winner_idx < colors.size():
					winner_color = colors[winner_idx]

				var loser_is_prev: bool = winner_idx != prev_edge_idx
				var completion_tri: PackedVector2Array
				if loser_is_prev:
					# Winner is the next edge. Extend the winner's inner-edge
					# line backward past v by the winner's own width — the
					# triangle's two non-v vertices land on the winner's
					# inner edge (p_next) and its backward continuation, so
					# the strip's inner line visibly stays continuous.
					var ext := p_next - dir_next * next_side_w
					completion_tri = PackedVector2Array([v, p_next, ext])
				else:
					# Winner is the prev edge. Extend forward past v.
					var ext := p_prev + dir_prev * prev_side_w
					completion_tri = PackedVector2Array([v, p_prev, ext])
				if border_debug:
					print("[BorderedPolygon2D] corner ", i, " is_concave=true edges=(",
						prev_edge_idx, ",", i, ") pri=(", prev_pri, ",", next_pri,
						") winner=", winner_idx, " color=", winner_color,
						" loser_is_prev=", loser_is_prev,
						" tri=", completion_tri, " turn=", turn)
				_draw_piece(completion_tri, winner_color, pts)
				continue
			if border_debug:
				print("[BorderedPolygon2D] corner ", i, " is_concave=false (link triangle)",
					" v=", v, " p_prev=", p_prev, " p_next=", p_next)

			var corner_c := default_color
			if i < corner_colors.size():
				corner_c = corner_colors[i]
			var tri := PackedVector2Array([v, p_prev, p_next])
			_draw_piece(tri, corner_c, pts)

			if link_pointed:
				var bisector := offset_prev + offset_next
				if bisector.length() < 0.0001:
					continue
				var pointed_h := corner_emphasis
				if i < pointed_widths.size():
					pointed_h = pointed_widths[i]
				if pointed_h <= 0.0:
					continue
				var pointed_c := corner_c
				if i < pointed_colors.size():
					pointed_c = pointed_colors[i]
				var tip := v + bisector.normalized() * pointed_h
				var pointed := PackedVector2Array([p_prev, p_next, tip])
				_draw_piece(pointed, pointed_c, pts)


func _draw_piece(piece: PackedVector2Array, color: Color, shape: PackedVector2Array) -> void:
	if not cut:
		var drawable_raw := _is_drawable(piece)
		if border_debug:
			print("[BorderedPolygon2D]   _draw_piece no-cut size=", piece.size(),
				" drawable=", drawable_raw, " color=", color)
		if drawable_raw:
			draw_colored_polygon(piece, color)
		return
	var clipped: Array[PackedVector2Array]
	if inside:
		clipped = Geometry2D.intersect_polygons(piece, shape)
	else:
		clipped = Geometry2D.clip_polygons(piece, shape)
	if border_debug:
		var in_out_states: Array = []
		for k in piece.size():
			in_out_states.append(Geometry2D.is_point_in_polygon(piece[k], shape))
		print("[BorderedPolygon2D]   _draw_piece cut mode=", "intersect" if inside else "clip",
			" piece size=", piece.size(), " in_polygon=", in_out_states,
			" -> clipped sub-polys=", clipped.size())
	# Don't filter by winding here: clip output inherits the input piece's
	# winding, and our corner triangles are CW. _is_drawable already validates
	# topologically via triangulate_polygon (with a reversed-winding fallback),
	# so anything genuinely invalid is rejected there.
	if clipped.is_empty():
		# Geometry2D can collapse small pieces adjacent to a polygon vertex
		# (completion triangles in particular). Only fall back to drawing
		# raw when *every* vertex is already on the side the cut would keep;
		# if any vertex is on the wrong side the piece genuinely straddles
		# the boundary and dropping it is the correct behavior.
		var count_on_keep: int = 0
		for k in piece.size():
			if Geometry2D.is_point_in_polygon(piece[k], shape) == inside:
				count_on_keep += 1
		var draws_raw: bool = count_on_keep == piece.size() and _is_drawable(piece)
		if border_debug:
			print("[BorderedPolygon2D]   _draw_piece clipped empty; count_on_keep=",
				count_on_keep, "/", piece.size(), " -> draws_raw=", draws_raw)
		if draws_raw:
			draw_colored_polygon(piece, color)
		return
	for sub in clipped:
		var drawable_sub := _is_drawable(sub)
		if border_debug:
			print("[BorderedPolygon2D]   _draw_piece sub size=", sub.size(),
				" drawable=", drawable_sub)
		if drawable_sub:
			draw_colored_polygon(sub, color)


func _edge_draw_order(n: int) -> Array[int]:
	var order: Array[int] = []
	order.resize(n)
	for i in n:
		order[i] = i
	if priorities.size() == 0:
		return order
	var p := priorities
	order.sort_custom(func(a: int, b: int) -> bool:
		var pa: int = 0
		if a < p.size():
			pa = p[a]
		var pb: int = 0
		if b < p.size():
			pb = p[b]
		if pa != pb:
			return pa < pb
		return a < b)
	return order


func _is_drawable(poly: PackedVector2Array) -> bool:
	if poly.size() < 3:
		return false
	# Geometry2D.triangulate_polygon only succeeds on CCW input — CW polygons
	# return empty. Edge quads happen to be CCW on screen with outward_sign;
	# corner triangles are CW. Try the original, then the reversed winding —
	# only treat the piece as invalid if neither orientation triangulates.
	if not Geometry2D.triangulate_polygon(poly).is_empty():
		return true
	var reversed := PackedVector2Array(poly)
	reversed.reverse()
	return not Geometry2D.triangulate_polygon(reversed).is_empty()


func _signed_area(pts: PackedVector2Array) -> float:
	var s := 0.0
	var n := pts.size()
	for i in n:
		var p1 := pts[i]
		var p2 := pts[(i + 1) % n]
		s += (p2.x - p1.x) * (p2.y + p1.y)
	return s
