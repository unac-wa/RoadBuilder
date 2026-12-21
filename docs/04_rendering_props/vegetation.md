# 人行道植被

在道路或交口的摆件面板里选树种。道路左右侧和过渡段分别遵守各自的“无”选项。普通交口拐角没有左右方向，优先用左侧树种，左侧为“无”时再取右侧。宽度不足 0.3 米的人行道不布置植被。沿用原存档中的树种编号与布置参数。

## 生成与渲染

三种植被的 LOD0 和 LOD1 由 Blender 离线建模，使用同一张带透明裁切的枝叶图集。LOD2 和 LOD3 由 procedural_tree_mesh.gd 生成。阔叶树四级沿用相同的 11 处树冠中心。保留远景的树干与立体树冠，支持俯视。原始 glTF 文件保留在资源目录，摆件系统不再读取它。

| 单棵三角形数 | LOD0 | LOD1 | LOD2 | LOD3 |
| --- | ---: | ---: | ---: | ---: |
| 阔叶树 | 4,038 | 1,586 | 542 | 216 |
| 针叶树 | 3,532 | 1,282 | 72 | 46 |
| 灌木 | 3,948 | 1,176 | 112 | 36 |

近中景预载六份压缩网格，后台线程只生成两个远景级别的顶点数据。所有实例按 128 米区块、树种和细节级别合批，每个批次保持单表面，远景使用不透明材质。默认间距 6 米，每条路每侧限 400 株，全图一次完整重建限 20,000 株。到达上限后，后续路段和交口不会继续生成。

初次分级以相机到树根的三维距离为准。下表为标准尺寸的切换距离，每株再乘以自身缩放，减少整排同时切换。相机靠近时在阈值的 88% 升级，远离时在 112% 降级。采用离散切换，近两级以 LOD2 代理投影，远两级直接投影。没有相机时优先使用最远级。

| 树种 | LOD0 → 1 | LOD1 → 2 | LOD2 → 3 |
| --- | ---: | ---: | ---: |
| 阔叶树 | 30 米 | 112 米 | 185 米 |
| 针叶树 | 24 米 | 89.6 米 | 148 米 |
| 灌木 | 12 米 | 44.8 米 | 74 米 |

近两级的单层叶片从上下两侧都可见，与树皮合批并关闭背面剔除。导出到 Godot 后，叶片 UV 的 V 值须小于 0.985，树皮须高于该值。远两级实体网格开启背面剔除，使用顶点颜色的绿、红通道大小区分树冠与树干。两种材质共用 canopy.gdshaderinc，仅对叶片模拟太阳散射透光，补偿实体代理过度遮阴。树干仍按普通漫反射受光。

## 编辑 Blender 模型

游戏直接读取 models/vegetation 中的 .res，运行时无需安装 Blender。源文件在 source/Roadside.blend，内嵌枝叶贴图。第一排是近景，第二排是中景。对象名 tree_树种编号_级别 中的树种编号 1、2、3 分别代表阔叶树、针叶树、灌木。保留对象名、局部树根原点、UV 和点颜色 Tint。在编辑模式下修改几何。导出时忽略对象级变换和未应用的修改器。

在项目根目录使用 Blender 5.3 和 Godot 4.7 导出已保存的手工修改。若编辑了图集，先将贴图另存为 source/shoots.png。

~~~sh
blender --background --factory-startup models/vegetation/source/Roadside.blend --python-exit-code 1 --python models/vegetation/source/export_mesh.py
godot --headless --script res://models/vegetation/source/bake.gd
~~~

source/build.py 用于从生成规则重建整套模型，会覆盖同目录的 .blend 和图集。仅在需要重新生成时运行，手工编辑后请直接用 export_mesh.py。

## 验证

在已导入资源的项目根目录运行以下命令。基准测试需要图形窗口，默认关闭阴影，固定机位显示 1,158 棵阔叶树。它测量渲染帧间隔，不包含道路生成、交通模拟、编辑器界面和首次上传。

~~~sh
godot --headless --script res://tests/test_prop_placement.gd
godot --headless --script res://tests/test_prop_builder.gd
godot --windowed --resolution 1920x1080 --disable-vsync --script res://tests/bench_tree.gd
~~~

在基准命令末尾追加 `-- --procedural` 可切换到上一版纯几何近中景作对照。
