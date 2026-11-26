# 过渡段虚线相位衔接修复

## Context

主人当前场景：路口 #16 是 deg-2 pass-through，接口两侧道路 #17(B 端, 退 12.0 m) 与 #18(A 端, 退 5.5 m)，接口标线里有一条新建标线 2-4 线。设置大退距后，两条路端面之间会生成很长的过渡带（trim = transition_length * 0.5 + slide），截图显示虚线在接口处节奏仍不连续。

已定位两个真实缺陷：

1. **实线短桩破坏接口相位**
   `_draw_dashed_boundary` 对每个 `DEGREE_PASS_THROUGH` 端都无条件叠画 1.2 m 实线短桩（`SOLID_STUB`），起点是路段端面。当端面恰好落在虚线“间隔”中时，短桩会在间隔里补出一小段实线，看起来就是“过渡段的头也是线段开头”。过渡带已经负责相位延续，此时短桩只有害处。

2. **过渡带只延续起点一侧的相位**
   `_draw_transition_mark` 只用 `from`（start_arm）的 `_road_dash_advance` 作为 `phase_start`。过渡带另一端（`to` 所在一侧）不会落在该路段的虚线上；退距越大过渡带越长，这一端的相位跳变越明显。主人说的“反之亦然”正是这一端。
   数学上：过渡带相位 `phase(s) = advance_from + sign * s`，要同时满足两端就必须让 `sign * k * L ≡ advance_to - advance_from (mod period)`。做法是在过渡带内部把周期/线段长度按 `k` 轻微缩放（`k` 一定在 `1 ± period/(2L)` 内），这样两端都严格对齐。

## 改动文件

只改 `scripts/road_mesh_builder.gd`。

### 1. 过渡带端不再画实线短桩

- `rebuild()` 中 `_build_edge_markings(eid, curve, white, yellow, orange, bus, bike)` 调用改为传入 `info`：
  `_build_edge_markings(eid, curve, info, white, yellow, orange, bus, bike)`
- `_build_edge_markings` 签名增加 `info: Dictionary[int, NodeInfo]`，ctx 增加两端标记：
  ```gdscript
  "seam_a": _seam_has_transition(info, curve.a),
  "seam_b": _seam_has_transition(info, curve.b),
  ```
- 新增：
  ```gdscript
  # @AI:FN <=_build_edge_markings ; true when this node paints a seam band over the joint
  func _seam_has_transition(info: Dictionary[int, NodeInfo], nid: int) -> bool:
  	var node: NodeInfo = info.get(nid)
  	return node != null and node.transition_length > 0.0
  ```
- `_paint_marking` 读取 `ctx["seam_a"]` / `ctx["seam_b"]` 并传给 `_draw_dashed_boundary`。
- `_draw_dashed_boundary` 末尾追加 `seam_a := false, seam_b := false` 参数（默认值不影响其它调用），短桩条件改为：
  ```gdscript
  if a_deg == DEGREE_PASS_THROUGH and not seam_a:
  if b_deg == DEGREE_PASS_THROUGH and not seam_b:
  ```
- 顶部 INVARIANT 注释同步改为“仅在无过渡带时补短桩”。

### 2. 过渡带两端相位都对齐

- `_draw_transition_mark`：
  - 由 `to` 的 `edge` / `at_a` / `slot` 用同一个 `_road_dash_advance` 算出 `phase_target`，并记 `phase_align`（两端 edge 都能取到才对齐）。
  - AUTO 行与 override 行都在调用 `_draw_transition_dashes` 前算 `scale`：
    ```gdscript
    var scale := _transition_phase_scale(phase_advance, phase_target, points, dash_len, dash_period, phase_sign, phase_align, from, to)
    ```
  - 缓存 `_transition_paints` 的逻辑不变。
- `_draw_transition_dashes` 增加 `scale` 参数：
  ```gdscript
  var phase_start := advance / scale
  if sign < 0.0:
  	draw_points = points.duplicate()
  	draw_points.reverse()
  	phase_start -= _polyline_length(points)
  _draw_dashed_polyline(painter, draw_points, width, dash_len / scale, dash_period / scale, MARK_Y, phase_start)
  ```
  （`scale == 1.0` 时与现有行为完全一致；`sign < 0` 的 `phase_start = advance / scale - L` 是同一公式的推广。）
- 新增两个辅助函数：
  ```gdscript
  # @AI:FN <=_draw_transition_mark ; phase scale that lands the seam on the far road's dash phase
  # @AI:INVARIANT 1.0 unless every dashed side shares the drawn spec
  func _transition_phase_scale(advance: float, target: float, points: Array[Vector3], dash_len: float, dash_period: float, sign: float, align: bool, from: Dictionary, to: Dictionary) -> float:
  	if not align or dash_len <= 0.0 or dash_period <= 0.0:
  		return 1.0
  	if float(from.get("dash_len", 0.0)) <= 0.0 and float(to.get("dash_len", 0.0)) <= 0.0:
  		return 1.0
  	if not _dash_spec_matches(from, dash_len, dash_period) or not _dash_spec_matches(to, dash_len, dash_period):
  		return 1.0
  	var length := _polyline_length(points)
  	if length < dash_period * 0.25:
  		return 1.0
  	var delta := target - advance
  	var cycles := roundf((sign * length - delta) / dash_period)
  	var scale := (delta + cycles * dash_period) / (sign * length)
  	if scale < 0.65 or scale > 1.55:
  		return 1.0
  	return scale


  # @AI:FN <=_transition_phase_scale ; a dashed side must share the seam spec, a solid side never blocks
  func _dash_spec_matches(spec: Dictionary, dash_len: float, dash_period: float) -> bool:
  	var side_len := float(spec.get("dash_len", 0.0))
  	if side_len <= 0.0:
  		return true
  	return absf(side_len - dash_len) <= TRANSITION_EPS and absf(float(spec.get("dash_period", 0.0)) - dash_period) <= TRANSITION_EPS
  ```

## 验证

1. headless 语法检查（无 SCRIPT ERROR / Parse Error）：
   ```
   & "G:\GodotOFv4.7.1.Net\Godot_v4.7.1-stable_mono_win64_console.exe" --headless --path "c:\Users\unac\Desktop\Road Engine\temp\temp_20261123_03\RoadBuilder" --quit-after 150 2>&1 | Select-String -Pattern "ERROR|SCRIPT|Parse|Invalid|Cannot" -Context 1,1
   ```
2. 场景复测：路口 #16，退距 12.0 / 5.5，接口标线 2-4 线。
   - 接口两侧虚线在端面处应为“线段对接间隔 / 间隔对接线段”，不得出现额外 1.2 m 短实线。
   - 过渡带内部线段/间隔仍保持 2-4 比例（`scale` 只做 ≤ ±(period/2L) 的微调）。
   - 过渡带两端都应与各自路段相位对齐。
