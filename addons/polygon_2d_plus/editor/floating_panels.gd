@tool
extends RefCounted

const EditSession := preload("res://addons/polygon_2d_plus/editor/edit_session.gd")
const LayerRow := preload("res://addons/polygon_2d_plus/editor/layer_row.gd")
const PolyRegion := preload("res://addons/polygon_2d_plus/nodes/poly_plus_region.gd")
const PolyRole := preload("res://addons/polygon_2d_plus/nodes/poly_plus_role_def.gd")
const PolyRule := preload("res://addons/polygon_2d_plus/nodes/poly_plus_color_rule.gd")
const PolyBorder := preload("res://addons/polygon_2d_plus/nodes/poly_plus_layer_border.gd")

const MODE_VERTEX := 0
const MODE_EDGE := 1
const MODE_FACE := 2
const MODE_LAYER := 3

const PREVIEW_TRI := 1
const PREVIEW_TRI_E := 2
const PREVIEW_CUT := 3
const PREVIEW_PAINT := 4
const PREVIEW_PAINT_AVG := 5
const PREVIEW_TRI_POLY := 7

const PANEL_BG := Color(0.13, 0.13, 0.16, 0.92)
const PANEL_BORDER := Color(0.0, 0.0, 0.0, 1.0)
const PANEL_RADIUS := 5

const ACCENT_BLUE := Color(0.32, 0.58, 0.89)
const ACCENT_CYAN := Color(0.25, 0.71, 1.0)
const TEXT_BRIGHT := Color(0.80, 0.80, 0.82)
const TEXT_DIM := Color(0.56, 0.56, 0.60)
const TEXT_MUTE := Color(0.42, 0.42, 0.46)

var left_island: PanelContainer = null
var right_island: PanelContainer = null
var bottom_left_island: PanelContainer = null

var mode_buttons: Dictionary = {}
var mode_button_group: ButtonGroup = null
var preview_buttons: Dictionary = {}
var action_buttons: Array[Button] = []
var edge_insert_button: Button = null
var pair_vertices_button: Button = null
var ribbon_picker: ColorPickerButton = null

var selection_inspector: Control = null
var selection_count_label: Label = null
var selection_metrics: GridContainer = null
var layers_list: VBoxContainer = null
var regions_inspector: VBoxContainer = null
var swatch_row: GridContainer = null

var _host: Object = null
var _session: RefCounted = null
var _tools_box: VBoxContainer = null
# Keyed by layer index → the LayerRow control, for rebuild/active styling.
var _layer_buttons: Dictionary = {}
var _recent_swatch_buttons: Array[Button] = []


static func make_floating_panel() -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = PANEL_BG
	sb.border_color = PANEL_BORDER
	sb.border_width_left = 1
	sb.border_width_right = 1
	sb.border_width_top = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = PANEL_RADIUS
	sb.corner_radius_top_right = PANEL_RADIUS
	sb.corner_radius_bottom_left = PANEL_RADIUS
	sb.corner_radius_bottom_right = PANEL_RADIUS
	sb.shadow_color = Color(0.0, 0.0, 0.0, 0.4)
	sb.shadow_size = 8
	sb.content_margin_left = 6
	sb.content_margin_right = 6
	sb.content_margin_top = 6
	sb.content_margin_bottom = 6
	p.add_theme_stylebox_override("panel", sb)
	return p


func build(canvas_stack: Control, host: Object) -> void:
	_host = host
	_build_left_island(canvas_stack)
	_build_right_island(canvas_stack)
	_build_paint_dock(canvas_stack)


func bind(session: RefCounted) -> void:
	_session = session
	refresh_all()


func refresh_all() -> void:
	refresh_mode()
	refresh_tools()
	refresh_layers()
	refresh_regions()
	refresh_selection()
	refresh_paint()


func refresh_mode() -> void:
	if _session == null:
		return
	# Set every mode button explicitly so exactly one reads as toggled. A
	# ButtonGroup auto-deselects on click, but set_pressed_no_signal bypasses
	# that path, so refreshing only the active button would leave a previously
	# pressed sibling lit.
	for mode in mode_buttons:
		(mode_buttons[mode] as Button).set_pressed_no_signal(mode == _session.edit_mode)


func refresh_tools() -> void:
	# Buttons stay enabled regardless of mode / active layer; clicking a
	# button whose op requires a different mode or layer switches the
	# session into that context first (see main_screen.gd `_ensure_context`
	# and edit_session.gd `set_preview_mode`). Only "no target" disables.
	if _session == null:
		for b in action_buttons:
			b.disabled = true
		for k in preview_buttons.keys():
			(preview_buttons[k] as Button).disabled = true
		return
	var has_target: bool = _session.has_target()
	var on_blender: bool = has_target and _session.is_triangle_bag()
	# Cross-layer selection: disable layer-exclusive ops when the selection
	# carries the opposite kind (Blender ops off if any Polygon element is
	# selected, and vice-versa). Single-kind / empty selection leaves them on.
	var kinds: Vector2i = _session.selection_layer_kinds()
	var sel_has_blender: bool = kinds.x != 0
	var sel_has_polygon: bool = kinds.y != 0
	# Blender-exclusive preview tools (Add / Stitch / Slice) — also off when a
	# Polygon element is in the selection. Stitch additionally needs Blender active.
	_set_preview_button(PREVIEW_TRI, has_target and not sel_has_polygon, _session.preview_mode == PREVIEW_TRI)
	_set_preview_button(PREVIEW_TRI_POLY, has_target, _session.preview_mode == PREVIEW_TRI_POLY)
	_set_preview_button(PREVIEW_TRI_E, on_blender and not sel_has_polygon, _session.preview_mode == PREVIEW_TRI_E)
	_set_preview_button(PREVIEW_CUT, has_target and not sel_has_polygon, _session.preview_mode == PREVIEW_CUT)
	_set_preview_button(PREVIEW_PAINT, has_target, _session.preview_mode == PREVIEW_PAINT)
	_set_preview_button(PREVIEW_PAINT_AVG, has_target, _session.preview_mode == PREVIEW_PAINT_AVG)
	_set_preview_button(EditSession.PREVIEW_SUBDIVIDE, has_target, _session.preview_mode == EditSession.PREVIEW_SUBDIVIDE)

	# Exclusive action tools, gated by the opposite kind being present.
	const BLENDER_EXCL := ["triangle_cut", "detach_faces", "fill_v", "fill_e", "split"]
	const POLYGON_EXCL := ["create_edge", "insert"]
	for b in action_buttons:
		var disabled: bool = not has_target
		var tool_id: String = String(b.get_meta("tool", ""))
		if sel_has_polygon and tool_id in BLENDER_EXCL:
			disabled = true
		if sel_has_blender and tool_id in POLYGON_EXCL:
			disabled = true
		b.disabled = disabled
	if edge_insert_button != null:
		edge_insert_button.set_pressed_no_signal(_session.poly_edge_insert_enabled)
	if pair_vertices_button != null:
		var sel: PackedInt32Array = _session.selected_vertices
		var can_use: bool = has_target and sel.size() >= 2
		pair_vertices_button.disabled = not can_use
		if can_use and _session.is_set_internally_paired(sel):
			pair_vertices_button.text = "Unpair Verts"
			pair_vertices_button.tooltip_text = "Remove every pair whose both endpoints are in the selection"
		else:
			pair_vertices_button.text = "Pair Verts"
			pair_vertices_button.tooltip_text = "Pair the selected vertices so moving any one moves all the others (toggle)"


func refresh_layers() -> void:
	if layers_list == null:
		return
	# Detach synchronously (not just queue_free) so the deferred auto-height
	# resize doesn't measure stale rows still pending deletion.
	for child in layers_list.get_children():
		layers_list.remove_child(child)
		child.queue_free()
	_layer_buttons.clear()
	if _session == null or not _session.has_target():
		layers_list.add_child(_muted_label("No art loaded"))
		_resize_right_island_to_content.call_deferred()
		return
	var polys: Array = _session.current_polygons()
	# One row per Blender layer (group), each owning the triangles tagged with
	# that group.
	var group_count: int = _session.blender_layer_count()
	for g in group_count:
		var blender_count := 0
		var blender_verts := {}
		for i in polys.size():
			if i >= _session.layer_kind.size() or _session.layer_kind[i] != EditSession.LAYER_KIND_BLENDER:
				continue
			if _session.is_mirror_entry(i):
				continue
			if _session.group_of_entry(i) != g:
				continue
			blender_count += 1
			for vi in polys[i] as PackedInt32Array:
				blender_verts[vi] = true
		var b_idx: int = EditSession.blender_active_index(g)
		layers_list.add_child(_make_layer_row(b_idx, _session.blender_layer_name(g),
				"%d tris - %d verts" % [blender_count, blender_verts.size()], -1, -1, -1, group_count))
	# One row per Polygon layer.
	var poly_indices: Array[int] = []
	for i in polys.size():
		if i >= _session.layer_kind.size() or _session.layer_kind[i] != EditSession.LAYER_KIND_POLYGON:
			continue
		if _session.is_mirror_entry(i):
			continue
		poly_indices.append(i)
	for p in poly_indices.size():
		var i: int = poly_indices[p]
		var prev_idx: int = poly_indices[p - 1] if p > 0 else -1
		var next_idx: int = poly_indices[p + 1] if p < poly_indices.size() - 1 else -1
		var entry: PackedInt32Array = polys[i] as PackedInt32Array
		layers_list.add_child(_make_layer_row(i, _session.polygon_layer_name(i),
				"%d verts" % entry.size(), p, prev_idx, next_idx))
	_resize_right_island_to_content.call_deferred()


# ---- Roles manager + per-layer role assignment (per-art) -------------------

func refresh_regions() -> void:
	if regions_inspector == null:
		return
	_clear_children(regions_inspector)
	if _session == null or not _session.has_target():
		regions_inspector.visible = false
		_resize_right_island_to_content.call_deferred()
		return
	regions_inspector.visible = true
	var art: Resource = _session.edited_resource
	_build_roles_section(art)
	_build_region_section(art)
	_resize_right_island_to_content.call_deferred()


# ROLES: this art's role list (add / remove / rename). Roles are per-art, so a
# plant art only ever shows the roles it defines — "Eye" never appears.
func _build_roles_section(art: Resource) -> void:
	var header := HBoxContainer.new()
	header.add_child(_heading("ROLES"))
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(spacer)
	var add_btn := MenuButton.new()
	add_btn.text = "+"
	add_btn.custom_minimum_size = Vector2(28, 22)
	add_btn.tooltip_text = "Add a role (Tint = recolour region; Eye = animated eye sub-part)"
	var pop := add_btn.get_popup()
	for b in PolyRole.addable_behaviors():
		pop.add_item("Add " + PolyRole.behavior_name(b), b)
	pop.id_pressed.connect(_on_add_role)
	header.add_child(add_btn)
	regions_inspector.add_child(header)

	if art.roles.is_empty():
		regions_inspector.add_child(_muted_label("no roles — use + (Tint / Eye)"))
		return
	for role in art.roles:
		if role != null:
			regions_inspector.add_child(_make_role_row(role))


func _make_role_row(role) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	var name_edit := LineEdit.new()
	name_edit.text = role.name
	name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_edit.custom_minimum_size = Vector2(70, 0)
	name_edit.tooltip_text = "Role name (also the per-pawn parameter key for Tint roles) — Enter to rename"
	name_edit.text_submitted.connect(_on_role_renamed.bind(role.name))
	row.add_child(name_edit)
	var tag := Label.new()
	tag.text = PolyRole.behavior_name(role.behavior)
	tag.add_theme_color_override("font_color", TEXT_MUTE)
	row.add_child(tag)
	var del := Button.new()
	del.text = "x"
	del.custom_minimum_size = Vector2(24, 22)
	del.tooltip_text = "Remove role (layers using it revert to static)"
	del.pressed.connect(_on_remove_role.bind(role.name))
	row.add_child(del)
	return row


# REGION: assign one of the art's roles to the active layer; if that role has an
# editable rule (Tint / Eye·Iris), edit the role's shared rule in place.
func _build_region_section(art: Resource) -> void:
	var ctx := _active_layer_ctx()
	if ctx.is_empty():
		return
	regions_inspector.add_child(_heading("LAYER ROLE  ·  %s" % ctx.name))
	var region = art.find_region(int(ctx.kind), String(ctx.name))
	var cur: String = region.role_name if region != null else ""
	var names: PackedStringArray = art.role_names()
	var opt := OptionButton.new()
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt.add_item("— none (static) —", 0)
	var sel := 0
	for i in names.size():
		opt.add_item(names[i], i + 1)
		if names[i] == cur:
			sel = i + 1
	opt.select(sel)
	opt.item_selected.connect(_on_layer_role_selected.bind(ctx, names))
	regions_inspector.add_child(_labeled("Role", opt))

	if cur != "":
		var role = art.find_role(cur)
		if role != null and role.has_editable_rule():
			_build_rule_editor(role.name)
		elif role != null:
			regions_inspector.add_child(_muted_label("eye part · baked colour (set via the layer's vertices)"))

	# External border — Polygon and Blender layers.
	_build_border_section(art, ctx)


# BORDER: per-layer external stroke (enabled / width / colour). The width + colour
# bake into the render mesh and preview filled in the canvas; see PolyLayerBorder.
func _build_border_section(art: Resource, ctx: Dictionary) -> void:
	regions_inspector.add_child(_heading("LAYER BORDER"))
	var b = art.find_layer_border(int(ctx.kind), String(ctx.name))
	var enabled: bool = b != null and b.enabled
	var width: float = b.width if b != null else 2.0
	var color: Color = b.color if b != null else Color.BLACK

	var on := CheckBox.new()
	on.text = "Enabled"
	on.button_pressed = enabled
	on.tooltip_text = "Draw a crisp mitered border outside this layer's outline"
	on.toggled.connect(_on_layer_border_enabled.bind(ctx))
	regions_inspector.add_child(on)

	var w := SpinBox.new()
	w.min_value = 0.0
	w.max_value = 64.0
	w.step = 0.5
	w.value = width
	w.editable = enabled
	w.tooltip_text = "Border thickness in art units"
	w.value_changed.connect(_on_layer_border_width.bind(ctx))
	regions_inspector.add_child(_labeled("Width", w))

	var cp := ColorPickerButton.new()
	cp.custom_minimum_size = Vector2(40, 26)
	cp.color = color
	cp.disabled = not enabled
	cp.color_changed.connect(_on_layer_border_color.bind(ctx))
	cp.popup_closed.connect(_on_region_persist_only)
	regions_inspector.add_child(_labeled("Colour", cp))

	# Editor-only debug overlay: outline the border's generated triangles.
	if enabled:
		var tris := CheckBox.new()
		tris.text = "Show triangles (editor)"
		tris.button_pressed = _session.is_border_tris_shown(int(ctx.kind), String(ctx.name))
		tris.tooltip_text = "Draw the border's triangle edges on the canvas (editor only — not rendered)"
		tris.toggled.connect(_on_layer_border_show_tris.bind(ctx))
		regions_inspector.add_child(tris)


func _build_rule_editor(role_name: String) -> void:
	var rule = _role_rule(role_name)
	if rule == null:
		return
	var kind: int = rule.kind
	var kind_opt := OptionButton.new()
	kind_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for k in ["Fixed", "Gradient", "Palette", "HSV range"]:
		kind_opt.add_item(k)
	kind_opt.select(kind)
	kind_opt.item_selected.connect(_on_rule_kind_selected.bind(role_name))
	regions_inspector.add_child(_labeled("Rule", kind_opt))

	match kind:
		PolyRule.Kind.FIXED:
			regions_inspector.add_child(_labeled("Colour",
				_rule_color_picker(role_name, "fixed", 0, rule.fixed_color)))
		PolyRule.Kind.GRADIENT:
			var lo := Color(0.96, 0.80, 0.68)
			var hi := Color(0.36, 0.22, 0.14)
			if rule.gradient != null and rule.gradient.get_point_count() >= 2:
				lo = rule.gradient.get_color(0)
				hi = rule.gradient.get_color(rule.gradient.get_point_count() - 1)
			regions_inspector.add_child(_labeled("t = 0", _rule_color_picker(role_name, "grad_lo", 0, lo)))
			regions_inspector.add_child(_labeled("t = 1", _rule_color_picker(role_name, "grad_hi", 1, hi)))
		PolyRule.Kind.PALETTE:
			var n: int = rule.palette.size()
			var count := SpinBox.new()
			count.min_value = 1
			count.max_value = 8
			count.value = maxi(1, n)
			count.value_changed.connect(_on_rule_palette_count.bind(role_name))
			regions_inspector.add_child(_labeled("Choices", count))
			var grid := GridContainer.new()
			grid.columns = 4
			for i in maxi(1, n):
				var c: Color = rule.palette[i] if i < rule.palette.size() else Color.WHITE
				grid.add_child(_rule_color_picker(role_name, "palette", i, c))
			regions_inspector.add_child(grid)
		PolyRule.Kind.HSV_RANGE:
			var cmin := Color.from_hsv(rule.hsv_min.x, rule.hsv_min.y, rule.hsv_min.z)
			var cmax := Color.from_hsv(rule.hsv_max.x, rule.hsv_max.y, rule.hsv_max.z)
			regions_inspector.add_child(_labeled("min", _rule_color_picker(role_name, "hsv_min", 0, cmin)))
			regions_inspector.add_child(_labeled("max", _rule_color_picker(role_name, "hsv_max", 1, cmax)))


func _rule_color_picker(role_name: String, slot: String, index: int, value: Color) -> ColorPickerButton:
	var cp := ColorPickerButton.new()
	cp.custom_minimum_size = Vector2(40, 26)
	cp.color = value
	cp.edit_alpha = false
	# Live-edit the rule in memory; persist once on popup close (one file write,
	# not one per drag frame). Structural changes (role/kind/count) persist now.
	cp.color_changed.connect(_on_rule_color_changed.bind(role_name, slot, index))
	cp.popup_closed.connect(_on_region_persist_only)
	return cp


func _active_layer_ctx() -> Dictionary:
	if _session == null or not _session.has_target():
		return {}
	if _session.active_layer_index < 0:
		var g: int = _session.active_blender_group()
		return { "kind": PolyRegion.LAYER_KIND_BLENDER, "name": _session.blender_layer_name(g) }
	return { "kind": PolyRegion.LAYER_KIND_POLYGON,
		"name": _session.polygon_layer_name(_session.active_layer_index) }


func _role_rule(role_name: String):
	var role = _session.edited_resource.find_role(role_name)
	if role == null:
		return null
	if role.rule == null:
		role.rule = PolyRule.new()
	return role.rule


func _default_role_base(behavior_id: int) -> String:
	match behavior_id:
		PolyRole.Behavior.EYE_SCLERA: return "sclera"
		PolyRole.Behavior.EYE_IRIS: return "iris"
		PolyRole.Behavior.EYE_PUPIL: return "pupil"
		PolyRole.Behavior.EYE_EYELID: return "eyelid"
	return "tint"


# ---- Mutations (all persist via the host's autosave path) ----

func _on_add_role(behavior_id: int) -> void:
	_session.edited_resource.add_role(_default_role_base(behavior_id), behavior_id)
	_persist(true)


func _on_remove_role(role_name: String) -> void:
	_session.edited_resource.remove_role(role_name)
	_persist(true)


func _on_role_renamed(new_name: String, old_name: String) -> void:
	_session.edited_resource.rename_role(old_name, new_name)
	_persist(true)


func _on_layer_role_selected(idx: int, ctx: Dictionary, names: PackedStringArray) -> void:
	var role_name := "" if idx <= 0 else String(names[idx - 1])
	_session.edited_resource.set_region_role(int(ctx.kind), String(ctx.name), role_name)
	_persist(true)


func _on_rule_kind_selected(idx: int, role_name: String) -> void:
	var rule = _role_rule(role_name)
	if rule != null:
		rule.kind = idx
	_persist(true)


func _on_rule_palette_count(value: float, role_name: String) -> void:
	var rule = _role_rule(role_name)
	if rule == null:
		return
	var n := int(value)
	var pal: PackedColorArray = rule.palette
	var old: int = pal.size()
	pal.resize(n)
	for i in range(old, n):
		pal[i] = Color.WHITE
	rule.palette = pal
	_persist(true)


func _on_rule_color_changed(c: Color, role_name: String, slot: String, index: int) -> void:
	var rule = _role_rule(role_name)
	if rule == null:
		return
	match slot:
		"fixed":
			rule.fixed_color = c
		"grad_lo", "grad_hi":
			if rule.gradient == null:
				rule.gradient = Gradient.new()
			var gi: int = 0 if slot == "grad_lo" else maxi(1, rule.gradient.get_point_count() - 1)
			rule.gradient.set_color(gi, c)
		"palette":
			var pal: PackedColorArray = rule.palette
			if index >= pal.size():
				pal.resize(index + 1)
			pal[index] = c
			rule.palette = pal
		"hsv_min":
			rule.hsv_min = Vector3(c.h, c.s, c.v)
		"hsv_max":
			rule.hsv_max = Vector3(c.h, c.s, c.v)


func _on_layer_border_enabled(pressed: bool, ctx: Dictionary) -> void:
	_session.edited_resource.ensure_layer_border(int(ctx.kind), String(ctx.name)).enabled = pressed
	_session.state_changed.emit(EditSession.HINT_LAYER_BORDERS)   # live canvas redraw
	_persist(true)   # refresh: greys/un-greys the width + colour controls


func _on_layer_border_width(value: float, ctx: Dictionary) -> void:
	_session.edited_resource.ensure_layer_border(int(ctx.kind), String(ctx.name)).width = value
	_session.state_changed.emit(EditSession.HINT_LAYER_BORDERS)
	_persist(false)


func _on_layer_border_color(c: Color, ctx: Dictionary) -> void:
	# Live-edit in memory; persist once on popup close (mirrors the rule pickers).
	_session.edited_resource.ensure_layer_border(int(ctx.kind), String(ctx.name)).color = c
	_session.state_changed.emit(EditSession.HINT_LAYER_BORDERS)


func _on_layer_border_show_tris(pressed: bool, ctx: Dictionary) -> void:
	# Editor-only debug overlay — session state, not persisted to the art.
	_session.set_border_tris_shown(int(ctx.kind), String(ctx.name), pressed)


func _on_region_persist_only() -> void:
	_persist(false)


func _persist(refresh: bool) -> void:
	if _host != null and _host.has_method("_on_region_edited"):
		_host.call("_on_region_edited", refresh)


func _labeled(label: String, control: Control) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	var l := Label.new()
	l.text = label
	l.custom_minimum_size = Vector2(60, 0)
	l.add_theme_color_override("font_color", TEXT_DIM)
	row.add_child(l)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(control)
	return row


func refresh_selection() -> void:
	if selection_inspector == null:
		return
	if _session == null or not _session.has_selection():
		selection_inspector.visible = false
		_resize_right_island_to_content.call_deferred()
		return
	selection_inspector.visible = true
	var count: int = _session.current_selection().size()
	var noun := "vertices"
	match _session.edit_mode:
		MODE_EDGE:
			noun = "edges"
		MODE_FACE:
			noun = "faces"
	selection_count_label.text = "%d %s" % [count, noun]
	_clear_children(selection_metrics)
	_add_metric("length", _selection_length_text())
	_add_metric("avg color", _selection_avg_color_text())
	_add_metric("locked", _selection_locked_text())
	_resize_right_island_to_content.call_deferred()


func refresh_paint() -> void:
	if _session == null:
		return
	if ribbon_picker != null and ribbon_picker.color != _session.paint_color:
		ribbon_picker.color = _session.paint_color
	for b in _recent_swatch_buttons:
		b.visible = false
	for i in min(_session.recent_colors.size(), _recent_swatch_buttons.size()):
		var btn := _recent_swatch_buttons[i]
		btn.visible = true
		var c: Color = _session.recent_colors[i]
		btn.icon = _color_icon(c, 20)
		btn.tooltip_text = c.to_html(false)


func _build_left_island(canvas_stack: Control) -> void:
	left_island = make_floating_panel()
	left_island.anchor_left = 0.0
	left_island.anchor_top = 0.0
	left_island.offset_left = 16.0
	left_island.offset_top = 16.0
	left_island.offset_right = 156.0
	left_island.offset_bottom = 548.0
	canvas_stack.add_child(left_island)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	left_island.add_child(box)

	var mode_box := VBoxContainer.new()
	mode_box.add_theme_constant_override("separation", 4)
	box.add_child(mode_box)
	mode_button_group = ButtonGroup.new()
	mode_buttons[MODE_VERTEX] = _add_mode_button(mode_box, MODE_VERTEX, "EditorPosition", "Vertex", "Vertex mode — select and move individual vertices")
	mode_buttons[MODE_EDGE] = _add_mode_button(mode_box, MODE_EDGE, "CurveEdit", "Edge", "Edge mode — select edges between vertices")
	mode_buttons[MODE_FACE] = _add_mode_button(mode_box, MODE_FACE, "Polygon2D", "Face", "Face mode — select triangles to recolor or delete")
	mode_buttons[MODE_LAYER] = _add_mode_button(mode_box, MODE_LAYER, "Groups", "Layer", "Layer mode — click selects and moves a whole layer; Shift-click adds more layers")

	_tools_box = VBoxContainer.new()
	_tools_box.add_theme_constant_override("separation", 6)
	box.add_child(_tools_box)
	_add_preview_tool(PREVIEW_TRI, "AutoTriangle", "Add Triangle", "Drop a new triangle into the Blender layer — LMB to commit, wheel to resize (T)")
	_add_preview_tool(PREVIEW_TRI_POLY, "Polygon2D", "New Poly", "Create a new Polygon layer seeded with an equilateral triangle")
	_add_preview_tool(PREVIEW_TRI_E, "EditorHandleAdd", "Stitch Triangle", "Stitch a triangle onto an existing edge — hover an edge, LMB to commit (Y)")
	_add_preview_tool(PREVIEW_CUT, "ActionCut", "Slice Triangle", "Slice a Blender-layer triangle in two — wheel to adjust the split, LMB to commit (X)")
	_tools_box.add_child(HSeparator.new())
	_add_preview_tool(PREVIEW_PAINT, "Paint", "Paint", "Paint vertices with the active color — LMB to commit (P)")
	_add_preview_tool(PREVIEW_PAINT_AVG, "Blend", "Blend", "Recolor a vertex with the average color of its neighbors")
	_add_preview_tool(EditSession.PREVIEW_SUBDIVIDE, "CurveEdit", "Subdivide", "Insert a vertex at the midpoint of each selected edge (S)")
	_tools_box.add_child(HSeparator.new())
	_add_action_tool("lock", "Lock", "Lock", "Lock selected vertices so drag and nudge can't move them (L)", Callable(_host, "_on_lock_toggle_pressed"))
	_add_action_tool("merge", "ToolConnect", "Merge", "Merge selected vertices into a single vertex (M)", Callable(_host, "_on_merge_pressed"))
	_add_action_tool("split", "EditAddRemove", "Split", "Duplicate selected vertices to split them apart (Blender layer only)", Callable(_host, "_on_split_pressed"))
	_add_action_tool("fill_v", "OneWayTile", "Fill (Verts)", "Create a triangle from 3 selected vertices", Callable(_host, "_on_fill_v_pressed"))
	_add_action_tool("fill_e", "Bucket", "Fill (Edges)", "Create a triangle from 2 selected edges (the third vertex is inferred)", Callable(_host, "_on_fill_e_pressed"))
	_add_action_tool("create_edge", "ToolConnect", "Connect", "Cut a Polygon layer with a chord between 2 selected vertices", Callable(_host, "_on_create_edge_pressed"))
	pair_vertices_button = _add_action_tool("pair_verts", "BoneAttachment2D", "Pair Verts", "Pair the selected vertices so moving any one moves all the others (toggle)", Callable(_host, "_on_pair_vertices_pressed"))
	edge_insert_button = _add_action_tool("insert", "EditorHandleAdd", "Insert Vert", "Hover an edge of the active Polygon layer to ghost a new vertex; LMB inserts it", Callable(_host, "_on_edge_insert_toggled"), true)
	_add_action_tool("triangle_cut", "ToolTriangle", "Extract Triangle", "Detach selected triangles so they no longer share vertices", Callable(_host, "_on_triangle_cut_pressed"))
	_add_action_tool("detach_faces", "Unlink", "Rip Faces", "Detach selected faces by duplicating only vertices shared with unselected triangles", Callable(_host, "_on_detach_faces_pressed"))


func _build_right_island(canvas_stack: Control) -> void:
	right_island = make_floating_panel()
	right_island.anchor_left = 1.0
	right_island.anchor_right = 1.0
	right_island.offset_left = -292.0
	right_island.offset_right = -16.0
	right_island.offset_top = 16.0
	# Height tracks content — see _resize_right_island_to_content(), called on
	# every layers/selection refresh.
	right_island.offset_bottom = right_island.offset_top
	canvas_stack.add_child(right_island)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 12)
	right_island.add_child(box)

	var header := HBoxContainer.new()
	box.add_child(header)
	header.add_child(_heading("LAYERS"))
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(spacer)
	var add_btn := MenuButton.new()
	add_btn.text = "+"
	add_btn.tooltip_text = "Add a new layer"
	add_btn.custom_minimum_size = Vector2(28, 24)
	var add_popup := add_btn.get_popup()
	add_popup.add_item("New Blender Layer", 0)
	add_popup.add_item("New Polygon Layer", 1)
	add_popup.id_pressed.connect(_on_add_layer_menu_id_pressed)
	header.add_child(add_btn)

	layers_list = VBoxContainer.new()
	layers_list.add_theme_constant_override("separation", 4)
	box.add_child(layers_list)

	# Region inspector for the active layer — its runtime role + colour rule
	# (skin tone / hair / animated eyes). Rebuilt on every layer/selection change.
	regions_inspector = VBoxContainer.new()
	regions_inspector.add_theme_constant_override("separation", 6)
	box.add_child(regions_inspector)

	selection_inspector = VBoxContainer.new()
	selection_inspector.add_theme_constant_override("separation", 8)
	box.add_child(selection_inspector)
	selection_inspector.add_child(_heading("SELECTION"))
	selection_count_label = Label.new()
	selection_count_label.add_theme_color_override("font_color", ACCENT_CYAN)
	selection_inspector.add_child(selection_count_label)

	var actions := GridContainer.new()
	actions.columns = 2
	actions.add_theme_constant_override("h_separation", 6)
	actions.add_theme_constant_override("v_separation", 6)
	selection_inspector.add_child(actions)
	actions.add_child(_mini_action("Subdivide  S", Callable(_host, "_on_subdivide_pressed"), "Insert a vertex at the midpoint of each selected edge"))
	actions.add_child(_mini_action("Connect", Callable(_host, "_on_create_edge_pressed"), "Cut a Polygon layer with a chord between 2 selected vertices"))
	actions.add_child(_mini_action("Paint  P", Callable(_host, "_on_preview_button_toggled").bind(true, PREVIEW_PAINT), "Activate paint preview — LMB to commit"))

	selection_metrics = GridContainer.new()
	selection_metrics.columns = 2
	selection_metrics.add_theme_constant_override("h_separation", 20)
	selection_inspector.add_child(selection_metrics)


func _on_add_layer_menu_id_pressed(id: int) -> void:
	if _host == null:
		return
	if id == 0:
		_host.call("_on_new_blender_layer_pressed")
	else:
		_host.call("_on_new_polygon_pressed")


func _build_paint_dock(canvas_stack: Control) -> void:
	bottom_left_island = make_floating_panel()
	bottom_left_island.anchor_left = 0.5
	bottom_left_island.anchor_right = 0.5
	bottom_left_island.anchor_top = 1.0
	bottom_left_island.anchor_bottom = 1.0
	bottom_left_island.offset_left = -172.0
	bottom_left_island.offset_right = 172.0
	bottom_left_island.offset_top = -80.0
	bottom_left_island.offset_bottom = -20.0
	canvas_stack.add_child(bottom_left_island)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	bottom_left_island.add_child(row)
	row.add_child(_heading("PAINT"))

	ribbon_picker = ColorPickerButton.new()
	ribbon_picker.custom_minimum_size = Vector2(36, 32)
	ribbon_picker.tooltip_text = "Active paint color — LMB to pick; RMB paints entire active layer; Alt+MMB on the canvas to sample"
	ribbon_picker.color_changed.connect(Callable(_host, "_on_ribbon_color_changed"))
	ribbon_picker.gui_input.connect(Callable(_host, "_on_ribbon_gui_input"))
	row.add_child(ribbon_picker)
	row.add_child(VSeparator.new())

	swatch_row = GridContainer.new()
	swatch_row.columns = 6
	swatch_row.add_theme_constant_override("h_separation", 6)
	row.add_child(swatch_row)
	for i in 6:
		var btn := Button.new()
		btn.custom_minimum_size = Vector2(28, 28)
		btn.tooltip_text = "LMB sets active paint color — RMB paints entire active layer"
		btn.pressed.connect(Callable(_host, "_on_swatch_pressed").bind(i))
		btn.gui_input.connect(Callable(_host, "_on_swatch_gui_input").bind(i))
		swatch_row.add_child(btn)
		_recent_swatch_buttons.append(btn)


# Accent-tinted "pressed" style so a toggled button reads as clearly active —
# Godot's native pressed look is too subtle against the dark panel.
static func toggle_pressed_style(accent: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(accent.r, accent.g, accent.b, 0.35)
	sb.border_color = accent
	sb.border_width_left = 1
	sb.border_width_right = 1
	sb.border_width_top = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 4
	sb.corner_radius_top_right = 4
	sb.corner_radius_bottom_left = 4
	sb.corner_radius_bottom_right = 4
	return sb


func _apply_toggle_highlight(btn: Button, accent: Color) -> void:
	btn.add_theme_stylebox_override("pressed", toggle_pressed_style(accent))
	btn.add_theme_stylebox_override("hover_pressed", toggle_pressed_style(accent))
	btn.add_theme_color_override("font_pressed_color", TEXT_BRIGHT)
	btn.add_theme_color_override("font_hover_pressed_color", TEXT_BRIGHT)


func _resize_right_island_to_content() -> void:
	if right_island == null:
		return
	right_island.offset_bottom = right_island.offset_top + right_island.get_combined_minimum_size().y


func _add_mode_button(parent: VBoxContainer, mode: int, icon_name: String, label: String, tooltip: String) -> Button:
	var btn := Button.new()
	btn.text = label
	btn.tooltip_text = tooltip
	btn.toggle_mode = true
	btn.button_group = mode_button_group
	btn.custom_minimum_size = Vector2(64, 46)
	btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	btn.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
	btn.expand_icon = false
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		btn.icon = theme.get_icon(icon_name, "EditorIcons")
	_apply_toggle_highlight(btn, ACCENT_BLUE)
	btn.pressed.connect(Callable(_host, "_on_mode_button_pressed").bind(mode))
	parent.add_child(btn)
	return btn


func _add_preview_tool(preview_mode: int, icon_name: String, text: String, tooltip: String) -> Button:
	var btn := _tool_button(icon_name, text, tooltip)
	btn.toggle_mode = true
	_apply_toggle_highlight(btn, ACCENT_BLUE)
	btn.toggled.connect(Callable(_host, "_on_preview_button_toggled").bind(preview_mode))
	_tools_box.add_child(btn)
	preview_buttons[preview_mode] = btn
	return btn


func _add_action_tool(tool: String, icon_name: String, text: String, tooltip: String, handler: Callable, toggle := false) -> Button:
	var btn := _tool_button(icon_name, text, tooltip)
	btn.set_meta("tool", tool)
	btn.toggle_mode = toggle
	if toggle:
		_apply_toggle_highlight(btn, ACCENT_BLUE)
		btn.toggled.connect(handler)
	else:
		btn.pressed.connect(handler)
	_tools_box.add_child(btn)
	action_buttons.append(btn)
	return btn


func _tool_button(icon_name: String, text: String, tooltip: String) -> Button:
	var btn := Button.new()
	btn.tooltip_text = tooltip
	btn.text = text
	btn.custom_minimum_size = Vector2(120, 32)
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		btn.icon = theme.get_icon(icon_name, "EditorIcons")
	return btn


func _set_preview_button(preview_mode: int, enabled: bool, pressed: bool) -> void:
	if not preview_buttons.has(preview_mode):
		return
	var btn: Button = preview_buttons[preview_mode]
	btn.disabled = not enabled
	btn.set_pressed_no_signal(pressed)


func _make_layer_row(layer_index: int, title: String, detail: String, poly_position: int, prev_poly_idx: int = -1, next_poly_idx: int = -1, blender_group_count: int = 0) -> Control:
	# The row itself is the interactive surface (select / rename / drag-reorder);
	# the inner HBox is mouse-transparent so events reach it across the full
	# width. Only the eye / delete Buttons keep their own input.
	var row := LayerRow.new()
	row.custom_minimum_size = Vector2(0, 46)
	row.setup(layer_index, poly_position >= 0, title)
	row.selected.connect(Callable(_host, "_on_layer_button_pressed").bind(layer_index))

	var inner := HBoxContainer.new()
	inner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	inner.add_theme_constant_override("separation", 6)
	inner.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(inner)

	var swatch := ColorRect.new()
	swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
	swatch.custom_minimum_size = Vector2(4, 46)
	if poly_position >= 0:
		swatch.color = EditSession.layer_outline_color(poly_position)
	else:
		# Distinct (desaturated) swatch per Blender layer so N of them read apart.
		var group: int = -layer_index - 1
		var c: Color = EditSession.layer_outline_color(group)
		swatch.color = Color.from_hsv(c.h, 0.30, 0.85, 0.9)
	inner.add_child(swatch)

	# Visibility toggle (editor-only show/hide).
	var hidden: bool = _session != null and _session.is_layer_hidden(layer_index)
	var eye := Button.new()
	eye.flat = true
	eye.toggle_mode = true
	eye.custom_minimum_size = Vector2(26, 46)
	eye.tooltip_text = "Hide layer in the editor" if not hidden else "Show layer in the editor"
	eye.set_pressed_no_signal(not hidden)
	var theme := EditorInterface.get_editor_theme()
	var eye_icon := "GuiVisibilityVisible" if not hidden else "GuiVisibilityHidden"
	if theme and theme.has_icon(eye_icon, "EditorIcons"):
		eye.icon = theme.get_icon(eye_icon, "EditorIcons")
	else:
		eye.text = "o" if not hidden else "-"
	eye.pressed.connect(Callable(_host, "_on_layer_visibility_toggled").bind(layer_index))
	inner.add_child(eye)

	var name_label := Label.new()
	name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name_label.text = "%s\n%s" % [title, detail]
	name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	name_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	name_label.custom_minimum_size = Vector2(150, 46)
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.add_theme_color_override("font_color", TEXT_BRIGHT)
	inner.add_child(name_label)

	# Inline rename: a hidden LineEdit swapped in on double-click of the row.
	var editor := LineEdit.new()
	editor.text = title
	editor.visible = false
	editor.custom_minimum_size = Vector2(150, 46)
	editor.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	editor.select_all_on_focus = true
	inner.add_child(editor)
	row.rename_requested.connect(_on_layer_rename_requested.bind(name_label, editor))
	editor.text_submitted.connect(_on_layer_rename_committed.bind(layer_index, editor, name_label))
	editor.focus_exited.connect(_on_layer_rename_canceled.bind(editor, name_label))

	if poly_position >= 0:
		row.reorder_dropped.connect(_on_layer_row_reorder_dropped.bind(layer_index))

	if _session != null and _session.active_layer_index == layer_index:
		row.set_active(true)

	# Up/Down reorder buttons (all layers).
	if poly_position >= 0:
		var order_box := VBoxContainer.new()
		order_box.add_theme_constant_override("separation", 0)
		var up_btn := Button.new()
		up_btn.flat = true
		up_btn.custom_minimum_size = Vector2(22, 22)
		up_btn.tooltip_text = "Move layer up"
		up_btn.disabled = prev_poly_idx < 0
		if theme and theme.has_icon("ArrowUp", "EditorIcons"):
			up_btn.icon = theme.get_icon("ArrowUp", "EditorIcons")
		else:
			up_btn.text = "▲"
		if prev_poly_idx >= 0:
			up_btn.pressed.connect(Callable(_host, "_on_layer_reorder_requested").bind(layer_index, prev_poly_idx, false))
		order_box.add_child(up_btn)
		var dn_btn := Button.new()
		dn_btn.flat = true
		dn_btn.custom_minimum_size = Vector2(22, 22)
		dn_btn.tooltip_text = "Move layer down"
		dn_btn.disabled = next_poly_idx < 0
		if theme and theme.has_icon("ArrowDown", "EditorIcons"):
			dn_btn.icon = theme.get_icon("ArrowDown", "EditorIcons")
		else:
			dn_btn.text = "▼"
		if next_poly_idx >= 0:
			dn_btn.pressed.connect(Callable(_host, "_on_layer_reorder_requested").bind(layer_index, next_poly_idx, true))
		order_box.add_child(dn_btn)
		inner.add_child(order_box)
	elif layer_index < 0 and blender_group_count > 1:
		var g: int = -layer_index - 1
		var order_box := VBoxContainer.new()
		order_box.add_theme_constant_override("separation", 0)
		var up_btn := Button.new()
		up_btn.flat = true
		up_btn.custom_minimum_size = Vector2(22, 22)
		up_btn.tooltip_text = "Move layer up"
		up_btn.disabled = g == 0
		if theme and theme.has_icon("ArrowUp", "EditorIcons"):
			up_btn.icon = theme.get_icon("ArrowUp", "EditorIcons")
		else:
			up_btn.text = "▲"
		if g > 0:
			up_btn.pressed.connect(Callable(_host, "_on_blender_layer_reorder_requested").bind(g, g - 1))
		order_box.add_child(up_btn)
		var dn_btn := Button.new()
		dn_btn.flat = true
		dn_btn.custom_minimum_size = Vector2(22, 22)
		dn_btn.tooltip_text = "Move layer down"
		dn_btn.disabled = g >= blender_group_count - 1
		if theme and theme.has_icon("ArrowDown", "EditorIcons"):
			dn_btn.icon = theme.get_icon("ArrowDown", "EditorIcons")
		else:
			dn_btn.text = "▼"
		if g < blender_group_count - 1:
			dn_btn.pressed.connect(Callable(_host, "_on_blender_layer_reorder_requested").bind(g, g + 1))
		order_box.add_child(dn_btn)
		inner.add_child(order_box)

	# Delete (every layer; the session refuses to remove the last Blender layer).
	var del := Button.new()
	del.tooltip_text = "Delete layer"
	del.custom_minimum_size = Vector2(28, 28)
	if theme and theme.has_icon("Remove", "EditorIcons"):
		del.icon = theme.get_icon("Remove", "EditorIcons")
	else:
		del.text = "x"
	del.pressed.connect(Callable(_host, "_on_layer_delete_pressed").bind(layer_index))
	inner.add_child(del)

	_layer_buttons[layer_index] = row
	return row


func _on_layer_rename_requested(name_label: Label, editor: LineEdit) -> void:
	name_label.visible = false
	editor.visible = true
	editor.grab_focus()
	editor.call_deferred("select_all")


func _on_layer_rename_committed(new_text: String, layer_index: int, editor: LineEdit, name_label: Label) -> void:
	editor.visible = false
	name_label.visible = true
	if _host != null:
		_host.call("_on_layer_rename_submitted", layer_index, new_text)


func _on_layer_rename_canceled(editor: LineEdit, name_label: Label) -> void:
	# Focus loss without submit reverts to the label (no rename).
	if editor.visible:
		editor.visible = false
		name_label.visible = true


func _on_layer_row_reorder_dropped(from_flat_idx: int, after: bool, target_layer_index: int) -> void:
	if from_flat_idx < 0 or from_flat_idx == target_layer_index:
		return
	if _host != null and _host.has_method("_on_layer_reorder_requested"):
		_host.call("_on_layer_reorder_requested", from_flat_idx, target_layer_index, after)


func _mini_action(text: String, handler: Callable, tooltip := "") -> Button:
	var btn := Button.new()
	btn.text = text
	btn.tooltip_text = tooltip
	btn.custom_minimum_size = Vector2(98, 28)
	btn.pressed.connect(handler)
	return btn


func _heading(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", TEXT_DIM)
	return l


func _muted_label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", TEXT_MUTE)
	return l


func _clear_children(parent: Node) -> void:
	for child in parent.get_children():
		parent.remove_child(child)
		child.queue_free()


func _add_metric(label: String, value: String) -> void:
	var k := Label.new()
	k.text = label
	k.add_theme_color_override("font_color", TEXT_MUTE)
	selection_metrics.add_child(k)
	var v := Label.new()
	v.text = value
	v.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	v.add_theme_color_override("font_color", TEXT_BRIGHT)
	selection_metrics.add_child(v)


func _selection_length_text() -> String:
	if _session == null or _session.edit_mode != MODE_EDGE:
		return "--"
	var pts: PackedVector2Array = _session.current_polygon()
	var total := 0.0
	for e in _session.selected_edges:
		if e < 0 or e >= _session.edge_count():
			continue
		var ep: Vector2i = _session.edge_endpoints(e)
		if ep.x >= 0 and ep.x < pts.size() and ep.y >= 0 and ep.y < pts.size():
			total += pts[ep.x].distance_to(pts[ep.y])
	return "%.1f px" % total


func _selection_avg_color_text() -> String:
	if _session == null:
		return "--"
	var verts: PackedInt32Array = _session.implied_vertex_set()
	if verts.is_empty():
		return "--"
	var colors: PackedColorArray = _session.current_vertex_colors()
	var sum := Color(0, 0, 0, 0)
	for v in verts:
		var c: Color = _session.current_default_color()
		if v >= 0 and v < colors.size():
			c = colors[v]
		sum += c
	var inv := 1.0 / float(verts.size())
	var avg := Color(sum.r * inv, sum.g * inv, sum.b * inv, sum.a * inv)
	return "#" + avg.to_html(false)


func _selection_locked_text() -> String:
	if _session == null or _session.edit_mode != MODE_VERTEX:
		return "--"
	var locked := 0
	for v in _session.selected_vertices:
		if _session.is_vertex_locked(v):
			locked += 1
	return "%d/%d" % [locked, _session.selected_vertices.size()]


func _color_icon(c: Color, size: int) -> Texture2D:
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	img.fill(c)
	return ImageTexture.create_from_image(img)
