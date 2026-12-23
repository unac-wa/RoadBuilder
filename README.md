# RoadBuilder

Warning: most of the project have been completed by AI(GPT & DS). If you hate AI, please think twice before trying it.

简体中文 | [English](README.en.md)

RoadBuilder 是基于 Godot 4.7 的三维道路与车道编辑器，包含程序化道路网格和交通模拟。

## 开始使用

1. 安装 Godot 4.7，并克隆或下载本仓库。
2. 在 Godot 项目管理器中导入根目录下的 `project.godot`，等待资源导入完成。
3. 运行项目（F5）；主场景为 `scenes/main.tscn`。

项目目前使用固定平面作为地面，道路纵断面高程单独建模。详细操作请参阅 [UI 交互与数据解耦规格](docs/01_architecture/UI交互与数据解耦规格.md)。

## 项目结构

| 路径 | 内容 |
| --- | --- |
| `scripts/core/road/` | 路网数据与拓扑 |
| `scripts/mesh/road/` | 道路网格生成 |
| `scripts/sim/` | 交通模型 |
| `scripts/game/` | 场景组装与编辑流程 |
| `scripts/hud/` | 用户界面 |
| `tests/` | 测试脚本和场景 |

[文档索引](docs/README.md) 区分当前接口、规划方案、历史记录和参考资料；大部分技术文档目前使用中文。

## 参与贡献

欢迎使用中文或英文提交问题和拉取请求。请先阅读 [贡献指南](CONTRIBUTING.md)，其中包含问题反馈、开发和验证说明。

## 许可证

本仓库提供 [GNU General Public License v3.0](LICENSE) 许可证文本。
