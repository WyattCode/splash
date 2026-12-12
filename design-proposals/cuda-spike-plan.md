# Splash CUDA 移植：验证阶段计划

目标：用一段限定时间的验证回答一个问题：**Splash 的引擎（DFlash2 加上它的调度和缓存）搬到 RTX 5090 上，能不能明显快过现成方案，并且值得长期维护？**
验证只做到能拿出数据为止，不追求能发布。

## 1. 成败标准（开工前定死）

| 维度 | 通过 | 怎么量 |
|---|---|---|
| 正确性 | 固定的 20 条提示词，贪心解码最多 256 个 token：逐位置 top-1 一致率 ≥ 99%（全部位置合计）；KL 散度均值 ≤ 0.01；top-1 有分歧的位置，参考结果里两个 token 的差距全部 ≤ 0.5 nats | 沿参考的 token 序列和参考 logits 对比（`dev/cuda-spike/`，见 P0） |
| 速度 | 单路解码（batch 1，上下文 4k）开 DFlash2 后，比 llama.cpp **开 DFlash2** 快 **≥ 1.3×**（按 P0 的数据即 ≥ 236 tok/s） | 同一台 5090、同一个 GGUF、同一份 draft 权重、同一组提示词（P0 的 4k 那 12 个请求，总生成 token 数 ÷ 总解码时间） |
| draft 接受率 | 同一组提示词上，和 Mac 版的平均接受长度相差在 10% 以内 | 引擎自己的指标，Mac 版数据由上游或 Mac 机器提供 |
| 维护成本 | 每周 rebase 一次上游，单次冲突处理 ≤ 半天 | 验证期间实际记录 |
| 上游态度 | issue 有明确答复（愿意接受、不接受，或接受某种形式） | 见 P0 |

速度这一项不通过，就不往下做。上游明确不接受，就把后续当成独立的分支产品来重新估算成本。
速度门槛于 2026-12-12 拿到 P0 基线后定下。原来的门槛是“比 llama.cpp 不开推测解码快 1.5×”，但 llama.cpp 开 DFlash2 已经是不开时的 2.4×，原门槛什么都检验不了。对照版本固定为 llama.cpp `0528f5a`、`--spec-draft-n-max 7`。

## 2. 范围

**只做：**
- 目标模型 `unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M`（约 17 GB，加上 KV cache 能整个放进 32 GB 显存），以及它的 draft `incoai/Qwen3.8-27B-DFlash2`（BF16 safetensors）。
- 只做文本，单路、贪心解码优先；采样放在最后。
- 开发环境用 5090 主机（Windows 11）上的 **WSL2 + Ubuntu 26.04**。另一台没有 5090 的 Linux 机器可以承担 P1。

**不做：** MoE（专家放在内存里、走 PCIe 往显存搬）、MLX/NVFP4、视觉、ANE、SSD 上的 KV 分层和持久化前缀缓存、多路批处理、原生 Windows 编译、App 界面。这些等通过验证后再估算。

选这个模型的理由：它是稠密 FFN，不用碰专家流式加载。它是 Qwen3.8 家族第一个模型，`QwenHybridLayout` 同时覆盖 GDN 线性注意力（64 层里 48 层）和全注意力（每 4 层一层，GQA 24/4，头维度 256），kernel 种类有代表性。

## 3. 环境

- Windows 11，装 NVIDIA 驱动（≥ 570，支持 Blackwell）。
- **Windows 11 端**：
  - NVIDIA 驱动 ≥ 570，它同时给 WSL 提供 GPU。WSL 里不装 Linux 版驱动。
  - 在 `.wslconfig` 里把 WSL 能用的内存调到至少 48 GB。
  - Nsight Systems 和 Nsight Compute 的 GUI 装在 Windows 端。
- **WSL2 Ubuntu 26.04**（5090 主机上实际装好的版本）：
  - CUDA Toolkit 13.1.1，用 Ubuntu 官方源的 `apt install cuda-toolkit`，不带显卡驱动。`nvcc` 在 `/usr/local/cuda/bin`，默认不在 PATH 里；
  - g++ 15.2（C++20）、CMake 4.2.3、Ninja 1.13.2、Python 3.14.4。没装 clang。
- 模型和代码都放在 WSL 自己的 ext4 文件系统里，不要放 `/mnt/c`，否则读取会很慢。
- **另一台 Linux 机器（没有 5090）**：装同样的编译工具链，专门做 P1 的 CPU 部分。
- 分支：在 fork 上开 `cuda-spike`，每周 rebase 一次 `origin/main`，记录每次花了多久、冲突落在哪些文件。

## 4. 阶段

### P0 基线与参考（3–5 天）

1. 编译 llama.cpp（打开 CUDA）。用 `llama-bench` 和 `llama-cli` 测目标 GGUF 的单路解码速度：上下文 4k / 16k / 64k，提示词选一组编程类、一组对话类。
2. 如果能找到词表相同的小模型，也测一下 llama.cpp 的推测解码，作为第二条基线。
3. 生成参考 logits。
   - 优先用 Mac 跑 `make teacher-logits`，输出 Splash 自己的参考结果。它和 CUDA 版是同一套算法，对比最直接。
   - 没有 Mac 的话，就从 llama.cpp 导出同一组提示词逐位置的 logits（top-k 即可）。
4. 读 GGUF 的文件头，列出 UD-Q4_K_M 实际用到哪些量化类型（预计以 Q4_K、Q5_K、Q6_K、Q8_0 为主），P3 只移植这些。
5. 在上游开 issue，询问对方对后端抽象层和 CUDA 后端的态度。

**完成标志：** 基线数字、参考 logits、量化类型清单、issue 链接都拿到。到这里定死速度门槛。

#### P0 结果（2026-12-12）

第 1–4 步做完，第 5 步（上游 issue）还没做。速度门槛已定。

硬件和软件：RTX 5090（驱动 621.47，WSL2），llama.cpp `0528f5a`，全部层放在 GPU 上。

**`llama-bench`（测试 token，不开推测解码，5 次平均）**

| 上下文 | 解码 tok/s | prefill tok/s |
|---|---|---|
| 4k | 83.3 | 4333 |
| 16k | 78.2 | 4064 |
| 64k | 68.1 | 3124 |

**真实提示词，开和不开 DFlash2**

每种长度 12 个请求（改写代码、写新代码、对话各两个任务，思考模式开和关各一次），贪心解码，最多生成 256 个 token。draft 是 `incoai/Qwen3.8-27B-DFlash2-GGUF` 的 BF16，`--spec-draft-n-max 7`，其他推测解码参数没调。

| 上下文 | 不开 draft tok/s | 开 DFlash2 tok/s | 倍数 |
|---|---|---|---|
| 4k | 76.3 | 181.6 | 2.38 |
| 16k | 75.7 | 176.9 | 2.34 |
| 64k | 64.2 | 151.0 | 2.35 |

| 任务（三种长度合计） | 开 DFlash2 tok/s | 倍数 | 接受率 | 平均接受长度 |
|---|---|---|---|---|
| 改写代码 | 246.1 | 3.47 | 66% | 5.77 |
| 写新代码 | 149.9 | 2.11 | 34% | 3.59 |
| 对话 | 143.3 | 1.98 | 31% | 3.18 |
| 全部 | 168.3 | 2.35 | 40% | 4.18 |

- 开 draft 那组的第一个请求受启动预热影响，只有 51.5 tok/s，表里用单独重测的 225 tok/s 代替。以后测速要先发一个预热请求。
- 36 对请求里，开和不开 draft 输出逐字相同的有 17 对，相同前缀长度占全文的中位数是 96%。
- 开 draft、`-c 70000` 时显存占用约 29 GB（共 32.6 GB，含 Windows 自身占用）。

**量化类型**（读 GGUF 文件头，元素数单位为十亿；另有 360 个不量化的 F32 小张量）

| 类型 | 元素数 | 张量数 |
|---|---|---|
| IQ4_XS | 10.72 | 142 |
| Q5_K | 7.61 | 142 |
| Q4_K | 5.59 | 74 |
| Q6_K | 2.20 | 28 |
| IQ4_NL | 0.77 | 9 |
| IQ3_S | 0.18 | 2 |
| Q3_K | 0.18 | 2 |
| Q8_0 | 0.08 | 107 |

和预计不一样：IQ4_XS、IQ4_NL、IQ3_S、Q3_K 合计约占 43%，P3 第 2 步也要移植它们。

测速脚本和原始数据在 5090 主机 WSL 的 `/root/baseline`，还没提交进仓库。

**参考 logits**（没有 Mac，从 llama.cpp 导出）

- 工具在 `dev/cuda-spike/`，`bash dev/cuda-spike/run_reference.sh` 一次完成编译、导出和对照。20 条提示词的 token 文件已提交（14 条短的，6 条约 1k / 4k / 16k 的长提示词）。
- 参考结果在 5090 主机的 `/root/p0-reference/reference`（约 4 GB，不进仓库）：贪心解码，逐个 token 计算，f16 KV，最多 256 个 token，遇到结束 token 就停，共 4190 个位置，每个位置是全词表的 fp32 logits。
- 文件格式和 `teacher-logits --window END:ROWS` 的输出相同，移植好的 `teacher-logits` 可以直接拿这些 token 文件生成对照结果，用 `compare-logits` 打分。

llama.cpp 和它自己的对照：

| 对照项 | top-1 一致率 | KL 均值 | 前 64 个 token 全一致 | 分歧处差距：中位数 / 最大 |
|---|---|---|---|---|
| 同样的算法再跑一遍 | 100% | 0 | 20/20 | 没有分歧 |
| 改成批量计算 | 99.45% | 0.00024 | **14/20** | 0.027 / 0.224 nats |
| 批量计算，Q8 KV | 99.55% | 0.00028 | **16/20** | 0.026 / 0.131 nats |

“差距”指参考结果给自己选的 token 比给对方选的 token 高多少。分歧都出现在两个候选几乎打平的地方。原来的正确性标准要求“前 64 个 token 完全一致”，llama.cpp 换一条计算路径就通不过，2026-12-12 改成了第 1 节的差距上限（0.5 nats，约为上表最大值的两倍）。单条提示词的 top-1 一致率最低到 98.44%，所以 99% 按全部位置合计来算。

### P1 控制面在 Linux 上编译通过（约 1 周）

引擎的控制面本身不依赖 Metal：`dev/native.mk` 里的 `BACKEND_CONTROL_SOURCES`（Scheduler、Cache、KvPool、Engine、PassCommand 等）加上 `Protocol`、`NativeRuntime`，它们现在就由 `test-engine-cpu` 在不带 GPU 的环境下测试。

1. 另写一份 CMake，只用于验证阶段，不改原来的 Makefile。`native.mk` 依赖 `shasum`、`xcrun`、`metal`，在 Linux 上跑不了。
2. 替换平台相关的代码：
   - `AwakeClock`：Linux 上改用 `CLOCK_MONOTONIC`，它不计入睡眠时间。
   - `MemoryGovernor`、`WeightSource`：Mach 内存接口换成 `/proc/meminfo` 和 `mmap`/`madvise`。
   - `ThermalState.mm`：先放一个空实现。
   - `FdTransport`：Linux 同样支持 `SCM_RIGHTS`，应该可以直接用。
3. 让 `test-engine-cpu` 里的那批测试，以及 ASan/TSan 版本，在 Linux 上全部通过。

**完成标志：** 控制面的 CPU 测试在 Linux 机器上和 5090 主机的 WSL 里都全绿。这一步本身也是 Linux 版和 Windows 版都绕不开的工作。

### P2 抽出后端接口（1–2 周）

接缝已经存在：ops 都是往 `metal::CommandGraph` 里添加 `ComputeDispatch`（kernel 名、缓冲区绑定、网格大小、常量），再通过 `MetalBackend::submitCommandAsync` 提交，一次只允许一个命令在执行。

1. 把 `MetalBackend`、`MetalBuffer`、`SharedEvent`、`CommandGraph` 抽成与具体 GPU 无关的 `gpu::` 接口。Metal 实现保持不动。Mac 构建必须能照常编译，靠 fork 的 CI 跑 `check-native-build`。
2. CUDA 实现的对应关系：
   - 一条 CUDA stream 对应原来的命令队列。
   - `SharedEvent` 用 `cudaEvent` 实现。
   - 原来在 GPU 命令之间插入的 CPU 步骤（host step），用 `cudaLaunchHostFunc` 实现。
   - kernel 名到 CUDA 启动函数之间建一张注册表。kernel 用 nvcc 离线编译到 `sm_120`。Metal 的 function constant 改成模板参数。
   - 看门狗和超时逻辑先保留同样的接口，实现可以简化。
3. **审计 `contents()` 的使用。** `model/` 和 `ops/` 里共有 63 处直接让 CPU 读写共享缓冲区，逐处分成三类：
   - (a) 初始化时上传的权重和参数：改成经过暂存区拷贝。
   - (b) 每一步都要传的小块控制数据（token id、位置、地址表）：放在锁页内存里，在命令开始前异步拷贝过去。
   - (c) 从 GPU 读回的结果（logits、采样出的 token）：用锁页内存读回。

   不要依赖 `cudaMallocManaged`。Windows 上的托管内存不支持 CPU 和 GPU 同时访问，到时候还要再改一遍。
4. 地址表（`BufferReach::Addressed`、`setTableReach`）直接改成写 CUDA 设备指针。

**完成标志：** 能用 CUDA 后端跑通一个最简单的 kernel（比如 RowCopy），并接上现有的 `CommandGraph`。Mac 构建仍然能编译。

### P3 移植 Qwen3.8 解码路径用到的 kernel（3–4 周，是整个验证的主体）

按依赖顺序移植。每移植一个，就用 `dev/tests/engine` 里现成的 CPU 参考实现做对比，这些参考实现都可以直接复用：`GgufFormatReference`、`NormReference`、`LinearNumerics`、`StateCodecReference`、`Q8PageFormatReference` 等。

| 顺序 | ops | 说明 |
|---|---|---|
| 1 | Embedding、Normalization、RoPE、RowCopy | 热身，用来定下翻译的写法 |
| 2 | Linear GGUF（只做 P0 列出的量化类型，占比最大的是 IQ4_XS） | 决定解码速度的关键。单路解码时是 GEMV，必须自己写 kernel，不能走 cuBLAS |
| 3 | ShortConvolution、GDN | 48 层线性注意力，`gdn.metal` 约 800 行 |
| 4 | PagedAttention / DenseAttention、KvSlotFormat | 16 层全注意力，GQA，KV 用 Q8 分页存储 |
| 5 | LogitFinish、Sampling（先只做贪心） | `sampling.metal` 有 2100 行，第一版只移植贪心解码 |
| 6 | DFlashDraft、DraftAttention、DraftSelector，以及 safetensors 加载 | draft 是 BF16 safetensors。`SafetensorsCheckpoint.mm` 用 Objective-C 写的，要先改成 C++ |

翻译约定：
- Metal 的 simdgroup 和 CUDA 的 warp 都是 32 线程，`simd_sum`/`simd_shuffle` 改写成 `__shfl_xor_sync` 归约。
- `threadgroup` 内存改成 `__shared__`。
- `bfloat` 改成 `__nv_bfloat16`。

第一版只要求结果正确，不做性能调优。

做完第 5 步做一次阶段检查：目标模型单独解码（不开 draft），结果要通过正确性标准。做完第 6 步，开着 draft 再检查一次。

prefill（处理长提示词）这一阶段先用简单写法：权重反量化后交给 cuBLAS 做 GEMM，只要求结果正确，速度留到 P4 再看。

### P4 端到端测量（约 1 周）

1. 驱动程序：把 `dev/benchmarks/decode_profile.mm` 改写成 `.cpp`，或者写一个最小的驱动，直接走现有的通信协议（参考 `ProtocolPeer`）。
2. 用 Nsight Systems 看时间线，重点看两件事：GPU 是否在 host step 之间空转；GEMV 带宽利用率离 5090 约 1.8 TB/s 的上限还有多远。只做一两轮最明显的优化，比如用 CUDA Graph 降低每个命令的启动开销。
3. 测量项：
   - 单路解码 tok/s，上下文 4k / 16k / 64k，开和不开 draft 各测一次；
   - draft 平均接受长度；
   - prefill 速度；
   - 显存峰值。
4. 可选：让 Python 服务端（`server/`）在 Linux 上通过这个后端跑起来，用 OpenAI 接口做一次冒烟测试，再和 `llama-server` 比一下真实编程 agent 场景的端到端延迟。

### P5 决策（1–2 天）

写一份结论文档，内容包括：成败标准逐项的结果、rebase 成本记录、上游的答复、后续全面移植的工作量估算（MoE 在内存与显存之间的分层、其他模型家族、原生 Windows 编译、App）。三个结论选一个：继续 / 当独立分支产品做 / 停止。

## 5. 时间盒

P0–P4 合计约 **7–9 周**（一个熟悉 CUDA 的人全职做）。超过 10 周就强制进入 P5，用手上已有的数据做决定。

## 6. 主要风险与应对

| 风险 | 应对 |
|---|---|
| 上游变动快（近一个月 `runtime/` 有 55 个提交） | 每周 rebase 并记录成本，这本身就是 P5 的决策依据 |
| GEMV 量化 kernel 调不到带宽上限，速度门槛过不去 | 参考 llama.cpp 的 CUDA mmvq 实现；P3 第 2 步完成后先单独测一次这个 kernel 的带宽利用率，太差就提前停 |
| llama.cpp 已经支持 DFlash2，4k 时有 181.6 tok/s，要再快 1.3× 不容易 | 不开 draft 时按显存带宽估算上限约 110 tok/s，llama.cpp 已到 83。P3 第 5 步做完后先和它比一次单独解码，P4 再看接受率和 draft 的开销 |
| 没有 Mac 版的参考结果，只能和 llama.cpp 比 | 两者数值路径不同，按位一致做不到，所以正确性标准用 top-1 一致率和 KL 散度，不要求逐位相同 |
| host step 在独立显卡上同步开销大 | P4 用 Nsight 量化这个开销；必要时把这类 CPU 步骤挪到 GPU 上做，或者改用 CUDA Graph |
| WSL2 和原生 Windows 性能有差别（kernel 启动和 CPU↔GPU 同步要多经过一层虚拟化） | 验证阶段只比相对值：llama.cpp 基线和 Splash 都在同一个 WSL 里测。原生 Windows 放到验证之后，到时单独再测一次 |

## 7. 交付物

- `cuda-spike` 分支：CMake 构建、`gpu::` 接口、CUDA 后端、移植好的 kernel 及其测试。
- P0 的基线数据和参考 logits，以及生成它们的脚本。
- P5 的结论文档。
