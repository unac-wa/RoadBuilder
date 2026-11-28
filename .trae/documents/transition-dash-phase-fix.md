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

### 2. 过渡带按来路相位续画，规格绝不缩放

旧做法把 `dash_len` 和 `dash_period` 一起按 `phase_scale` 缩放：2-4 线的实段被拉成 1.3~3.0 m，显示残缺。
再后来改成“只让间隙吸收余量、闭合远端相位”：闭合会让整条过渡带的周期随长度离散跳变，滑移时子段会整段跳出带外再跳回（闪烁、偶发消失）。

现在只做相位平移，不改任何规格：

- `phase_advance = _road_dash_advance(from ...)`：来路在交界面的虚线相位；
- `sign > 0`（from 在 b 端）：从起点面按原相位正向画；
- `sign < 0`（from 在 a 端）：反向画，起点相位取 `advance - L`；
- 远端不再做闭合。过渡带只是在来路图案上继续铺，带尾被端面裁掉多少就是多少，因此每帧都是连续变化，不会整段消失。

代价：去路的虚线在自己的端面重新从相位 0 起画，接缝处可能被裁短一个间隔或让两段实线连成一段。要做到两端都严格对齐，必须把相位偏移传播到去路（跨边相位，链路式），那是另一套改动。

改动只在 `scripts/mesh/road_mesh_markings.gd`：

- `_draw_transition_mark` 只算 `phase_advance` / `phase_sign`，直接交给 `_draw_transition_dashes`。
- `_draw_transition_dashes(painter, points, width, dash_len, dash_period, advance, sign)`：规格原样，反向时起点为 `advance - L`。

## 验证

1. headless 语法检查（无 SCRIPT ERROR / Parse Error）：
   ```
   & "G:\GodotOFv4.7.1.Net\Godot_v4.7.1-stable_mono_win64_console.exe" --headless --path "c:\Users\unac\Desktop\Road Engine\temp\temp_20261123_03\RoadBuilder" --quit-after 120 2>&1 | Select-String -Pattern "ERROR|SCRIPT|Parse|Invalid|Cannot" -Context 1,1
   ```
2. 场景复测：路口 #16，退距 12.0 / 5.5，接口标线 2-4 线，来回拖滑移。
   - 滑移过程中过渡带的实段/间隔平滑移动，不再整段消失或闪烁。
   - 实段始终为 2 m，间隔始终为 4 m。


