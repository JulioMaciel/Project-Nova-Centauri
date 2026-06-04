@tool
extends RefCounted

# Default keyboard shortcuts for the PolyPlus editor. Each entry:
#   action_id (StringName): unique key referenced from canvas dispatch and the registry JSON
#   label: human-readable name shown in the Shortcuts settings panel
#   category: grouping in the settings panel
#   key: Godot KEY_* constant (KEY_NONE = unbound)
#   mods: array of "ctrl" / "alt" / "shift" — empty for plain key
#
# Actions default to KEY_NONE (unbound) when there is no widely-expected
# binding for them — the user opts in via the Shortcuts settings panel.

const DEFAULTS: Dictionary = {
	# File
	"file_new":           {"label": "New",                   "category": "File",      "key": KEY_N,        "mods": ["ctrl"]},
	"open_shortcuts":     {"label": "Open Shortcuts Panel",  "category": "File",      "key": KEY_NONE,     "mods": []},
	"paste_reference":    {"label": "Paste Reference Image",   "category": "File",     "key": KEY_V,        "mods": ["ctrl"]},

	# Modes
	"mode_vertex":        {"label": "Vertex Mode",          "category": "Modes",     "key": KEY_1,        "mods": []},
	"mode_edge":          {"label": "Edge Mode",            "category": "Modes",     "key": KEY_2,        "mods": []},
	"mode_face":          {"label": "Face Mode",            "category": "Modes",     "key": KEY_3,        "mods": []},
	"mode_layer":         {"label": "Layer Mode",           "category": "Modes",     "key": KEY_4,        "mods": []},
	"toggle_inner_edges": {"label": "Toggle Inner Edges",   "category": "Modes",     "key": KEY_2,        "mods": ["alt"]},

	# Selection
	"select_all":           {"label": "Select All",            "category": "Selection", "key": KEY_A,        "mods": ["ctrl"]},
	"invert_selection":     {"label": "Invert Selection",      "category": "Selection", "key": KEY_I,        "mods": ["ctrl"]},
	"delete_selected":      {"label": "Delete Selected",       "category": "Selection", "key": KEY_DELETE,   "mods": []},
	"cancel":               {"label": "Cancel (Esc)",          "category": "Selection", "key": KEY_ESCAPE,   "mods": []},
	"select_linked":        {"label": "Select Linked at Hover","category": "Selection", "key": KEY_L,        "mods": []},
	"select_linked_expand": {"label": "Expand to Linked",      "category": "Selection", "key": KEY_L,        "mods": ["ctrl"]},

	# Edit
	"nudge_up":           {"label": "Nudge Up",             "category": "Edit",      "key": KEY_W,        "mods": []},
	"nudge_left":         {"label": "Nudge Left",           "category": "Edit",      "key": KEY_A,        "mods": []},
	"nudge_down":         {"label": "Nudge Down",           "category": "Edit",      "key": KEY_S,        "mods": []},
	"nudge_right":        {"label": "Nudge Right",          "category": "Edit",      "key": KEY_D,        "mods": []},
	"alt_nudge_up":       {"label": "Sub-pixel Nudge Up",   "category": "Edit",      "key": KEY_UP,       "mods": ["alt"]},
	"alt_nudge_down":     {"label": "Sub-pixel Nudge Down", "category": "Edit",      "key": KEY_DOWN,     "mods": ["alt"]},
	"alt_nudge_left":     {"label": "Sub-pixel Nudge Left", "category": "Edit",      "key": KEY_LEFT,     "mods": ["alt"]},
	"alt_nudge_right":    {"label": "Sub-pixel Nudge Right","category": "Edit",      "key": KEY_RIGHT,    "mods": ["alt"]},
	"snap_next":          {"label": "Snap Step Next",       "category": "Edit",      "key": KEY_HOME,     "mods": []},
	"snap_prev":          {"label": "Snap Step Previous",   "category": "Edit",      "key": KEY_END,      "mods": []},
	"lock_toggle":        {"label": "Toggle Lock on Selected","category": "Edit",    "key": KEY_NONE,     "mods": []},
	"merge_verts":        {"label": "Merge Vertices",       "category": "Edit",      "key": KEY_NONE,     "mods": []},
	"create_edge":        {"label": "Create Edge (Chord Split)","category": "Edit",  "key": KEY_NONE,     "mods": []},
	"subdivide_edges":    {"label": "Subdivide Selected Edges","category": "Edit",   "key": KEY_NONE,     "mods": []},
	"compact_verts":      {"label": "Compact Orphan Vertices","category": "Edit",   "key": KEY_NONE,     "mods": []},
	"triangle_cut":       {"label": "Triangle Cut",         "category": "Edit",      "key": KEY_NONE,     "mods": []},
	"split_verts":        {"label": "Split Vertices",       "category": "Edit",      "key": KEY_NONE,     "mods": []},
	"fill_tri_verts":     {"label": "Fill Triangle from Verts","category": "Edit",   "key": KEY_NONE,     "mods": []},
	"fill_tri_edges":     {"label": "Fill Triangle from Edges","category": "Edit",   "key": KEY_NONE,     "mods": []},
	"pair_verts":         {"label": "Pair Vertices",          "category": "Edit",    "key": KEY_NONE,     "mods": []},
	"detach_faces":       {"label": "Rip Faces",              "category": "Edit",    "key": KEY_NONE,     "mods": []},

	# View
	"recenter_view":      {"label": "Recenter View",        "category": "View",      "key": KEY_F,        "mods": []},
	"zoom_to_fit":        {"label": "Zoom to Fit Polygon",  "category": "View",      "key": KEY_F,        "mods": ["shift"]},

	# Toggles
	"toggle_mirror":         {"label": "Toggle Mirror Mode",      "category": "Toggles",   "key": KEY_NONE,     "mods": []},
	"toggle_test_seamless":  {"label": "Toggle Test Seamless",    "category": "Toggles",   "key": KEY_NONE,     "mods": []},
	"toggle_magnet":         {"label": "Toggle Vertex Magnet",    "category": "Toggles",   "key": KEY_NONE,     "mods": []},
	"toggle_absolute_snap":  {"label": "Toggle Absolute Snap",    "category": "Toggles",   "key": KEY_NONE,     "mods": []},
	"toggle_edge_insert":    {"label": "Toggle Insert on Edge",   "category": "Toggles",   "key": KEY_NONE,     "mods": []},

	# Layers
	"goto_blender_layer": {"label": "Switch to Blender Layer", "category": "Layers",   "key": KEY_NONE,     "mods": []},
	"new_polygon_layer":  {"label": "Add Polygon Layer",      "category": "Layers",    "key": KEY_NONE,     "mods": []},

	# Preview tools
	"preview_tri_poly":   {"label": "New Poly",             "category": "Tools",     "key": KEY_NONE,     "mods": []},
	"preview_tri":        {"label": "New Triangle",         "category": "Tools",     "key": KEY_T,        "mods": []},
	"preview_tri_e":      {"label": "Stitch Triangle",      "category": "Tools",     "key": KEY_Y,        "mods": []},
	"preview_cut":        {"label": "Cut Triangle",         "category": "Tools",     "key": KEY_X,        "mods": []},
	"preview_paint":      {"label": "Paint Cursor",         "category": "Tools",     "key": KEY_P,        "mods": []},
	"preview_paint_avg":  {"label": "Paint Average",        "category": "Tools",     "key": KEY_NONE,     "mods": []},
	"preview_subdivide":  {"label": "Subdivide Cursor",     "category": "Tools",     "key": KEY_NONE,     "mods": []},
}


const CATEGORY_ORDER: Array[String] = ["File", "Modes", "Selection", "Edit", "View", "Toggles", "Layers", "Tools"]
