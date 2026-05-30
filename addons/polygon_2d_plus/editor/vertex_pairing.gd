@tool
extends RefCounted

# Pure helpers for the "paired vertices" relation persisted on PolyPlusArt.
# Storage: `vertex_pairs: PackedInt32Array` with flat layout
# [a0, b0, a1, b1, ...]; each pair has a < b, and the pair list is sorted
# by (a, then b). Session mirrors this as `pair_adjacency: Dictionary`
# (vertex_idx → PackedInt32Array of partners) for O(1) lookup.
#
# Distinct from "linked" geometry — `linked` in this codebase means
# topologically connected via shared vertices/edges (Blender's `L`
# shortcut). Pairing is a separate persistent move-together relation.
#
# `toggle_pair` builds the full undo action; do/undo callbacks bind
# to the session's `_apply_paired_state(arr)`.


# True iff a direct pair (a, b) is present in the session's adjacency.
static func are_paired(session: RefCounted, a: int, b: int) -> bool:
	if a == b:
		return false
	var partners: Variant = session.pair_adjacency.get(a)
	if partners == null:
		return false
	return (partners as PackedInt32Array).has(b)


static func partners_of(session: RefCounted, i: int) -> PackedInt32Array:
	var partners: Variant = session.pair_adjacency.get(i)
	if partners == null:
		return PackedInt32Array()
	return partners as PackedInt32Array


# BFS over the pair adjacency graph starting from every seed index. Returns
# the union of all connected components, sorted, deduplicated. Used by
# `implied_vertex_set()` so drag/nudge automatically move whole pair chains.
static func component_of(session: RefCounted, seed: PackedInt32Array) -> PackedInt32Array:
	if session.pair_adjacency.is_empty() or seed.is_empty():
		return seed
	var seen: Dictionary = {}
	var queue: Array = []
	for s in seed:
		if not seen.has(s):
			seen[s] = true
			queue.append(s)
	while not queue.is_empty():
		var v: int = queue.pop_back()
		var partners: Variant = session.pair_adjacency.get(v)
		if partners == null:
			continue
		for p in partners as PackedInt32Array:
			if not seen.has(p):
				seen[p] = true
				queue.append(p)
	var out := PackedInt32Array()
	for k in seen.keys():
		out.push_back(k)
	out.sort()
	return out


# Rewrite pairs through a `remap` table where remap[old_idx] == new_idx, or
# -1 if the vertex was dropped. Pairs touching a -1 entry are removed. Used
# by multi-vertex deletes (nudge `delete_selected_vertices`, Compact).
static func remap_with_table(pairs: PackedInt32Array, remap: PackedInt32Array) -> PackedInt32Array:
	if pairs.is_empty():
		return pairs
	var out := PackedInt32Array()
	var i := 0
	while i + 1 < pairs.size():
		var a: int = pairs[i]
		var b: int = pairs[i + 1]
		i += 2
		if a < 0 or a >= remap.size() or b < 0 or b >= remap.size():
			continue
		var na: int = remap[a]
		var nb: int = remap[b]
		if na < 0 or nb < 0 or na == nb:
			continue
		if na > nb:
			var t: int = na
			na = nb
			nb = t
		out.push_back(na)
		out.push_back(nb)
	return out


# Drop any pair containing `removed_idx`; decrement every index > removed_idx
# by 1 to track the corresponding shift in the `polygon` array. Returns a
# new flat PackedInt32Array; does not mutate the input.
static func remap_after_vertex_removal(pairs: PackedInt32Array, removed_idx: int) -> PackedInt32Array:
	if pairs.is_empty():
		return pairs
	var out := PackedInt32Array()
	var i := 0
	while i + 1 < pairs.size():
		var a: int = pairs[i]
		var b: int = pairs[i + 1]
		i += 2
		if a == removed_idx or b == removed_idx:
			continue
		if a > removed_idx:
			a -= 1
		if b > removed_idx:
			b -= 1
		# Preserve a < b invariant in case the shift inverted ordering
		# (it can't with a single decrement, but kept for safety).
		if a > b:
			var t: int = a
			a = b
			b = t
		out.push_back(a)
		out.push_back(b)
	return out


# Canonicalize a list of pairs: order each pair (min, max), sort by (a, b),
# drop duplicates, flatten. Single source of truth for the on-disk layout.
static func _canonicalize(pairs: Array) -> PackedInt32Array:
	var norm: Array = []
	for p in pairs:
		var a: int = int(p.x)
		var b: int = int(p.y)
		if a == b:
			continue
		if a > b:
			var t: int = a
			a = b
			b = t
		norm.append(Vector2i(a, b))
	norm.sort_custom(func(x, y):
		if x.x != y.x:
			return x.x < y.x
		return x.y < y.y)
	var out := PackedInt32Array()
	var last_a: int = -1
	var last_b: int = -1
	for v in norm:
		if v.x == last_a and v.y == last_b:
			continue
		out.push_back(v.x)
		out.push_back(v.y)
		last_a = v.x
		last_b = v.y
	return out


# Unpack the resource's flat array back into an Array[Vector2i] for editing.
static func _unpack(flat: PackedInt32Array) -> Array:
	var out: Array = []
	var i := 0
	while i + 1 < flat.size():
		out.append(Vector2i(flat[i], flat[i + 1]))
		i += 2
	return out


# True iff the subgraph induced by `indices` on the pair adjacency is a
# single connected component (i.e. one can walk from any selected vertex to
# any other using only pairs whose BOTH endpoints are in the selection).
# Used by the button label to decide between "Pair Verts" and "Unpair Verts".
# External pair partners (verts in adjacency but outside the selection) are
# intentionally ignored — the button's authority is the dashed lines the
# user can see, which are exactly the pairs internal to a future selection.
static func is_set_internally_paired(session: RefCounted, indices: PackedInt32Array) -> bool:
	if indices.size() < 2:
		return false
	var sel: Dictionary = {}
	for v in indices:
		sel[v] = true
	var visited: Dictionary = {indices[0]: true}
	var queue: Array = [indices[0]]
	while not queue.is_empty():
		var v: int = queue.pop_back()
		var partners: Variant = session.pair_adjacency.get(v)
		if partners == null:
			continue
		for p in partners as PackedInt32Array:
			if sel.has(p) and not visited.has(p):
				visited[p] = true
				queue.append(p)
	return visited.size() == sel.size()


# Toggle pair state for an arbitrary set of vertex indices in one undo step.
# - If the selection is already internally paired (every selected vert
#   reachable from every other via pairs internal to the selection), this
#   REMOVES every pair (a, b) where both endpoints are in the selection.
# - Otherwise, this ADDS chain pairs s[0]-s[1], s[1]-s[2], … to unite the
#   selection into one component. Canonicalization dedupes any chain edge
#   that already existed.
# For N=2 this reduces to the natural single-pair toggle.
static func toggle_pair(session: RefCounted, indices: PackedInt32Array) -> void:
	if not session.has_target() or indices.size() < 2:
		return
	var prev_arr: PackedInt32Array = session.edited_resource.vertex_pairs
	# Sort the selection (caller may not have); selected_vertices is sorted
	# by invariant, but we duplicate here so we don't mutate caller state.
	var sorted := indices.duplicate()
	sorted.sort()
	var current: Array = _unpack(prev_arr)
	var pairing := not is_set_internally_paired(session, sorted)
	if pairing:
		for i in sorted.size() - 1:
			current.append(Vector2i(sorted[i], sorted[i + 1]))
	else:
		var sel_set: Dictionary = {}
		for v in sorted:
			sel_set[v] = true
		var kept: Array = []
		for p in current:
			var v: Vector2i = p
			if sel_set.has(v.x) and sel_set.has(v.y):
				continue
			kept.append(v)
		current = kept
	var new_arr: PackedInt32Array = _canonicalize(current)
	if new_arr == prev_arr:
		return
	var action_name := "PolyPlus: Pair Vertices" if pairing else "PolyPlus: Unpair Vertices"
	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action(action_name)
	ur.add_do_property(session.edited_resource, "vertex_pairs", new_arr)
	ur.add_undo_property(session.edited_resource, "vertex_pairs", prev_arr)
	ur.add_do_method(session.edited_resource, "emit_changed")
	ur.add_undo_method(session.edited_resource, "emit_changed")
	ur.add_do_method(session, "_apply_paired_state", new_arr)
	ur.add_undo_method(session, "_apply_paired_state", prev_arr)
	# Forward the action name through the pending slot so the debug recorder
	# labels the snapshot correctly (same pattern as toggle_locks).
	session._pending_action_name = action_name
	ur.commit_action()
