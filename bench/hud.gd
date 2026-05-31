@tool
extends CanvasLayer
class_name BenchHud

# On-screen perf readout. Owns all Performance-monitor reads + formatting; the
# harness pushes a small context dict (mode, counts, zoom) each frame. The
# `read_metrics()` static is shared with the automated sweep so the CSV and the
# HUD report identical numbers.

var _label: Label
var _ctx := {}


func _ready() -> void:
	layer = 128
	var panel := ColorRect.new()
	panel.color = Color(0, 0, 0, 0.55)
	panel.position = Vector2(8, 8)
	panel.size = Vector2(440, 300)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(panel)

	_label = Label.new()
	_label.position = Vector2(16, 14)
	_label.add_theme_font_size_override("font_size", 14)
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_label)


# Called by the harness each frame with run context.
func update_context(ctx: Dictionary) -> void:
	_ctx = ctx


func _process(_dt: float) -> void:
	if _label == null:
		return
	var m := read_metrics()
	var lines := PackedStringArray()
	lines.append("MODE  [1-5]     : %s" % _ctx.get("mode_name", "-"))
	lines.append("renderer        : %s" % _ctx.get("renderer", "-"))
	lines.append("instances        : %s  (per layer)" % _fmt_int(_ctx.get("per_layer", 0)))
	lines.append("total instances  : %s" % _fmt_int(_ctx.get("total", 0)))
	lines.append("art types/layers : %d / %d" % [_ctx.get("art_types", 0), _ctx.get("layers", 0)])
	lines.append("")
	lines.append("FPS              : %d" % m.fps)
	lines.append("frame            : %.2f ms" % m.frame_ms)
	lines.append("draw calls       : %s" % _fmt_int(m.draw_calls))
	lines.append("primitives (tris): %s" % _fmt_int(m.primitives))
	lines.append("video mem        : %.1f MB" % (m.video_mem / 1048576.0))
	lines.append("texture mem      : %.1f MB" % (m.texture_mem / 1048576.0))
	lines.append("")
	lines.append("zoom             : %.3f x" % _ctx.get("zoom", 1.0))
	lines.append("eff. tile px     : %.1f  (sub-pixel < ~6)" % _ctx.get("tile_px", 0.0))
	if _ctx.has("note"):
		lines.append("layers           : %s" % str(_ctx["note"]))
	lines.append("")
	lines.append("1-5 mode  [ ] count  zoom wheel/+-  F=full sweep")
	lines.append("world: T G H C layers  M move  , . count  V=world sweep")
	lines.append("characters(5): [ ] pawn count  (eyes animate live)")
	_label.text = "\n".join(lines)


# Single source of truth for the perf numbers; reused by the sweep CSV.
static func read_metrics() -> Dictionary:
	var fps := Performance.get_monitor(Performance.TIME_FPS)
	return {
		"fps": int(fps),
		"frame_ms": 1000.0 / maxf(1.0, fps),
		"draw_calls": int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
		"primitives": int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
		"video_mem": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED),
		"texture_mem": Performance.get_monitor(Performance.RENDER_TEXTURE_MEM_USED),
	}


static func _fmt_int(v: int) -> String:
	var s := str(absi(v))
	var out := ""
	var c := 0
	for i in range(s.length() - 1, -1, -1):
		out = s[i] + out
		c += 1
		if c % 3 == 0 and i > 0:
			out = "," + out
	return ("-" if v < 0 else "") + out
