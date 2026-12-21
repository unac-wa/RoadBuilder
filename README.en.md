# RoadBuilder

[简体中文](README.md) | English

RoadBuilder is a 3D road and lane editor built with Godot 4.7, featuring procedural road meshes and traffic simulation.

## Getting started

1. Install Godot 4.7 and clone or download this repository.
2. Import `project.godot` from the repository root in the Godot Project Manager and wait for resources to import.
3. Run the project (F5); the main scene is `scenes/main.tscn`.

The current ground is a fixed plane; road profile elevation is modeled separately. See the [UI interaction specification](docs/01_architecture/UI交互与数据解耦规格.md) for operating instructions (in Chinese).

## Project layout

| Path | Contents |
| --- | --- |
| `scripts/core/road/` | Road-network data and topology |
| `scripts/mesh/road/` | Road mesh generation |
| `scripts/sim/` | Traffic models |
| `scripts/game/` | Scene assembly and editing workflow |
| `scripts/hud/` | User interface |
| `tests/` | Test scripts and scenes |

The [documentation index](docs/README.md) distinguishes current interfaces, plans, historical records and references. Most technical documentation is currently in Chinese.

## Contributing

Issues and pull requests are welcome in English or Chinese. See the [contribution guide](CONTRIBUTING.md) for reporting, development and verification guidance.

## License

This repository includes the [GNU General Public License v3.0](LICENSE) license text.
