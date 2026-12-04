# 交口分组化生成、判定与网格优化规格

## 0. 状态与目标

本规格对应三项改造：

1. 交口由“多段路焊成单个共享节点”改为“一臂一节点 + 逻辑交口组”，组中心按成员节点点云质心实时计算，各路段端点可独立编辑。
2. 交口成型判定改为显式阈值，连接小路时不得吸收、焊接或破坏既有交口成员。
3. 大夹角、匝道、右转渠化场景的网格生成改为“凸包 + 鼻端 + 动态裁剪”，避免圆角反转、折痕与结构磨损。

已确认的设计选择：

- 交口中心使用纯逻辑组，不新增共享中心节点。
- 旧存档读档时自动迁移为分组交口，迁移失败回退旧结构。
- 拆分后的各路段端点初始重合于原交点。
- 本次只做几何与判定，不新增车流控制行为。

## 1. 现状定位

| 位置 | 现状 |
| --- | --- |
| `scripts/core/road/road_topology.gd:split_for_junction` | 交叉处拆出一条路，两半共享一个新节点 |
| `scripts/core/road/road_topology.gd:absorb_short_arms` | 把附近叶子节点焊进交口节点，可能吞并其他路段 |
| `scripts/core/road/road_topology.gd:weld_nearby` | 每次建造前焊接半径内节点 |
| `scripts/mesh/road/road_mesh_builder.gd:_collect_node_info` | 以单个 `NodeInfo.pos` 收集所有手臂并计算修剪 |
| `scripts/mesh/road/road_mesh_junction.gd:_build_junction_loop` | 以节点中心做斜接角 + 二次圆角，大夹角时圆角反转 |
| `scripts/sim/lane_graph.gd:_build_ports` | 以图节点为端口桶，默认所有手臂共享同一节点 |
| `scripts/core/road/road_state.gd:node_designs` | 交口设计按节点 id 存储 |
| `scripts/game/app/view/selection_presenter.gd` | 交口选择、手臂行、斑马线行均按节点 id 与 `degree` 判定 |

## 2. 数据模型

### 2.1 JunctionGroup

新增 `scripts/core/road/junction_group.gd`。

```gdscript
class_name JunctionGroup
extends RefCounted

const MIN_MEMBERS := 3

enum Kind {
	INTERSECTION,
	MERGE,
	DIVERGE,
}

var id := -1
var rep := -1
var members: PackedInt32Array = PackedInt32Array()
var center := Vector3.ZERO
var kind := Kind.INTERSECTION
var legacy := false
```

- `members` 中每个节点只属于一条手臂边，物理度数为 1。
- 贯通道路在交口处拆成两条边，两半各有一个成员节点，不再共享节点。
- `rep` 是代表节点：旧存档迁移时保留原节点 id；新交口取首个创建的成员。现有 `node_designs`、`node_heights`、信号计划、UI 选择继续以 `rep` 为键。
- `center` 为成员节点位置的点云质心，任何成员移动后重算。

### 2.2 RoadGraph 新增接口

```gdscript
var junctions: Dictionary[int, JunctionGroup] = {}
var node_junction: Dictionary[int, int] = {}

func junction_of(nid: int) -> int
func junction_rep(nid: int) -> int
func junction_members(nid: int) -> PackedInt32Array
func junction_center(nid: int) -> Vector3
func junction_degree(nid: int) -> int
func junction_incident_edges(nid: int) -> PackedInt32Array
func is_junction_member(nid: int) -> bool
func create_junction(members: PackedInt32Array, kind: int = 0, rep: int = -1) -> int
func add_junction_member(jid: int, nid: int) -> bool
func remove_junction_member(jid: int, nid: int) -> void
func refresh_junction(jid: int) -> void
func prune_junction(jid: int) -> void
func migrate_legacy_junctions() -> int
```

约束：

- `junction_of` 对非成员返回 -1。
- `junction_degree` 对成员返回组成员数，对非成员返回物理度数。
- `move_node`、`set_node_height` 命中成员时，刷新组中心并标记整组脏。
- `remove_node`、`remove_edge_cascade` 命中成员时，先移出组；成员数低于 `MIN_MEMBERS` 时解散组。
- `weld_node` 默认拒绝焊接组内成员；新增可选参数 `allow_junction := false`，仅供显式合并工具使用。
- `weld_nearby` 跳过组内成员。

## 3. 一臂一节点拆分算法

### 3.1 拆分既有道路

`RoadTopology.junction_split_edge(edge_id, point, group := -1)` 返回：

```gdscript
# @AI:SCHEMA junction_split: group:int ; lower_node:int ; upper_node:int ; lower_edge:int ; upper_edge:int
```

步骤：

1. 复用 `_split_params` 校验拆分点。
2. 在原道路的拆分点创建两个独立节点 `lower_node`、`upper_node`，位置与高程相同。
3. 创建 `lower_edge = a -> lower_node` 与 `upper_edge = upper_node -> b`，继承原道路参数与曲线切线。
4. 删除原道路。
5. 若 `group == -1` 则新建组，否则加入既有组；两个新节点都成为成员。
6. 记录调试日志：边 id、两个节点 id、组 id、拆分点。

### 3.2 新道路的端点与穿越

`RoadTopology.junction_add_leg_nodes(point, group, pass_through)`：

- `pass_through == false`（T 形终点）：创建一个成员节点，作为新道路的终点。
- `pass_through == true`（穿越交口）：创建两个成员节点，分别作为新道路交口前、交口后的端点；两节点之间不建边。

### 3.3 链路构建

`ChainBuilder` 与 `main.gd:_curve_click` 的链路序列允许包含同组的两段成员节点：

- 相邻链路节点若同属一个交口组，`add_subdivided_edge` 直接跳过，不创建交口内部边。
- 交口前的边连接到 `before_node`，交口后的边从 `after_node` 开始。
- 交口内部的车道连接由 `LaneGraph` 在组级别生成，不依赖图边。

### 3.4 交口成型判定

新增 `JunctionConfig` 参数见第 4 节。新手臂加入既有组必须同时满足：

1. 手臂端点与组中心平面距离 ≤ `max_arm_half_width + capture_margin`。
2. 与组内每条既有手臂的方向夹角 ≥ `min_arm_angle_deg`。
3. 与最近既有手臂面的净距 ≥ `min_arm_gap`。
4. 端点若落在当前 hull 内，沿手臂方向吸附到 hull 边界；吸附后可见长度 < `short_stub_length` 时拒绝。
5. 加入后组成员数 ≥ `MIN_MEMBERS`，否则不解散旧组也不加入。

任一条件失败：不修改图，返回 -1，写入 `Log.warn`，包含组 id、手臂边、夹角、净距、失败原因。

## 4. 外置参数

新增 `scripts/core/road/junction_config.gd`，读取 `user://junction_config.cfg` 的 `[junction]` 段。所有值在 `set` 入口钳制。

| 键 | 默认 | 范围 | 含义 |
| --- | --- | --- | --- |
| `weld_radius` | 2.0 | 0.5..10.0 | 非交口端点焊接半径 |
| `capture_margin` | 1.0 | 0.0..10.0 | 交口捕获半径附加量 |
| `min_arm_angle_deg` | 25.0 | 5.0..90.0 | 两臂最小夹角 |
| `min_arm_gap` | 1.0 | 0.0..10.0 | 相邻臂面最小净距 |
| `short_stub_length` | 12.0 | 2.0..50.0 | 短残段判定 |
| `max_trim_ratio` | 0.45 | 0.1..0.8 | 单端最大修剪比例 |
| `corner_radius` | 3.0 | 0.0..20.0 | 圆角半径 |
| `large_angle_deg` | 120.0 | 90.0..179.0 | 大夹角阈值 |
| `nose_extension_ratio` | 0.5 | 0.0..2.0 | 鼻端外延比例 |
| `min_hull_area` | 0.5 | 0.0..100.0 | 交口面最小面积 |
| `migration_enabled` | true | bool | 旧档自动迁移 |
| `debug_log` | true | bool | 交口调试日志 |

接口：

```gdscript
static func load_from_disk() -> void
static func save_to_disk() -> void
static func to_dict() -> Dictionary
static func apply_dict(data: Dictionary) -> void
static func set_value(key: String, value: float) -> void
static func get_value(key: String) -> float
```

## 5. 网格生成

### 5.1 合成交口节点

`_collect_node_info` 在现有逐节点收集之外，为每个 `JunctionGroup` 生成一个合成 `NodeInfo`，键为 `rep`：

- `pos = group.center`，`elev = 成员高度均值`。
- `arms` 来自每个成员节点的唯一手臂边，排序仍按外向角。
- `ArmInfo` 新增 `origin: Vector3`（成员节点位置）与 `face_reach: float`（中心到端面的距离）。
- 组级 `trim[edge]` 存中心到端面的距离；成员节点自身的 `NodeInfo.trim[edge]` 存成员到端面的距离，供 `_sample_edge` 使用。
- 成员节点不再生成独立 hull、圆角带或死端标线；其道路面在组修剪处结束，缺口由组 hull 覆盖。

### 5.2 大夹角与鼻端

新增 `scripts/mesh/road/junction/junction_hull.gd`，纯函数：

```gdscript
static func arm_face_points(arms: Array[ArmInfo]) -> PackedVector3Array
static func convex_hull(points: PackedVector2Array) -> PackedVector2Array
static func is_simple(loop: PackedVector2Array) -> bool
static func nose_polygon(arm_a: ArmInfo, arm_b: ArmInfo, extension: float) -> PackedVector2Array
static func blend_height(point: Vector3, center_a: Vector3, height_a: float, center_b: Vector3, height_b: float) -> float
```

规则：

- 手臂端面四点进入凸包；凸包结果作为 hull 外壳的上界。
- 圆角仅在 `_corner_usable` 通过且圆角弧长 ≤ 可用修剪长度时生成。
- 圆角不可用时使用凸包直边，禁止反向圆角。
- 两臂夹角 ≥ `large_angle_deg` 或匝道分合流时启用鼻端：端面 + `nose_extension_ratio * max_width` 外延多边形。
- 鼻端高程按反距离加权：`z = (w_a * z_a + w_b * z_b) / (w_a + w_b)`，`w = 1 / (d + 1e-4)`。
- 裁剪距离：`d_clip = d_max + 0.5 * max_width`，再受 `max_trim_ratio * curve.total` 约束。
- hull 面积 < `min_hull_area` 或不是简单多边形时，回退凸包并记录日志。

### 5.3 MeshSnapshot

`MeshSnapshot` 增加组数据冻结：

```gdscript
var junctions: Dictionary[int, JunctionGroup] = {}
```

worker 只读；`_freeze_snapshot` 按 job 范围复制组成员、中心与 rep。

## 6. 车道图与模拟

`LaneGraph` 以 `rep` 作为端口键：

- `edge_end_key[edge] = Vector2i(key_a, key_b)`，成员端点映射到 `rep`。
- `_build_ports`、`_rebuild_node`、`_fill_lane_row`、`_other_node` 一律使用端点键，不直接使用物理节点。
- `node_pos[rep] = group.center`。
- 组内所有手臂进入同一端口桶，`_rebuild_node_links` 生成转向连接。
- 脏节点映射：`dirty node -> rep`；脏边映射为两端键。
- 信号、斑马线、导向线、渠化、待行区继续以 `rep` 为键，`graph.junction_rep(nid)` 负责归一。

## 7. 存档与迁移

`RoadState` 新增：

```gdscript
var junctions: Array[JunctionGroup] = []
```

`to_dict` 增加：

```text
junctions: [[jid, rep, kind, [member...], legacy], ...]
```

`from_dict`：

- 成员或 rep 不存在时丢弃该组。
- 组成员数 < `MIN_MEMBERS` 时丢弃。
- 旧存档没有 `junctions` 字段且 `migration_enabled` 为 true 时，调用 `graph.migrate_legacy_junctions()`。

迁移算法：

1. 遍历物理度数 ≥ 3 且不属于任何组的节点。
2. 保留原节点为 `rep`，加入第一个成员。
3. 对其余每条 incident edge：新建节点（同位置、同高程），把该边端点改到新节点，加入成员。
4. 创建组，`legacy = true`。
5. 写入日志：旧节点 id、组 id、成员数量、每条边 id。

`id_counters` 扩展为 `[next_node, next_edge, next_custom, next_junction]`；旧存档 3 项时第四项取 1。

## 8. UI 与编辑

- 选择成员节点时，`_selected_node` 归一到 `rep`，但保留被点中的成员 id 供拖拽。
- 选中交口时，为每个成员节点显示一个小球手柄；拖动小球只移动该成员节点，组中心、修剪、hull 实时刷新。
- 交口页的“连接 N 条道路”改用 `junction_degree(rep)`。
- 斑马线行、手臂行、导向线、渠化、待行区、信号均通过 `junction_rep` 归一。
- 删除交口时删除全部成员边与成员节点，并清空组。

## 9. 实施顺序与文件归属

| 阶段 | 内容 | 文件 |
| --- | --- | --- |
| A | JunctionGroup、JunctionConfig、Graph API、存档、迁移 | 新增 `junction_group.gd`、`junction_config.gd`；改 `road_graph.gd`、`road_state.gd` |
| B | 拆分算法、判定规则、链路适配 | `road_topology.gd`、`chain_builder.gd`、`main.gd`、`main_base.gd` |
| C | 合成交口节点、大夹角 hull、鼻端、快照 | `road_mesh_builder.gd`、`road_mesh_junction.gd`、`mesh_snapshot.gd`、新增 `junction_hull.gd` |
| D | 车道图、信号、UI、成员拖拽 | `lane_graph.gd`、`signal_controller.gd`、`signal_router.gd`、`selection_presenter.gd`、`hud_junction_panel.gd` |
| E | 文档、日志核对、测试 | `docs/junction_group_optimization.md`、`tests/` |

顺序执行，禁止两个阶段同时改写同一文件。

## 10. 验收标准

1. 十字、T 形、斜交各建造 10 次，交口组成员数等于手臂数，任一成员移动只改变对应手臂。
2. 在既有交口附近连接一条小路：夹角或净距不满足时拒绝且不改动既有成员；满足时新增成员，既有成员位置不变。
3. 大夹角匝道、右转渠化交口无圆角反转、无折痕、无三角面重叠；hull 为简单多边形。
4. 旧存档读入后自动迁移，存档往返后组成员、rep、设计、撤销/重做一致。
5. 参数越界自动钳制；关闭 `debug_log` 后无交口调试日志。
6. `test_lane_graph.gd`、`test_crossing_system.gd`、`test_snapshot_version.gd`、`test_undo_history.gd` 全部通过。

## 11. 调试日志约定

- 统一使用现有 `Log`：`Log.info/debug/warn`，系统名 `junction`。
- 建组、迁移、加入成员、拒绝加入、hull 回退、鼻端启用、组解散均记录。
- 日志字段顺序固定：`group=<id> rep=<id> members=<n> arm=edge:<id> angle=<deg> gap=<m> reason=<code>`。
- `debug_log=false` 时只保留 `warn` 与 `info` 级建组/迁移摘要。

## 12. 实际落地说明（A-D 阶段）

### 12.1 建造流程：先旧法成型，再炸开成组

建造阶段仍沿用原来的“单节点求交”手术（`split_for_junction`、`junction_add_leg_node` 等），一次左键链结束前由 `main.gd:_settle_junction_groups()` 调用 `graph.explode_pending_junctions()`：

1. 只处理不属于任何组、物理度数 ≥ 3 的普通节点。
2. `rep` 保留原节点 id 与第一条手臂，因此 `node_designs`、`node_heights`、信号计划、旧存档引用全部继续有效。
3. 其余每条手臂新建一个同位置、同高程的成员节点，并把该边端点改到新成员上。
4. 成员初始完全重合，组中心即原交点，画面上不产生位移。
5. `legacy=true` 仅用于旧档迁移，手工建造的组为 `false`。

这样 A/B 阶段无需改动原拓扑算法，既有交口（已有组）由捕获规则保护：`weld_node` 默认拒绝成员、`weld_nearby` 跳过成员、`add_edge` 拒绝同组两端、`prune/absorb` 命中成员直接返回。

### 12.2 车道图与信号

- `LaneGraph` 的端口键改为 `rep`：`edge_nodes[edge] = Vector2i(key_a, key_b)`，`key = graph.junction_rep(物理端点)`。
- 组内所有成员手臂进入同一端口桶，`_rebuild_node_links` 在组级别生成转向连接；`node_pos[rep] = group.center`。
- 外向角仍按物理端点计算，所以每个成员手臂保留真实朝向，端口排序与网格一致。
- 脏节点先映射到 `rep`，并补入被改键边的旧键；若某个脏键存在“既不在旧桶也不在补丁曲线”的手臂，增量直接回退全量，避免漏臂。
- 信号计划、斑马线、导向线、渠化、待行区继续以 `rep` 为键，`sim_world._rebuild_signals` 遍历 `lanes.ports` 自动跟随组。

### 12.3 选择与编辑

- 点选任意成员统一归一到 `rep`；HUD 的交口页、“连接 N 条道路”、手臂行、斑马线行均由 `junction_incident_edges(rep)` / `junction_degree(rep)` 生成。
- 节点标记显示在 `junction_center(rep)`；拖动节点标记调用 `graph.move_junction(jid, delta)`，所有成员同步平移，交口形状不变。
- 选中交口后，每个成员节点显示一个小球手柄；拖动小球只移动该成员（`graph.move_node(member, ...)`），对应手臂独立变形。
- 删除交口（Delete 键或删除工具命中成员）调用 `graph.remove_junction(jid)`，删除全部成员边与成员节点并清空组。
- `builder.get_arm_face(rep, eid)` 已支持组：按 `ArmInfo.origin/at_a` 找到成员端点，端面仍贴合绘制面。

### 12.4 外置参数

参数文件：`user://junction_config.cfg`（Windows 下为 `%APPDATA%\Godot\app_userdata\<项目名>\junction_config.cfg`），仅 `[junction]` 段：

```ini
[junction]
weld_radius=2.0
capture_margin=1.0
min_arm_angle_deg=25.0
min_arm_gap=1.0
short_stub_length=12.0
max_trim_ratio=0.45
corner_radius=3.0
large_angle_deg=120.0
nose_extension_ratio=0.5
min_hull_area=0.5
migration_enabled=true
debug_log=true
```

- 缺文件时使用默认值，不写盘；未知键忽略并 `Log.warn`。
- 所有数值在 `JunctionConfig.set_value` 入口按 `RANGES` 钳制，NaN/Inf 取下界。
- 运行时也可调用 `JunctionConfig.set_value(key, value)` / `get_value(key)`，改完调用 `save_to_disk()` 持久化。

### 12.5 调试日志示例

```text
[junction] create_junction   | group=3 rep=22 members=4 kind=0
[junction] explode_junction_node | group=3 rep=22 members=4 arms=[23, 54, 59] legacy=false
[junction] add_junction_member   | group=3 rep=22 members=5 node=148
[junction] prune_junction    | group=3 rep=22 members=2 reason=dissolve
[junction] remove_junction   | group=3 rep=22 edges=4 nodes=4
```

跨阶段排查时按 `group=<id>` 过滤即可串起建组、加臂、迁移、解散全过程。

### 12.6 测试现状

- `tests/test_lane_graph.gd`：ALL PASS（含端口键 / 增量等价）。
- `tests/test_crossing_system.gd`：ALL PASS。
- `tests/test_undo_history.gd`：需按场景运行 `godot --headless --path . res://tests/test_undo_history.tscn`，ALL PASS。
- `tests/test_snapshot_version.gd`：其依赖链含 `session_snapshot.gd` 的 `Log` 自动加载，`--script` 模式不加载 autoload，属于既有环境限制；如需执行应改为场景方式运行。

