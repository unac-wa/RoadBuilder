# RoadBuilder

这个项目主要是进行程序化道路生成，特点是车道级的自定义，像单根车道的宽度、车道表现、其行驶方向等.

**关于代码设计的说明**
这个项目优先AI开发：代码结构是便于AI的开发和修改的，其注释和架构选择都是便于AI理解，所以不便于人类理解，故不建议纯用你的脑子理解。

## 为什么在Godot里主要用代码实现而不是节点式？
目前项目均以GDScript代码形式编写，主要是为了便于AI开发，等项目成熟并稳定后，部分组件会逐步重构成Godot节点系统。


# RoadBuilder  

This project is dedicated to procedural road generation, with a particular focus on lane-level modeling and customization. Users can precisely define a wide range of lane attributes—including width, lane markings, traffic direction, and so on.

**Note on Code Design**  
The implementation prioritizes AI-assisted development: the codebase is structured to facilitate automated generation, modification, and reasoning by large language models or code agents. Consequently, inline comments and architectural choices are optimized for machine interpretability rather than conventional human readability.

## Why Is the Implementation Primarily Code-Based Rather Than Node-Based in Godot?  
The current code-centric approach was adopted to maximize flexibility and efficiency during iterative AI-driven development—enabling rapid prototyping, logic injection, and structural adaptation. As the system matures and core architecture stabilizes, selected components will be progressively refactored into Godot’s visual node system to improve maintainability and accessibility for human developers.  
