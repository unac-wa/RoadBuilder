# IDM 贝叶斯标定与随机项 (MA-IDM)

> 论文:Chengyuan Zhang, Lijun Sun. *Bayesian Calibration of the Intelligent Driver Model*.
> IEEE Transactions on Intelligent Transportation Systems, 2024. DOI 10.1109/TITS.2024.3354102.
> arXiv:2210.03571 (v2, 2024-01-12). 数据:HighD。
> 本文档:论文要点 + 工程落地,对应 `scripts/sim` 的随机项改造。

## 1 问题:确定性 IDM 缺什么

IDM 的加速度是状态的确定性函数:

```
dv/dt = a * [ 1 - (v/v0)^delta - (s*(v, dv)/gap)^2 ]
s*    = s0 + v*T + v*dv / (2*sqrt(a*b))
```

拿真实轨迹反解加速度得到残差 `eta(t) = a_obs(t) - a_IDM(t)`,论文给出两个事实:

| 事实 | 含义 |
|---|---|
| 残差标准差约 0.2 m/s^2 | 量级不小,不是数值噪声 |
| 残差自相关跨数秒才衰减 | 是**有色噪声**,不是 i.i.d. |

由此三点后果:

1. i.i.d. 假设下做标定,参数估计**有偏**(残差序列相关被误当成信息,过拟合短时波动)。
2. 仿真里所有车共用一套参数且零噪声,车流是**同质**的,缺少驾驶员异质性。
3. 环形路 / 均匀车流不会自发出现走走停停波:确定性模型缺少**扰动的种子**。噪声的"颜色"决定扰动落在哪个频段,而跟驰链只放大低频部分。

## 2 论文模型:分层贝叶斯 + GP 残差

### 2.1 生成过程 (MA-IDM)

```
a_n(t) = a_IDM( v_n, dv_n, gap_n ; theta_n ) + eta_n(t) + eps_t
eta_n(t) ~ GP(0, k(tau)),  eps_t ~ N(0, sigma_x^2)   (观测噪声)
k_d(t, t') = sigma_k^2 * exp( -(t - t')^2 / (2 * ell^2) )
```

- `eta_n(t)` 是驾驶员级残差,**记忆**由核函数 `k` 决定;`sigma_k` 是边缘尺度,`ell` 是记忆时长。
- 论文用平方指数(SE/RBF)核,并指出 Matérn 5/2 可替换。
- 观测噪声 `eps_t` 是逐帧白噪声,仿真时可并入 `eta` 或省去。

### 2.2 三层结构

| 层级 | 参数处理 | 用途 |
|---|---|---|
| pooled | 全体驾驶员共用 `theta` | 对照组,最省 |
| **hierarchical** | `theta_n ~ p(theta \| Phi)`,`Phi` 为总体超参 | 论文主推:群体一致性 + 个体异质性 |
| unpooled | 每个驾驶员独立标定 | 样本短时易过拟合 |

超参 `Phi` 的要点:参数取正值,故 `v0 / T / a` 用**对数正态**族先验;方差类超参用指数分布
(`lambda_eps = lambda_k = 5000`,`lambda_x = 1000`,`lambda_v = 1e5`,对数正态的 `ell` 用 `sigma_0 = 0.2`)。

### 2.3 标定

似然由生成过程直接给出(高斯似然),参数与核超参一起用 MCMC(Stan/NUTS)联合采样;
`P(theta_n, Phi | data)` 的全后验同时给出参数不确定度与残差结构。
论文对比 pooled / hierarchical / unpooled 三种层级,与 B-IDM(残差 i.i.d.)做基线。

## 3 关键标定结果(HighD)

| 量 | 值 | 说明 |
|---|---|---|
| `sigma_k` | ≈ 0.202 m/s^2 | 残差边缘标准差 |
| `ell` | ≈ 1.435 s | 核长度尺度 |
| 有效记忆 | ≈ 3*ell ≈ 5 s | 论文据此指出"过去 5 秒的动作"参与决策 |
| 环形路实验 | 半径 128 m,37 车,初速 11.6 m/s,步长 0.2 s | 用于多车宏观验证 |

结论:MA-IDM 生成的轨迹比 B-IDM 更接近实测,且后验预测区间的覆盖率更好(不确定度量化正确)。

## 4 从论文采样到实时仿真

论文的仿真采样是对 GP 做**条件高斯采样**,协方差矩阵分解 `O(N^3)`,逐帧不可用。工程上三种降级:

| 方案 | 每帧成本 | 保真度 |
|---|---|---|
| 条件高斯采样(论文) | `O(N^3)` 预分解 | 精确 |
| 随机傅里叶特征 RFF:`eta(t) ≈ sigma*sqrt(2/M) * sum cos(w_m t + b_m)` | `O(M)`,M=16~32 | 期望协方差正确,单次实现有偏差 |
| 一阶自回归(OU),Matérn-1/2 的精确离散 | `O(1)` | 边缘方差精确,协方差形状略"粗" |

**本项目采用 OU**,理由是:

- 显式递推,无矩阵、无分配,天然适配 `PackedFloat32Array` 的逐列存储。
- 离散化方差精确:`eta <- phi*eta + sigma*sqrt(1-phi^2)*xi`,`phi = exp(-dt/ell)`,
  平稳方差恒为 `sigma^2`,不需要额外归一化。
- 相关时间与 GP 同量级(`ell` 可直接沿用标定值);代价是加速度噪声不如 SE 核光滑。
  需要更光滑时把 `phi` 换成二阶/三阶滤波即可,接口不变。

## 5 本项目落地映射

### 5.1 存储层 `scripts/sim/vehicle_store.gd`

新增三列(一列一属性,不动现有列):

| 列 | 单位 | 含义 |
|---|---|---|
| `time_headway` | s | 个体期望车头时距 `T_n` |
| `accel_max` | m/s^2 | 个体最大加速度 `a_n` |
| `noise` | m/s^2 | 个体残差状态 `eta_n(t)`(OU 的状态量) |

默认值取群体均值(1.2 s / 1.5 m/s^2 / 0),与 `follow_system.gd` 的常量保持一致。

### 5.2 跟驰层 `scripts/sim/systems/follow_system.gd`

1. `_accel_for` 读取每车的 `T_n`、`a_n`,不再一律用常量(`T_n` / `a_n` 为 0 时回落到常量)。
2. 每帧先推进一步 `eta_n`,再令 `accel = a_IDM + eta_n`,最后统一限幅到 `[-BRAKE_MAX, ACCEL_MAX]`,
   保证噪声不会制造穿模或瞬停。
3. 随机数**不用全局 RNG**:用 `hash(id, step)` 做 Box-Muller,
   同一场景逐帧可复现,同一批车辆互不相关,headless 与实机结果一致。
4. `sample_driver(store, id, seed)`:按分层先验给单车抽 `v0 / T / a`(对数正态),
   以 `desired_speed` 现有值(限速)为中位数,实现驾驶员异质性。
5. `tick(..., noise_std := NOISE_STD)`:`noise_std = 0` 即退回确定性 IDM,可做消融对比。

### 5.3 参数来源标注

| 参数 | 取值 | 来源 |
|---|---|---|
| `NOISE_STD`(`sigma_k`) | 0.202 m/s^2 | 论文 HighD 后验均值 |
| `NOISE_TAU`(`ell`) | 1.435 s | 论文 HighD 后验均值 |
| `T` 中位数 | 1.2 s | 项目原常量,待本地数据标定 |
| `T` 对数正态离散 | 0.20 | 占位先验 |
| `a` 中位数 | 1.5 m/s^2 | 项目原常量 |
| `a` 对数正态离散 | 0.15 | 占位先验 |
| `v0` 对数正态离散 | 0.12 | 占位先验 |
| `b`(舒适制动)、`s0` | 2.0 / 2.0 | 仍为全局常量,后续可按车异质 |

离散度类参数是**占位值**:它们只决定异质性的强弱,不放大量纲误差;用真实轨迹重标后替换即可。

## 6 验证要点

- 确定性:同一 store + 同一调用序列,两次运行结果逐位相同。
- 边界:`noise_std = 0` 与旧版 IDM 完全一致;`dt = 0`、`lane = -1` 不产生副作用。
- 统计:同一辆车长时间运行时,`eta` 的样本标准差应收敛到 `NOISE_STD`,自相关在 `ell` 处衰减到约 1/e。
- 宏观:环形路高密度下应自发出现走走停停波,而 `noise_std = 0` 时不会。

## 7 待办

1. 用本地/公开轨迹(HighD、NGSIM)重标 `sigma_k`、`ell` 与 `v0/T/a` 的群体分布。
2. 若需要更真实的短时波动,把 OU 换成 RFF(`M=16`)或 AR(4~6),接口不变。
3. `b`、`s0` 列入异质化候选(列已可扩展)。

## 参考

- Zhang C., Sun L. *Bayesian Calibration of the Intelligent Driver Model*. IEEE T-ITS, 2024. arXiv:2210.03571.
- Zhang C., Wang S., Sun L. *Calibrating Car-Following Models via Bayesian Dynamic Regression*. TR-C, 2024. arXiv:2307.03340.
- Abodo F. et al. *Strengthening the Case for a Bayesian Approach to Car-following Model Calibration*. arXiv:1908.02427.
- Treiber M., Hennecke A., Helbing D. *Congested traffic states in empirical observations and microscopic simulations*. PRE 62, 2000.
- Sugiyama Y. et al. *Traffic jams without bottlenecks*. NJP 10, 2008.
- 作者模型说明页:<https://chengyuan-zhang.github.io/traffic-sim/models.html>
