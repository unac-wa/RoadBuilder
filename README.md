# RoadBuilder

RoadBuilder 是基于 Godot 4.7 的三维道路与车道编辑器，包含程序化道路网格和交通模拟。

主场景为 `scenes/main.tscn`。路网数据与拓扑位于 `scripts/core/road/`，网格生成位于 `scripts/mesh/road/`，交通模型位于 `scripts/sim/`，场景组装与编辑流程位于 `scripts/game/`，界面位于 `scripts/hud/`。场景地面当前为固定平面，道路纵断面高程单独建模。

文档从 [文档索引](docs/README.md) 开始。索引标注当前接口文档、规划方案、历史审计和论文参考资料。
