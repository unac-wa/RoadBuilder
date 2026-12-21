# 贡献指南 / Contributing

[中文](#中文) | [English](#english)

## 中文

欢迎使用中文或英文参与。提交前请先搜索现有 [Issues](https://github.com/unac-wa/RoadBuilder/issues)，避免重复讨论；功能建议和缺陷请通过 Issue 讨论，不要将拉取请求作为功能请求入口。

报告缺陷时，请提供 Godot 版本、操作系统、复现步骤、预期与实际结果，以及有助于定位问题的日志或截图。分享前请移除个人信息。较大的改动建议先在 Issue 中讨论范围和方案。

1. Fork 仓库并创建工作分支，在 Godot 4.7 中导入 `project.godot`。
2. 保持改动聚焦，并在行为或工作流变化时更新相关文档。
3. 根据改动运行相关测试；测试既有脚本也有场景，运行方式以各测试文件顶部的说明为准。例如，在仓库根目录执行：

   ```sh
   godot --headless --path . --import
   godot --headless --path . res://tests/test_mesh_kernel.tscn
   godot --headless --path . --script res://tests/test_lane_graph.gd
   ```

   将 `godot` 替换为本机 Godot 4.7 可执行文件路径。首次导入可能需要一些时间；图形或交互改动还应在编辑器中检查。
4. 提交拉取请求，说明变更、关联 Issue、验证方式和已知限制；界面或视觉变化可附截图。提交信息可参考 [约定式提交规范](docs/01_architecture/约定式提交规范.md)。

## English

Contributions are welcome in English or Chinese. Before opening an issue, search the existing [issues](https://github.com/unac-wa/RoadBuilder/issues) for related discussion. Discuss bugs and feature requests in issues; pull requests are for proposed changes.

For bug reports, include the Godot version, operating system, reproduction steps, expected and actual results, and useful logs or screenshots. Remove personal information before sharing. For larger changes, consider discussing the scope and approach in an issue first.

1. Fork the repository, create a working branch, and import `project.godot` in Godot 4.7.
2. Keep changes focused and update relevant documentation when behavior or workflows change.
3. Run tests relevant to the change. Tests include both scripts and scenes; follow the instructions at the top of each test file. For example, from the repository root:

   ```sh
   godot --headless --path . --import
   godot --headless --path . res://tests/test_mesh_kernel.tscn
   godot --headless --path . --script res://tests/test_lane_graph.gd
   ```

   Replace `godot` with the path to your Godot 4.7 executable. Initial import can take time; inspect visual or interaction changes in the editor as well.
4. Open a pull request describing the change, related issue, verification and known limitations; include screenshots for visual changes when useful. See the [Conventional Commits guide](docs/01_architecture/约定式提交规范.md) (in Chinese) for commit messages.
