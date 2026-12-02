# P0 / P2 细化执行单

## 0. 约定

- 任务号 `T-P0-n` / `T-P2-n`,按第 3 节顺序执行。
- 每项四要素:**现状 / 改动 / 契约 / 判据**。判据必须可观测。
- 路径相对 `res://`。只做列出的改动,不顺手重构。
- 行号对应当前版本,改动前先重读。
- **本阶段只交付框架**:接口签名 + 空实现 + 占位测试。算法(跟驰、变道、行人寻路、树木批绘制)一律留空,判据只验证"能编译、能加载、能断言"。

---

## 1. P0 地基加固

### T-P0-1 增量重建(脏集)

**现状**
[road_mesh_builder.gd](file:///c:/Users/unac/Desktop/Road%20Engine/temp/temp_20261123_03/RoadBuilder/scripts/mesh/road_mesh_builder.gd#L159-L181) 的 `_begin_rebuild` 每次把**全部**边/节点拷进 `_job_edges` / `_job_nodes`;改一条边的车道宽度也会全图重采样 + 全图重画标线。分帧已有(`REBUILD_BUDGET_USEC = 5000`,L88),缺的是**范围**。

**改动**
1. `core/road_graph.gd` 增脏集字段与 API:
   - `_dirty_edges: PackedInt32Array`、`_dirty_nodes: PackedInt32Array`、`_dirty_all := true`
   - `mark_edge(eid)`、`mark_node(nid)`、`mark_all()`
   - `take_dirty() -> Dictionary`,取出即清空
2. 写入口**逐步**迁移,先 4 个高频口:宽度参数、车道增删、单条标线、曲线控制点。未迁移处一律 `_dirty_all = true`,行为与现在完全一致(不做大爆炸改造)。
3. builder `_begin_rebuild` 改为读 `take_dirty()`:
   - `all` → 现有全量路径
   - 否则 `_job_edges = dirty 边`, `_job_nodes = dirty 节点 ∪ dirty 边两端节点`
4. 全局层(`_rebuild_custom_layer` / `_build_crosswalks`)仅当 `all`,或脏边命中自定义连线锚点时才跑。
5. 按边/节点缓存各层 `SurfaceBuilder` 产物,`upload` 时合成整层——`MeshLayer.upload` 是整层替换,不缓存就会丢掉干净边的几何。

**契约**

```gdscript
# 返回并清空:同一帧多次 changed 自动合并;空集视为 all
{ all: bool, edges: PackedInt32Array, nodes: PackedInt32Array }
```

**判据**
- 改一条边宽度,日志 `rebuilt edges=1..3 nodes=2`(相邻边一并重建:路口 trim 依赖每条臂宽)。
- 500 边场景拖动滑块,单帧耗时不超预算。
- 同一存档全量重建与增量重建截图一致。

---

### T-P0-2 拖动降级

**现状**
拖动已走分帧,但 8 个 phase 全跑(`EDGE_MARKINGS`→`GLOBAL_MARKINGS` 最贵),视觉跟随发闷。

**改动**
1. builder 增 `set_dragging(value: bool)`,由 game 层在拖拽开始/结束时调用(已有 `_drag_started` 状态可直接用)。
2. `dragging` 时 phase 序列在 `UPLOAD_BASE` 后直接 `_finish_rebuild()`,并置 `_restart_pending = true`,松手后补全。
3. 旧 mesh 保留到下一次 `upload`,不主动清空层。

**判据**
- 拖动中只有基面(沥青/人行道)更新,无标线闪烁。
- 松手后标线在一帧内补齐。
- 拖动 100 次后 `_edge_curves` 不残留已删除边。

---

### T-P0-3 存档版本与迁移

**现状**
[session_snapshot.gd](file:///c:/Users/unac/Desktop/Road%20Engine/temp/temp_20261123_03/RoadBuilder/scripts/game/session_snapshot.gd#L43-L75) 的 `to_dict` 无版本号;[save_slot.gd](file:///c:/Users/unac/Desktop/Road%20Engine/temp/temp_20261123_03/RoadBuilder/scripts/game/save_slot.gd#L80-L96) 的 `read` 直接 `from_dict`。任何字段改名都等于废档。

**改动**
1. `SessionSnapshot` 增 `const CURRENT_VERSION := 1`,`to_dict` 顶层加 `"version"`。
2. 增 `static func migrate(data: Dictionary, from_version: int) -> Dictionary`:逐级查表 `const MIGRATIONS := {}`,`while v < CURRENT_VERSION` 调用 `MIGRATIONS[v]`。
3. `SaveSlot.read`:
   - `var v := int(data.get("version", 1))` — 无版本视为 1
   - `v > CURRENT_VERSION` → `Log.warn` + 返回 `null`(不猜)
   - 其余先 `migrate` 再 `from_dict`
4. `SaveSlot.write` 的 section 增 `"version"`,列表页可显示。

**契约**

```gdscript
# 迁移函数只做结构变换,不读盘不写盘;输入输出都是纯 Dictionary
func _v1_to_v2(data: Dictionary) -> Dictionary
```

**判据**
- 手写一份无 `version` 的旧档可正常读入。
- 伪造 `version = 99` 被拒绝且不崩溃。
- 新档写入含 `version`,读回一致。

---

### T-P0-4 sim 层边界

**改动**
新增 `scripts/sim/`,按表落位。硬约束写进文件头注释。

| 目录 | 职责 | 允许依赖 |
| --- | --- | --- |
| `core/` | 路网数据、几何、信号数据模型 | 无 |
| `sim/` | 车道图、车辆、信号控制器、指标 | `core/` 只读 |
| `mesh/` | 渲染 | `core/`,sim 快照 |
| `game/` | 场景、FSM、HUD、存档 | 全部 |

**判据**
- `scripts/sim` 内搜不到 `mesh/`。
- `scripts/core` 内搜不到 `sim/`。
- sim 层对 `RoadGraph` 只调用读方法。

---

### T-P0-5 测试夹具

**现状**
[tests/test_logger.gd](file:///c:/Users/unac/Desktop/Road%20Engine/temp/temp_20261123_03/RoadBuilder/tests/test_logger.gd#L1-L40) 是 `SceneTree` 自测脚本,打印 `RESULT PASS`,退出码即结论。

**改动**
1. 新增 `tests/fixtures/network_fixture.gd`:纯函数生成十字 / T 字 / 环岛三套路网(`Dictionary` → `RoadState.from_dict`),不依赖场景。
2. 新增 `tests/test_snapshot_version.gd`(配合 T-P0-3)。

**运行**

```powershell
godot --headless --path . --script res://tests/test_snapshot_version.gd
```

**判据**
- 退出码 0 + `RESULT PASS`。
- 一次运行即通过,不重复跑;失败先定位再重跑。

---

### T-P0-6 sim 接口骨架

**目标**
只落文件、类名、方法签名与空实现,不做算法。完整清单见第 4 节。

**改动**
1. 按 4.3 表建 `scripts/sim/` 下的骨架文件。
2. 建 `tests/test_sim_skeleton.gd`:断言可加载、空槽复用、事件队列消费后清空、系统可空跑。
3. 每个骨架文件头写:
   `# @AI:SKELETON 空实现,签名变更必须同步 docs/PLAN_P0_P2.md 4.3`

**判据**
- `godot --headless --path . --script res://tests/test_sim_skeleton.gd` 退出码 0。
- 主场景启动无新增 `ERROR` 日志。
- `scripts/sim` 内无 `mesh/` 引用。

---

## 2. P2 信号控制

### T-P2-1 SignalPlan 数据模型

**现状**
[traffic_light_system.gd](file:///c:/Users/unac/Desktop/Road%20Engine/temp/temp_20261123_03/RoadBuilder/scripts/mesh/traffic_light_system.gd#L17-L22) 把 16s 两相位写成常量;[road_mesh_markings.gd](file:///c:/Users/unac/Desktop/Road%20Engine/temp/temp_20261123_03/RoadBuilder/scripts/mesh/road_mesh_markings.gd#L720-L741) 用 `spec.phase = i % 2` 按 arm 顺序硬分。

**改动**
新增 `scripts/core/signal_plan.gd`(纯数据 + 序列化,不含时钟)。

**契约**

```gdscript
node_id: int
offset: float                    # 周期内偏移,先存不算
phases: Array[Dictionary]        # {green: float, yellow: float, all_red: float, arms: PackedInt32Array}

func cycle_length() -> float
func phase_at(t: float) -> Dictionary   # {index: int, state: int}  state 与 SignalUnit.State 同序
func to_dict() -> Dictionary
static func from_dict(node_id: int, data: Dictionary) -> SignalPlan
func duplicate_plan() -> SignalPlan
```

**不变量**
- 至少 1 个相位;`green >= MIN_GREEN = 5.0`。
- `arms` 存的是 `NodeInfo.arms` 下标(已按角度排序,顺序稳定)。
- 每个 arm 至少出现在一个相位,否则 `from_dict` 补进首个相位。
- 相位时长上限 `MAX_GREEN = 120.0`。

**判据**
- 空字典 / 缺字段 / 越界下标均能构造出合法 plan。
- `cycle_length` 等于各相位 `green + yellow + all_red` 之和。

---

### T-P2-2 默认相位生成

**改动**
`SignalPlan.make_default(node: NodeInfo) -> SignalPlan`,按 arm 数与角度聚类:

| arm 数 | 默认 | 分组规则 |
| --- | --- | --- |
| 3 | 2 相位 | 夹角最小的两臂同组(主路),第三臂独占 |
| 4 | 2 相位 | 对向(角度差 ≈ 180°)同组 |
| ≥5 | 贪心 | 每次取与已选臂冲突最少的一臂入组,直到覆盖全部 |

参数:绿 25s、黄 3s、全红 2s。

**判据**
- 十字默认 2 相位,对向同组。
- T 字支路独占一个相位,且两组覆盖面完整。

---

### T-P2-3 冲突矩阵

**改动**
新增 `scripts/core/signal_conflict.gd`,`conflict(a, b) -> bool`,a/b 为 arm 下标。先按 arm 级判定,不依赖车道图:

| 组合 | 冲突 |
| --- | --- |
| 直-直(非对向) | 是 |
| 左转-直行 | 是 |
| 左转-左转 | 是 |
| 右转-对向左转 | 是 |
| 其余 | 否 |

转向由 arm 方向夹角判定(直行 ±30°,左/右按叉积符号)。

**契约**

```gdscript
# 返回同相位内的冲突对,空数组表示合法
static func phase_conflicts(node: NodeInfo, arms: PackedInt32Array) -> Array[Vector2i]
```

**判据**
- 十字 2 相位返回空。
- 四个 arm 塞进同一相位返回 3 对以上冲突。

---

### T-P2-4 SignalController

**改动**
新增 `scripts/sim/signal_controller.gd`。

**契约**

```gdscript
var _plans: Dictionary[int, SignalPlan] = {}
var _time := 0.0

func tick(delta: float) -> void
func state_for(node_id: int, arm_index: int) -> int     # 无 plan 返回 NONE
func set_plan(plan: SignalPlan) -> void
func remove_plan(node_id: int) -> void
func to_dict() -> Dictionary
func from_dict(data: Dictionary) -> void
```

- 只读 `core/`,不引用 `mesh/`。
- 车辆只调用 `state_for`,不自己算时间。

**判据**
单测逐毫秒校验绿末 / 黄末 / 全红末三个边界;`set_plan` 后同一帧 `state_for` 即生效。

---

### T-P2-5 表现层改造

**现状**
`TrafficLightSystem` 自跑时钟与相位;`SignalSpec.phase` 既是身份又是语义。

**改动**
1. `SignalSpec.phase` 改语义为 `phase_group`(同一 group 同色),无 plan 时仍回落 `i % 2`。
2. `TrafficLightSystem` 去掉自走时钟,新增 `apply_states(groups: PackedInt32Array)`,由 controller 每帧驱动。
3. `_can_reuse` 身份键保持 `(node_id, edge_id, phase_group)`,编辑几何只 `_update_pose`。

**判据**
- 改配时后灯色随 controller 变化。
- 改几何不重建灯节点(子节点数不变)。

---

### T-P2-6 HUD 配时面板

**改动**
选中路口 arm 时展开配时面板,复用 [junction_arm_row.gd](file:///c:/Users/unac/Desktop/Road%20Engine/temp/temp_20261123_03/RoadBuilder/scripts/hud/junction_arm_row.gd) 的编辑形态:

- 每相位一行:`绿 / 黄 / 全红` 拖拽数字(复用 `drag_number.gd`)+ 放行 arm 列表 + 删除
- 底部:`+ 相位`、`恢复默认`
- 冲突相位行标红(来自 T-P2-3)
- 信号 `signal_plan_changed(node_id, plan)` 由 `main.gd` 统一转交 controller 与 builder

**判据**
- 绿时长可调 5~120s,步长 1s,灯色同步。
- 收起面板不丢改动;重开显示当前值。

---

### T-P2-7 无信号路口让行

**改动**
`state_for` 返回 `NONE` 时走让行表:

1. 度数高的一方优先;
2. 同权先到先走(进入时间戳);
3. 右转让直行。

只做几何 + 时间戳判定,不做博弈与犹豫。

**判据**
四向同时到达不死锁,车辆在合理时间内全部通过。

---

### T-P2-8 存档接入

**改动**
1. `RoadState` 增 `signals: Dictionary[int, Dictionary]`,`to_dict` / `from_dict` 增段。
2. 归入 T-P0-3 的 `version = 2` 迁移:旧档补空表,读入时按 `NodeInfo` 生成默认 plan。

**判据**
- 带配时存档存读后逐字段一致。
- 旧档(version 1)读入不报错,路口拿到默认配时。

---

### T-P2-9 验收用例

| # | 用例 | 输入 | 期望 | 类型 |
| --- | --- | --- | --- | --- |
| 1 | 相位边界 | 绿 25/黄 3/全红 2 | 25.000s 转黄,28.000s 转红,30.000s 下一相位 | 单测 |
| 2 | 冲突检测 | 4 arm 同相位 | 返回冲突对 | 单测 |
| 3 | 默认配时 | 十字 / T 字 | 2 相位且对向同组 | 单测 |
| 4 | 配时即时生效 | 绿 10 → 30 | 当帧 `state_for` 变化 | 单测 |
| 5 | 存读一致 | 带配时档 | 字段一致 | 单测 |
| 6 | 十字等流量 | 200 车 | 无死锁,平均延误随周期单峰 | 场景 |
| 7 | 改配时可见 | HUD 拖绿条 | 灯色同步 | 场景 |

单测命令:`godot --headless --path . --script res://tests/test_signal.gd`

---

## 3. 执行顺序

```
T-P0-3 -> T-P0-4 -> T-P0-6 -> T-P0-5 -> T-P0-1 -> T-P0-2
      -> T-P2-1 -> T-P2-3 -> T-P2-2 -> T-P2-4
      -> T-P2-5 -> T-P2-6 -> T-P2-7 -> T-P2-8 -> T-P2-9
```

理由:版本与边界先落地,后续每一步都有回退位;骨架先于算法,便于先跑通链路;增量重建放在 P2 前,避免信号调试期被全量重建干扰;信号先数据后表现。

---

## 4. 实体形态与接口预留

### 4.1 三类实体,三种处理

| 维度 | 车辆 | 行人 | 树/灌木 |
| --- | --- | --- | --- |
| 数量 | 10³ | 10³ | 10⁴ |
| 每帧逻辑 | 有(跟驰/变道/信号) | 有(行走/等待/过街) | 无 |
| 状态复杂度 | 高(速度、路线、车道) | 中(路径、等待、状态) | 无(纯变换) |
| 交互对象 | 车、信号 | 车(过街)、行人相位 | 无 |
| 真实瓶颈 | 逻辑 tick | 过街交互 + 渲染 | 绘制调用 |
| 结论 | 列式数据 + 系统 | 列式数据 + 系统 | 分块 `MultiMesh` |

### 4.2 禁止清单

- 禁止每车 / 每人一个 `RefCounted` 或 `Node3D`。
- 禁止把车与行人放进同一个共享世界(同一套组件表);跨类交互只走事件队列。
- 禁止树逐 `Node3D`、逐 `set_instance_transform`;只允许脏块整块重传。
- 禁止 `sim/` 持有 `mesh/` 类型或节点引用。
- 禁止为了"以后可能要"提前抽象组件容器(archetype / 组件注册表)。

### 4.3 预留接口(只签名,不实现)

| 文件 | 职责 | 预留签名 | 本阶段实现 |
| --- | --- | --- | --- |
| `sim/vehicle_store.gd` | 车辆列存储 | `alloc() -> int` `release(id:int)` `count() -> int` `columns() -> Dictionary` | 空列 + 空槽复用 |
| `sim/pedestrian_store.gd` | 行人列存储 | 同上 | 空列 + 空槽复用 |
| `sim/entity_bus.gd` | 跨类事件队列 | `push(kind:int, payload:Dictionary)` `drain() -> Array[Dictionary]` | 立即消费即清空 |
| `sim/systems/follow_system.gd` | 跟驰 | `static func tick(store, lane_graph, dt:float, noise_std:float = 0.202, barriers:RefCounted = null)` `static func sample_driver(store, id:int, seed:int)` `static func neighbors(store, lane_id:int, s:float, skip_id:int = -1) -> Vector2i` | IDM 全量 + MA-IDM 残差(OU) + 停止线虚拟前车,见 `docs/IDM贝叶斯标定与随机项.md` |
| `sim/lane_graph.gd` | 车道拓扑编译 | `static func build(graph, curve_of:Callable) -> LaneGraph` `next_states(state:int) -> PackedInt64Array` `entry_lane(node:int, edge_id:int, from_slot:int) -> int` | 车道表 + 路口臂 + 转向状态机 |
| `sim/route_planner.gd` | 路段级寻路 | `plan(lanes:LaneGraph, from_lane:int, to_edge:int) -> int` `edges(route_id:int) -> PackedInt32Array` | 有界 Dijkstra + 转向/拥堵成本 + 路线缓存 |
| `sim/systems/change_system.gd` | 变道决策 | `static func tick(store, lanes:LaneGraph, routes:RoutePlanner, dt:float)` | 简化 MOBIL:安全 + 收益 + 靠右偏好 + 冷却 |
| `sim/systems/crossing_system.gd` | 停止线与信号屏障 | `setup(lanes:LaneGraph)` `tick(lanes:LaneGraph, signals:SignalController)` `barrier_for(lane_id:int) -> float` | 红灯硬停、黄灯软停,行人申请留待后续 |
| `sim/pedestrian_graph.gd` | 人行道图编译 | `static func build(graph:RoadGraph) -> Resource` | 返回空对象 |
| `mesh/tree_batch_layer.gd` | 树木分块批绘制 | `rebuild_chunk(cell:Vector2i, transforms:PackedFloat32Array)` `clear()` | 只存 buffer,不建节点 |

规则:
- `columns()` 返回列名到 `Packed*Array` 的映射,新增列只改本表,不改调用方。
- 所有系统函数是 `static`,不持有状态,可 headless 调用。
- 事件 `kind` 用 `enum` 集中定义在 `entity_bus.gd`,不散落字符串。

### 4.4 框架完成判据

- 所有骨架文件可被 `--headless` 加载,类可实例化,方法返回空结果不报错。
- `test_sim_skeleton.gd` 断言通过:`alloc/free` 复用空槽、`drain` 后队列为空、系统空跑不改数据。
- 主场景启动日志无新增 `ERROR`。
- 签名变更必须同步本表,不靠代码注释记忆。

### 4.5 本阶段明确不实现

- IDM / MOBIL 的具体公式与参数标定。
- 行人路径编译与过街真实判定。
- 树木批绘制、LOD、剔除。
- 任何与渲染、HUD 面板联动的功能实现。

---

## 5. 不做

- 不自研 A*、不做多路口绿波;`offset` 先存不算。
- 不做感应控制 / 自适应配时(留给 P4)。
- 不引入 ECS 框架,车辆与行人用列式数组 + `Packed*Array` 结构(见 4.1)。
- 不建车与行人共享的实体世界,跨类交互只走 `entity_bus.gd`(见 4.2)。
- 不改标线语义,标线只作为规则的显示与约束来源。
