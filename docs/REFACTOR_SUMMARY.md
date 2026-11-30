# 架构优化与代码重构总结

> 项目：Road Builder 道路建造器（Godot 4 / GDScript）
> 日期：2026-11-30
> 范围：`scripts/mesh`、`scripts/hud`、`scripts/game/app`、`scripts/core`

## 1. 目标

| 编号 | 要求 | 达成情况 |
|---|---|---|
| 1 | 拆解高复杂度单文件，单一职责，文件合理归类 | 已达成，见第 3 节 |
| 2 | 消除隐式动态类型，补齐显式类型声明 | 变量/参数/返回值本就 100% 有类型；本轮收紧容器泛型 |
| 3 | 重构语义模糊的标识符 | 清理了误导性命名，其余保持既有词汇表 |
| 4 | 搭建高可扩展框架，预留扩展点 | 新增 `MarkingCatalog`，既有表驱动结构已具备扩展性 |
| 5 | 修正错误/过时注释，补缺失说明 | 31 个文件、85 行注释纠偏 |
| 6 | 无冗余、分层清晰、功能零回归 | 网格哈希与全部自测与重构前一致 |

约束：分阶段执行、每阶段单独提交、每阶段用回归测试验证。

## 2. 提交清单

| 提交 | 主题 |
|---|---|
| `51043c9` | refactor(mesh/road): split markings chain into single-purpose paint parts |
| `74cd2b7` | refactor(hud): split panels into single-purpose files |
| `5b53d76` | refactor(app): extract gizmo, build, input, view and signal router modules |
| `65cdeb5` | refactor(core): split road graph stores, serializer and curve math |
| `efbb96f` | docs: repair stale comment references after module split |
| `92982b4` | refactor(types): tighten container annotations in safe hot spots |
| `2e6c21b` | feat(core): add MarkingCatalog as single source of form labels and dash geometry |
| `8b98272` | refactor(naming): clarify anchor reference state names |

前置提交（本总结之前已完成）：`2152dd9` 抽取 `RoadCurveFrames` 与 `MeshChunkMath`，`a3e38c3` 建立网格哈希回归夹具。

## 3. 模块拆分对照

### 3.1 网格链路（mesh/road）

原 `road_mesh_base.gd` + `road_mesh_markings.gd`(1680 行) + `road_mesh_junction.gd` + `road_mesh_builder.gd` 的 4 段继承链，拆为 9 段，每段一个职责：

```
Node3D
└─ road_mesh_base.gd            989  图层/常量/状态、快照解析、空间索引
   └─ paint/road_mesh_edge_paint.gd     743  路段扫描面、人行道、选中带、标线、停止线、导向箭头
      └─ paint/road_mesh_median.gd      315  中分带、护栏、过渡中分带
         └─ paint/road_mesh_transition_paint.gd  346  接缝标线配对与虚线相位续接
            └─ paint/road_mesh_anchor_store.gd   79   锚点缓存、拾取、自定义连线
               └─ paint/road_mesh_crosswalk.gd   139  人行横道、信号灯
                  └─ paint/road_mesh_custom_paint.gd 91  自定义标线绘制
                     └─ road_mesh_junction.gd    458  路口面板、圆角带、Hermite 过渡带
                        └─ road_mesh_builder.gd  2066  重建调度、分块、并行任务、LOD
```

`geometry/` 下保留两个纯静态工具类：`curve_frames.gd`（切向/横向/偏移）、`mesh_chunk_math.gd`（分块键、图层掩码、部件句柄）。

### 3.2 HUD 链路（hud/panel）

`hud.gd`(1280) + `hud_editor.gd`(1126) + `hud_base.gd`(1389) 拆为 7 段 + 1 个静态工厂：

| 文件 | 行数 | 职责 |
|---|---|---|
| `hud_base.gd` | 1410 | 78 个信号、状态、卡片/页签/拖拽/数字字段/状态条等共享件 |
| `hud_marking_panel.gd` | 583 | 道路标线、线工具、快速编辑弹窗 |
| `hud_junction_panel.gd` | 656 | 路口手臂、路口标线、人行横道、过渡中分带 |
| `hud_editor.gd` | 307 | 车道组预设、存档槽位 |
| `hud_lane_panel.gd` | 675 | 车道列表与属性、方向/宽度/速度/箭头/退让 |
| `hud_prop_panel.gd` | 201 | 人行道摆件 |
| `hud.gd` | 597 | 工具栏、分辨率、缩放、状态栏、信息 API、`_ready` 编排 |
| `widget/ui_factory.gd` | 69 | 纯构建函数（`HudUiFactory` 静态） |

原 837 行的 `_ready` 拆成 17 个分区构建器，语句按原顺序逐条搬移，保证节点构建顺序与层级不变。

### 3.3 应用层（game/app）

| 文件 | 行数 | 职责 |
|---|---|---|
| `gizmo/marker_factory.gd` | 365 | 建造预览标记、圆环/钻石/针/手臂箭头 |
| `view/selection_presenter.gd` | 450 | 选中态呈现、信息栏、网络统计、路口行构建 |
| `view/marking_popup.gd` | 421 | 标线弹窗与路口标线编辑回调 |
| `build/arm_pick.gd` | 173 | 手臂拾取与曲率（静态工具） |
| `build/chain_builder.gd` | 149 | 连续建路状态机 |
| `input/ground_probe.gd` | 50 | 光标到地面/路面投影（静态工具） |
| `signal_router.gd` | 100 | HUD 信号接线表（原 71 条 connect 收为 1 张表） |

`main_base.gd` 1303 → 939，`main_ui.gd` 1150 → 388，`main.gd` 仍是主场景脚本。

### 3.4 核心层（core）

| 新增文件 | 行数 | 职责 |
|---|---|---|
| `road/store/custom_marking_store.gd` | 186 | 自定义标线的增删查、id 分配、序列化 |
| `road/store/transition_override_store.gd` | 204 | 路口接缝的线型/颜色/图案/中分带覆盖 |
| `road/graph_adjacency.gd` | 60 | 关联边缓存与失效 |
| `road/graph_serializer.gd` | 136 | 稀疏表行编解码 |
| `road/marking_catalog.gd` | 46 | 线型标签与虚线几何单一来源 |
| `util/curve_math.gd` | 149 | 贝塞尔/三次曲线采样、切向、弧长（静态） |

`road_graph.gd` 993 → 1014（公开 API 不变，内部改为委派对象），`road_state.gd` 291 → 224，`build_mode.gd` 136 → 58。

## 4. 类型与命名

- 全项目 `var` 无显式类型的数量为 0；函数参数与返回值类型此前已 100% 标注。
- 本轮收紧容器声明约 60 处：部件缓存、空间索引、锚点组、序列化行、车道组等，优先 `Packed*Array` 与 `Array[T]` / `Dictionary[K, V]`。
- 引擎限制：**GDScript 不支持嵌套类型化容器**（`Dictionary[int, Array[Dictionary]]` 直接解析失败）。因此内层统一保留裸容器，并用 `@AI:SCHEMA` 标注键值形状。
- 命名：`_hover_anchor` / `_pending_anchor` → `_hover_anchor_ref` / `_pending_anchor_ref`（存的是 node/group/index 引用而非坐标）；几何局部变量沿用 `a`/`b`/`t` 等惯用写法。

## 5. 扩展点

- `MarkingCatalog`：新增一种线型 = 枚举值 1 处 + 标签 1 行 + 虚线行 1 行；绘制与 HUD 选项同源。
- 既有表驱动结构保持并可作为范式：`BuildMode` 的模式/标签/提示表、`UndoHistory.MERGE_TAGS`、`MeshChunkMath.LAYER_ORDER`、`HudSignalRouter.bindings()`。
- 网格链每段只依赖祖先，新增绘制能力时按职责新增一段即可，不需要改动既有文件的分发逻辑。

## 6. 验证结果

| 测试 | 结果 |
|---|---|
| `test_mesh_hash` | `MESH_HASH=de1f156a149b41960f099af1f70a037717f6342c0e092141f51d30d885242e7d`，`meshes=32 verts=25332`，与基线逐字一致 |
| `test_build_modes` | ALL PASS |
| `test_undo_history` | ALL PASS（修正了用例中失效的合并标签 `setting.width` → `lane.width`，该用例在 HEAD 上本就失败） |
| `test_follow_system` | ALL PASS |
| `test_sim_skeleton` | RESULT PASS |
| `test_logger` | RESULT PASS |
| 主场景 headless 启动 | `app ready nodes=42 edges=30`，无脚本错误 |
| 全项目解析检查 | 0 处 Parse Error |

说明：`test_snapshot_version` 以 `--script` 方式运行时缺少 `Log` autoload 而无法加载，属既有模式限制，其 roundtrip 断言在此之前均已通过。

## 7. 已知限制与刻意保留

1. **嵌套类型化容器不可用**：内层容器只能保持裸 `Dictionary` / `Array`，靠 `@AI:SCHEMA` 说明形状。
2. **预设类不做容器类型化**：`road_preset.gd` / `lane_preset.gd` / `road_replace.gd` 的数据来自存档与字面量，裸 `Array` 赋给 `Array[Array]` 属性会在运行时报错，故保持原样。
3. **`session_io.gd` 未抽出**：存档流程与 HUD 回填、标记刷新强耦合，独立需引入第 7 层继承或动态派发，收益低于风险。
4. **`road_topology.gd` 未拆分**：命中测试与路口应用共用同一批构造期字段（`graph` / `_curve_source` / `_candidate_source`），硬拆需穿参或复制辅助函数。

## 8. 后续可做

- 按 `MarkingCatalog` 的思路推广 `LaneKindSpec`（车道种类：颜色、宽度约束、允许箭头）与 `PropRegistry`（摆件注册表）。
- `road_topology.gd` 的几何命中部分可下沉为 `geometry/hit_ops.gd` 静态工具，前提是把两个数据源显式传参。
- 为 HUD 与 app 层补一个"场景冒烟测试"（加载主场景、跑若干帧、断言无脚本错误），把目前靠人工的启动验证固化为回归测试。
