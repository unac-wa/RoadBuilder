# 交口专项优化与功能扩展方案

## 0. 实施状态（按本版口径）

- 已实施：交口判定重构、车道导向连线（数据层车道对接 + 编辑模式提示线 + 箭头联动）、右转渠化、待行区、交口页配置区、存档读档与撤销接线。
- 已删除：2D 示意图、自动按箭头匹配出口臂的导向线生成。
- 暂缓：中心行人安全岛（第 4.3、5.2 节中相关条目保留为后续范围，代码中未引入任何安全岛字段与几何）。
- 新增文件：`scripts/core/road/junction_design.gd`、`scripts/mesh/road/junction/road_mesh_junction_design.gd`。

## 1. 目标与范围

本方案覆盖四类工作：

1. 重构交口生成判定规则，消除"生成过程中异常合并其他道路段"的问题，保证交口边界识别精准、道路段归属严谨。
2. 新增车道导向连线（自动匹配出口臂，支持拖拽覆盖，箭头随连线自动生成）。
3. 新增右转车道渠化、直行/左转待行区、中心行人安全岛（三项均为纯手动配置，不参与自动生成判定）。
4. 为上述功能提供配套交互界面，并入现有"交口"属性页，与标线等配置区同级。

兼容要求：全部功能复用现有路网模型、脏标记、分帧重建、Worker 线程、存档读档与撤销链路，不得引入并行体系。

---

## 2. 现状问题定位

### 2.1 异常合并的四条触发路径

| 编号 | 位置 | 问题描述 |
| --- | --- | --- |
| P1 | `scripts/game/app/main.gd` `_build_click` | 每次建造前对整个路网执行 `weld_nearby(2.0, keep)`，与本次建造无关、彼此距离小于 2m 的节点也会被焊接，造成跨路段合并 |
| P2 | `scripts/core/road/road_topology.gd` `absorb_short_arms` / `absorb_inside_trim` | 焊接远端节点前不校验其度数，远端节点上挂载的其他道路会被一并并入本交口 |
| P3 | `scripts/core/road/road_graph.gd` `weld_node` | 迁移端点时若目标端点之间已存在连线，直接 `edges.erase`，真实路段被静默删除 |
| P4 | `scripts/core/road/road_topology.gd` `node_hits_on_leg` / `body_reach` | 以"修剪长度 + 圆角半径 + 手臂推算"作为交口捕获半径，新路仅擦过交口也会被吸附并复用该节点 |

### 2.2 边界与归属的次要问题

- `_build_crosswalks`、`_build_traffic` 未跳过 `arm.absorbed`，被吸收手臂仍会生成斑马线与信号灯，出现悬空标线。
- `prune_short_stubs` 以 12m 为阈值直接删除叶子残段，缺少"该残段是否为本次交口产生"的归属判定。

---

## 3. 判定规则重构

### 3.1 统一吸收守卫

在 `RoadTopology` 新增唯一守卫函数，所有焊接路径必须经过：

```gdscript
func _can_absorb(far: int, keep: PackedInt32Array) -> bool:
	if far < 0 or not graph.nodes.has(far):
		return false
	if keep.has(far):
		return false
	return graph.degree(far) <= 1
```

规则说明：

- 仅允许吸收"叶子残段"：远端节点度数为 1，且不属于本次建造的保留节点。
- 度数大于等于 2 的节点一律不焊，从根源上切断跨路段吞并。
- `absorb_short_arms` 与 `absorb_inside_trim` 中，若当前手臂不满足守卫，则跳过该手臂并在剩余手臂中继续寻找可吸收目标；全部不满足时直接返回，不做任何拓扑写操作。

### 3.2 焊接范围收敛

`RoadGraph.weld_nearby` 增加 `scope` 参数：

```gdscript
func weld_nearby(radius: float, keep: PackedInt32Array = [], scope: PackedInt32Array = []) -> void:
```

- `scope` 非空时，仅当节点对中至少一个节点属于 `scope` 才允许焊接。
- `scope` 为空时保持旧行为，仅用于显式的节点合并工具。
- `main.gd` 建造路径改为传入当前锚点作为范围，锚点为空时跳过全局焊接。

### 3.3 平行重复边保护

`weld_node` 改为"拒绝而非删除"：

- 迁移端点前先判断 `edge_between(other, to_id)`。
- 若已存在重复连线，或迁移会形成自环，直接拒绝本次焊接并返回，不删除任何既有路段。
- 由调用方（吸收流程）负责跳过该手臂，避免连锁丢路。

### 3.4 交口捕获半径收敛

`body_reach` 改为仅取真实沥青半宽：

```gdscript
func body_reach(node_id: int) -> float:
	if not graph.nodes.has(node_id):
		return AUTO_WELD_RADIUS
	var reach := AUTO_WELD_RADIUS
	if graph.degree(node_id) < 3:
		return reach
	for eid in graph.incident_edges(node_id):
		if graph.edges.has(eid):
			reach = maxf(reach, graph.edges[eid].width * 0.5)
	return reach
```

- 删除 `trim` 与 `_arm_reach` 两个放大项，穿透路面中心的新路仍可正确复用节点，擦边路径不再被吸附。
- `_inside_body`、`node_hits_on_leg`、`node_hits_on_curve` 共用该函数，行为保持一致。

### 3.5 归属守卫

- `NodeInfo` 增加 `arm_edges: PackedInt32Array`，在 `_collect_node_info` 排序后写入，用于快速判断某个边端是否属于本节点。
- 斑马线、信号灯、导向线、渠化、待行区、安全岛的生成循环统一跳过 `arm.absorbed`。
- `prune_short_stubs` 增加来源判定：仅当残段另一端为叶子节点，且该边端属于本次交口时才允许回收。

---

## 4. 新增功能模块

### 4.1 数据模型

新增 `scripts/core/road/junction_design.gd`：

```gdscript
class_name JunctionDesign
extends RefCounted

# @AI:tags=junction.design,guide,channelization,waiting.area,pedestrian.island

enum WaitKind {
	NONE,
	STRAIGHT,
	LEFT,
}

const CHANNEL_LANE_MIN := 3.0
const CHANNEL_LANE_MAX := 6.0
const CHANNEL_TAPER_MIN := 5.0
const CHANNEL_TAPER_MAX := 40.0
const CHANNEL_ISLAND_MIN := 0.5
const CHANNEL_ISLAND_MAX := 2.0
const WAIT_LENGTH_MIN := 3.0
const WAIT_LENGTH_MAX := 15.0
const ISLAND_LENGTH_MIN := 2.0
const ISLAND_LENGTH_MAX := 20.0
const ISLAND_WIDTH_MIN := 1.0
const ISLAND_WIDTH_MAX := 4.0

var guide_enabled := true
var guide_form := RoadEdge.MarkingForm.DASHED
var guide_color := RoadEdge.MarkingColor.WHITE
# @AI:SCHEMA channelization: edge_id:int -> Vector4(enabled, lane_width, taper_length, island_width)
var channelization: Dictionary[int, Vector4] = {}
# @AI:SCHEMA wait_areas: edge_id:int -> Vector3(kind, length, offset)
var wait_areas: Dictionary[int, Vector3] = {}
var island_enabled := false
var island_length := 6.0
var island_width := 2.0
var island_offset := 0.0
var island_corner := 1.2
var island_color := RoadEdge.MarkingColor.WHITE
# @AI:SCHEMA guide_overrides: Array[Vector4i], 行格式(in_edge, in_lane, out_edge, out_lane)
var guide_overrides: Array[Vector4i] = []
```

说明：

- 全部使用强类型与整数键，不使用字符串键。
- 参数在 `set` 入口统一钳制，非法值不会进入几何阶段。
- `guide_overrides` 为稀疏覆盖表，未命中的进口车道仍走自动匹配。

### 4.2 存储与联动

`RoadGraph` 新增：

```gdscript
var node_designs: Dictionary[int, JunctionDesign] = {}

func get_junction_design(nid: int) -> JunctionDesign
func set_junction_design(nid: int, design: JunctionDesign) -> void
func set_junction_guide_override(nid: int, in_edge: int, in_lane: int, out_edge: int, out_lane: int) -> void
```

- 写入口统一 `mark_node(nid)` 后 `changed.emit()`，沿用现有 0.2s 合并重建。
- 节点删除、道路删除、存档清空时同步清理，避免孤儿配置。
- 读档缺失字段时回退默认值，旧存档不受影响。

### 4.3 网格生成

新增 `scripts/mesh/road/junction/road_mesh_junction_design.gd`，继承环调整为：

```text
RoadMeshJunction -> RoadMeshJunctionDesign -> RoadMeshBuilder
```

在 `_build_intersection_surface` 末尾调用 `_build_junction_design(...)`，按以下顺序绘制：

1. 车道导向连线（white 层）
2. 右转渠化（asphalt + sidewalk + white）
3. 待行区（white 层）
4. 行人安全岛（sidewalk + white 层）

#### 车道导向连线（数据层）

- 定位：仅记录“进口车道 → 出口车道”的对接关系，写入 `JunctionDesign.guide_overrides`，供车流模拟读取，不绘制任何路面标线。
- 端点采集：每条非中央隔离带机动车道登记 `{edge, lane, pos, dir, in}`，`in` 为 true 表示驶入节点（进口），false 表示驶出节点（出口）。
- 连接规则：进口只能连出口，出口只能连进口，且两端不得属于同一手臂；方向相同或同臂一律不可连接。
- 适用范围：三臂及以上交口与 deg-2 过渡段均可连线，用于跨路段车道变更；过渡段只采集端点，不生成右转渠化与待行区。
- 多连接：同一进口车道可同时对接多条出口车道，`guide_overrides` 允许多行共用进口端点；同一对再次连接即删除。
- 连续连线：建立或删除一条后保留源球选中，可继续点击其他目标；右键、Esc、点击同一球或切换选中对象才退出源状态。
- 右键语义：源球选中时右键只退出该小球的选择，不退出导向编辑模式、不清除选中交口与属性检查器。
- 清除入口：车道导向区提供“清除导向连线”，一次删除本交口全部对接并把相关车道箭头恢复为自动。
- 箭头聚合：进口车道箭头按所有对接方向合并，直行+左转为 `LEFT_STRAIGHT`，左转+右转为 `LEFT_RIGHT`，其余组合同理；对接全部删除后回到 `AUTO`；三向及以上无对应图标时按主流向近似。
- 过渡段聚合：A 路段 → 过渡段 → B 路段时，几何夹角恒为直行，改为按每条对接的目标车道自身箭头聚合，例如车道 1 接到 B 的左转车道与直行车道，则 A 的车道 1 为 `LEFT_STRAIGHT`。
- 逆向传播：B 段车道箭头或对接变化后，沿过渡段向上游反推前一段进口车道的箭头，可连续传播多段；只经过 deg-2 过渡段，遇到度数大于 2 的交口立即停止；以 `(节点, 进口边, 进口车道)` 去重并加传播重入锁与步数上限，避免死循环。
- 交互：编辑模式下点击端点小球选中源球（蓝），可连接目标变绿、已连接目标变橙、其余转暗灰；再点目标球建立或删除对接，并同步进口车道箭头。
- 状态反馈：选中后 HUD 提示当前可执行的操作，右键或 Esc 取消源，切换到其他对象时自动清空。
- 提示线：仅在编辑模式显示三次贝塞尔曲线（控制柄取弦长 0.35 倍），已连接为青蓝、光标预览为黄色，退出编辑立即隐藏。

#### 右转渠化

- 触发条件：逐臂手动开启且该臂存在右转车道。
- 几何：沿右转车道外侧生成渠化沥青带，宽度取 `lane_width`，起始端按 `taper_length` 线性渐变；渠化带与主路之间生成导流岛，顶部沿用 `CURB_HEIGHT` 立面。
- 边界：渠化带外缘绘制白色缘线；交口尺寸不足时按实际可用长度等比缩短，低于最小长度则跳过并记录调试日志。

#### 待行区

- 触发条件：逐臂手动选择直行或左转。
- 几何：停止线前方沿行驶方向生成矩形区域，长度取 `length`，起点偏移取 `offset`，宽度覆盖对应方向的车道组。
- 渲染：外侧虚线边框加内侧虚线分隔，白色，虚线周期复用 `_dash_shape` 约定。

#### 行人安全岛

- 触发条件：手动开启。
- 几何：以交口中心为基准、沿主轴偏移 `island_offset` 放置圆角矩形人行道面，顶面 `CURB_HEIGHT`，四壁沿用 `_loft_curb_segment` 的立面逻辑。
- 渲染：顶面进入 `sidewalk` 层，外轮廓按 `island_color` 绘制白色或黄色缘线。
- 边界：安全岛不得超出 hull 内切范围，超出时按比例收缩；收缩后小于最小尺寸则跳过。

### 4.4 导向端点缓存与拖拽覆盖

- `PaintSink` 新增 `guide_points`：`nid -> Array[Dictionary]`，每条记录含 `edge`、`lane`、`pos`、`dir`。
- `RoadMeshBuilder.get_junction_guide_points(nid)` 供拾取与 gizmo 使用。
- 选中交口且导向编辑开启时，`SelectionPresenter` 为每个端点生成小球 gizmo。
- 拖拽流程：按下命中端点开始拖拽，释放命中另一端点则写入覆盖并同步箭头，释放到空白处取消。
- 箭头同步：按两端臂夹角推导 `Lane.Arrow`（直行 / 左转 / 右转 / 掉头 / 左右转），通过 `graph.set_lane_arrow` 写入进口车道。

---

## 5. 配套 UI

### 5.1 页面结构

并入现有"交口"页（`hud_junction_panel.gd`），新增四个与"路口细节"同级的折叠区，顺序如下：

1. 车道导向
2. 右转渠化
3. 待行区
4. 行人安全岛

每个折叠区复用 `_collapsible_section`，默认展开；无选中交口时整区清空并隐藏。

### 5.2 可视化预览区域

不提供 2D 示意图，预览以 3D 场景为准：

- 参数变化后经 `RoadGraph.changed` 触发合并重建，交口几何实时刷新。
- 导向线编辑模式下，3D 视图显示进口车道端点小球，拖拽即生成或改写连线。
- 端点缓存随 `mesh_rebuilt` 更新，按下编辑按钮后小球立即补齐。

### 5.3 控件与信号

| 折叠区 | 控件 | 信号 |
| --- | --- | --- |
| 车道导向 | 编辑导向按钮 | `junction_guide_edit_toggled` |
| 右转渠化 | 逐臂：勾选、车道宽、渐变长、导流岛宽 | `junction_channel_changed(edge, enabled, width, taper, island)` |
| 待行区 | 逐臂：类型下拉、长度、偏移 | `junction_wait_changed(edge, kind, length, offset)` |
| 行人安全岛 | 开关、长、宽、偏移、圆角、缘线颜色 | `junction_island_changed(field, value)` |

接线统一在 `main.gd:_connect_hud`，处理器写入 `JunctionDesign` 后交由 `RoadGraph` 发出 `changed`，不新增"应用"按钮，实现实时预览。

---

## 6. 存档、读档与撤销

- `road_state.gd` 的 `capture` / `apply_to` 增加 `node_designs` 深拷贝，写入版本字段。
- `graph_serializer.gd` 增加 `junction_designs` 数组，按节点 id 序列化全部字段。
- 旧存档缺失该字段时创建空表，读取路径不报错。
- 撤销栈沿用整体快照，无需额外合并规则。

---

## 7. 实施顺序与分工

| 阶段 | 范围 | 涉及文件 |
| --- | --- | --- |
| A | 判定规则重构与焊接守卫 | `road_topology.gd`、`road_graph.gd`、`main.gd`、`chain_builder.gd` |
| B | 数据模型、存储、四类网格生成 | `junction_design.gd`、`road_graph.gd`、`road_mesh_junction_design.gd`、`road_mesh_builder.gd`、`road_mesh_junction.gd` |
| C | 交口页配置区、拖拽连线、存档接线 | `hud_junction_panel.gd`、`selection_presenter.gd`、`main.gd`、`signal_router.gd`、`road_state.gd` |

顺序要求：A 完成后再执行 B，B 完成后再执行 C，避免同一文件被并发改写。

---

## 8. 验收标准

1. 连续建造、跨路口建造、T 形 / 十字 / 斜交建造各十次，不出现与本次建造无关的路段被合并、删除或位移。
2. 删除交口、再重建交口后，其余路段端面与标线不偏移。
3. 交口内导向线与车道箭头一致；拖拽覆盖后导向线与箭头同步更新，重启后保持。
4. 渠化、待行区、安全岛参数越界自动钳制；交口尺寸不足时跳过绘制且无报错。
5. 关口/开自动斑马线、红绿灯切换时无悬空标线。
6. 参数拖拽调节期间帧率稳定，重建仍受 5ms 分帧预算约束。
7. 存档、读档、撤销、重做后交口设计配置完全一致，旧存档可正常读取。

---

## 9. 风险与缓解

| 风险 | 缓解措施 |
| --- | --- |
| 焊接守卫收紧后残段不再被吸收，出现短残肢 | 保留 `absorb_inside_trim` 的真实修剪判定，仅去掉跨节点吞并；对残段给出调试日志 |
| 导向线在小交口内自交 | 贝塞尔控制柄按弦长比例限制，最小长度阈值以下跳过 |
| 安全岛与斑马线重叠 | 安全岛生成前检测与斑马线包围盒相交，冲突时收缩宽度 |
| 逐帧拖拽触发大量重建 | 复用现有 0.2s 合并重建与脏标记，仅在数值实际变化时写入 |
