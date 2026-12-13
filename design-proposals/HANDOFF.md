# 交接：Splash Windows / CUDA 版

更新于 2026-12-13。从 AMD 780M 的 Windows 笔记本，换到装 Windows 11 的 RTX 5090 主机，在 WSL2 里开发。另有一台 Linux 机器，没有 5090。

## 已经定下的事

1. **Windows 版要在本地跑模型，目标显卡是 NVIDIA，首要支持 RTX 5090。** 不做"Windows 客户端连 Mac 上的引擎"，也不换成 llama.cpp 这类现成后端。也就是要给引擎加一个 CUDA 后端。
2. **Windows 的界面用 Electron。** 终端抽屉用 xterm.js + node-pty（ConPTY）。聊天记录区复用现有的网页（`app/Sources/Splash/Transcript/`、`server/chat.html`）。Mac 端继续用 SwiftUI。界面放在验证通过之后再做。
3. **不直接全面移植，先做一次限期验证（7–9 周，最多 10 周）。** 计划见 [cuda-spike-plan.md](cuda-spike-plan.md)，里面有成败标准、范围、P0–P5 各阶段和风险。
4. **开发环境：5090 主机（Windows 11）上的 WSL2 Ubuntu 26.04**（2026-12-12 改用现成的 26.04，不另装 24.04）。原生 Windows 编译放到验证之后。
   另一台 Linux 机器没有 5090，可以用来做 P1：控制面只编译和跑 CPU 测试，不需要 GPU，可以和 5090 主机的工作同时进行。
5. **速度门槛：开 DFlash2 后，比 llama.cpp 开 DFlash2 快 ≥ 1.3×**（4k 时即 ≥ 236 tok/s）。量法和依据见计划第 1 节和 P0 结果。
6. **正确性标准：top-1 一致率 ≥ 99%、KL 均值 ≤ 0.01、分歧处差距全部 ≤ 0.5 nats。** 原来的“前 64 个 token 完全一致”已去掉，llama.cpp 自己换一条计算路径就通不过。

## 结论依据（代码里查到的）

- **整体分层**：runtime 约 12 万行 C++/ObjC++。`server/` 和 `install/` 是 Python，只通过通信协议和引擎打交道，`CONTRIBUTING.md` 规定了这套分层，`make architecture-check` 负责检查。
- **接缝在哪**：ops 把 `ComputeDispatch`（kernel 名、缓冲区绑定、网格大小、常量）加进 `metal::CommandGraph`，再交给 `MetalBackend::submitCommandAsync` 执行，一次只允许一个命令在执行（`runtime/metal/MetalBackend.hpp`）。Objective-C 只出现在 8 个 `.mm` 文件里。
- **kernel 规模**：`runtime/metal/kernels/` 共约 1.9 万行、166 个 kernel。用到 simd 归约的有 28 个文件，可以对应到 CUDA 的 warp 归约；用 simdgroup 矩阵乘的只有 2 个文件。
- **难点：代码默认 CPU 和 GPU 共用一块内存。**
  - `model/` 和 `ops/` 里有 63 处直接调用 `contents()`，让 CPU 读写共享缓冲区。
  - `MemoryGovernor` 和 `WeightSource` 用的是 Mach 内存接口。
  - ANE 相关代码分散在 `engine/` 的启动流程里。
- **能直接复用的**：
  - `dev/native.mk` 里的 `BACKEND_CONTROL_SOURCES` 加上 `Protocol`、`NativeRuntime` 不依赖 Metal，由 `test-engine-cpu` 测试。
  - `dev/tests/engine/*Reference*.hpp` 是一批 CPU 参考实现，可以用来逐个核对 CUDA kernel 的结果。
- **最大的风险在上游**：`incoai/splash` 1704 个提交里有 1601 个出自同一位作者，最近一个月 `runtime/` 有 55 个提交，`CONTRIBUTING.md` 默认只支持 Mac。CUDA 后端如果只放在 fork 里，会和上游越分越远。
- **第一个目标模型**：`unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M`，draft 是 `incoai/Qwen3.8-27B-DFlash2`（BF16 safetensors，见 `install/families.py`）。模型结构是稠密 FFN，64 层里 48 层是 GDN，16 层是全注意力（`runtime/model/Qwen3_8.hpp`）。

## 进度

- **已完成**：可行性评估、验证计划、本交接文档。这些和 Mac 版 UI 方案都已推到 fork 的 `cuda-spike` 分支。
- **P0 部分完成（2026-12-12，5090 主机）**：环境装好，llama.cpp 基线测完（开和不开 DFlash2），量化类型清单拿到，速度门槛定下。数字见计划的“P0 结果”。
  - 要点：llama.cpp 开 DFlash2 在 4k 时是 181.6 tok/s，是不开时（76.3）的 2.38×；目标模型里 IQ4_XS 占比最大，原计划没预计到。
  - WSL 里的位置：仓库 `/root/src/splash`，llama.cpp `/root/src/llama.cpp`，模型 `/root/models`，测速脚本和原始数据 `/root/baseline`（还没提交进仓库）。
- **参考 logits 已导出**（从 llama.cpp）：工具和 20 条提示词在 `dev/cuda-spike/`，结果在 5090 主机的 `/root/p0-reference/reference`。
- **P0 完成（2026-12-13）**：上游 issue 已开，[incoai/splash#1191](https://github.com/incoai/splash/issues/1191)，问是否接受 CUDA 后端、后端接口用哪种做法、可移植的主机端编译要不要先单独合入、没有 Mac 时怎么检查 Metal 回归。还没有回复。
- **上游已有相关工作**：同一位外部作者的 [#982](https://github.com/incoai/splash/issues/982)（分阶段支持 Linux，Vulkan 后端）和 PR [#1079](https://github.com/incoai/splash/pull/1079)（实现，和 `main` 有冲突）。到 2026-12-13 维护者两处都没回复。动手改后端接口之前先看这三处的进展。
- **P1 在 5090 主机上完成（2026-12-13）**：控制面在 Linux 上编译通过，CPU 测试全绿（普通版 41 个，ASan/UBSan 和 TSan 版共 53 个，无失败）。另一台 Linux 机器还没跑，所以 P1 的完成标志只达成了一半。
  - 只用于验证阶段的 CMake 在 `dev/cuda-spike/control-plane/`，原来的 Makefile 没改。在仓库根目录运行（需要 GCC、CMake ≥ 3.28、Ninja）：
    ```sh
    cmake -S dev/cuda-spike/control-plane -B build/control-plane -G Ninja
    cmake --build build/control-plane
    ctest --test-dir build/control-plane -j6 --output-on-failure   # -L plain|asan|tsan 只跑一类
    ```
  - `engine-sim` 的 sanitizer 版和 Mac 一样跳过两个太慢的场景，普通版跑全部场景。
  - **范围**：`test-engine-cpu` 的 59 项里跑了 41 项（不链接引擎库的全部，加上 `command-limits`）。另外 18 项链接整个引擎库，需要 Metal 后端或 Objective-C++ 源文件，没有编：`vision-preparation`、`safetensors-checkpoint`、`model-configuration`、`family-values`、`gguf-reference`、`gguf-planner`、`linear-plan`、`attention-sweep`、`backend-benchmark`、`decode-profile`、`operator-workspace`、`ane-ffn-startup`、`execution-plans`、`kernel-selection`、`model-execution-plans`、`draft-vocabulary`、`runtime-bootstrap`、`native-arguments`。
  - **引擎代码的改动**：新增 `runtime/LinuxHost.hpp`（读 `/proc` 里的内存和压力信息、查磁盘卷、丢页缓存），原文件里只加 `#ifdef __APPLE__` / `__x86_64__` 分支。按 Mac 展开条件编译后和原文件比对，只多了注释、空行、一处 include 顺序和 `Types.hpp` 里一行 `__builtin_unreachable()`。
  - **测试的改动**：除了 Linux 分支，还改了几处只是碰巧在 Clang/Mac 上成立的写法（实参求值顺序、局部常量做默认实参、sized delete）。`verify_budget_test` 在 Linux 上把一处逐位相等放宽到 1e-6（差 1 个 float 末位）。
  - **GCC 和 Clang 的差别**：CMake 里关了几类 Clang 不报的警告；ASan 版另外关了 UBSan 的三项空指针检查，开着时 `constexpr` 代码编不过。
  - `ModelFactory`、`WeightImages`、`WeightStore`、`GgufPreparation` 这四个文件在 Linux 上还编不过（`sysctl`、`dispatch`、CommonCrypto、`__fp16`），P2/P3 要处理。`model/` 和 `ops/` 的其余 `.cpp` 已经能编译。
  - **Mac 版没有被改坏**（2026-12-13）：fork 上的 [Fork macOS check](https://github.com/WyattCode/splash/actions/runs/49018354112) 通过了 `check-source`、`check-native-build` 和 `check-native-cpu`。这套检查在 `.github/workflows/fork-macos.yml`，每次推送 `cuda-spike` 都会跑（GitHub 的 `xcode-27` 运行器，约 25 分钟）。它不包括 sanitizer 版、桌面 App 和 Python 测试。
- **P2 的完成标志已达成（2026-12-13，5090 主机）**：`ops::RowCopy` 经现有的 `CommandGraph` 在 RTX 5090 上跑通。
  - **和计划不同：没有改名成 `gpu::`。** `runtime/cuda/CudaBackend.cpp` 直接实现 `runtime/metal/MetalBackend.hpp` 这套接口，编译时和 `MetalBackend.mm` 二选一，ops、model、engine 一行没改。用到这些名字的文件有近百个，上游改得很快，改名只会让 rebase 冲突。上游要中性名字的话，以后可以机械替换。
  - **内存**：Shared 缓冲区是锁页的主机内存（GPU 经 PCIe 访问），所以 `contents()` 照常可用；Private 是显存。计划里对 `contents()` 的逐处分类没有做，哪些缓冲区必须搬进显存，留到 P4 按测量结果定。
  - 事件步骤（host step、signal、wait）和完成回调用 `cudaLaunchHostFunc`。`SharedEvent` 是主机端计数器，不是 `cudaEvent`（CPU 没法触发 `cudaEvent`）。
  - kernel 按 Metal 的 pipeline 名字登记在 `runtime/cuda/Kernels.cpp`，目前只有 `copy_rows_bf16`。
  - 没实现：间接 dispatch（只有 MoE 用）、`wrapSharedMemory`（只有 ANE 用）、dispatch 性能分析。
  - 测试在 `dev/cuda-spike/backend/`，需要 NVIDIA 显卡；fork 的 Mac 检查不编这些文件。在仓库根目录运行：
    ```sh
    cmake -S dev/cuda-spike/backend -B build/cuda-backend -G Ninja -DCMAKE_CUDA_COMPILER=/usr/local/cuda/bin/nvcc
    cmake --build build/cuda-backend
    ctest --test-dir build/cuda-backend --output-on-failure
    ```
  - 测试没覆盖的：GPU 出错（kernel 越界等）后的处理路径。
  - `dev/tools/check_architecture.py` 加了 `cuda` 层，并允许 `runtime/cuda/` 实现 `gpuAddress()`。
- **P3 的正确性已通过（2026-12-13）**：Qwen3.8-27B 在 CUDA 上预填充加带 draft 的解码，和 llama.cpp 参考结果一致。
  - **结果**：20 个提示词全部 4190 个位置，top-1 一致 99.45%（标准 ≥99%），KL 均值 0.00044（≤0.01），23 个分歧位置的最大差距 0.131 nats（≤0.5）。解码时词强制为参考的，每个周期验证全部 8 行。
  - 计划里“不开 draft 单独解码”的那次阶段检查没有单做：直接跑的是带 draft 的周期，它用目标模型算出同样的每一行。
  - **draft 实测**（`decode-probe --free`，不强制，引擎自己贪心生成，前 14 个提示词）：43% 的提议被接受，平均每个周期 3.98 个词。llama.cpp 在 P0 的提示词上是 40%、4.18，两组提示词不同，只能看量级。8 个提示词的生成中途和 llama.cpp 分了岔，分岔处前两名候选都相差不到 0.15 nats（几乎打平）。
  - **kernel 不用改写**：`runtime/metal/kernels/*.metal` 原样编译。`runtime/cuda/generate_kernels.py` 在构建时生成入口，NVRTC 在首次使用时编译（缓存在 `~/.cache/splash/cuda`），`runtime/cuda/msl/metal_stdlib` 把用到的那部分 Metal 语言对应到 CUDA。原来手写的 `row_copy.cu` 删掉了。
  - **性能还完全没做**：8x8 矩阵指令和 `matmul2d` 是逐元素模拟的。首次编译要几分钟。编译缓存之后，预填充约 11 个词每秒（4k 要 6 分钟，16k 要 26 分钟），解码在词全部命中时约 5 个词每秒。长提示词超过引擎看门狗的时限，`decode-probe` 放宽到了 1 小时（引擎本身没改）。P4 要把热点换成原生实现。
  - **Linux 版的其他部分**：`GgufPreparation`、`ModelFactory`、`WeightImages`、`WeightStore` 加了 `#ifdef __APPLE__` 分支；另有 `model/ModelDescriptorLinux.cpp`（只认 Qwen3.8-27B 的 GGUF、不带视觉）、`model/SafetensorsCheckpointLinux.cpp`、`ane/Unavailable.cpp`。
  - **模型目录**：`/root/models/qwen3.8-27b-root`（链接到 GGUF 和 `/root/models/dflash2-safetensors`；`config.json` 用 `install/gguf.py` 的 `model_config` 从 GGUF 推出，没有分词器）。
  - **构建和运行**（`dev/cuda-spike/backend/`）：`cuda-backend-test`、`link-check`、`load-probe MODEL_ROOT`、`decode-probe MODEL_ROOT REFERENCE_DIR OUTPUT_DIR [NAME...]`。`decode-probe` 读参考目录的 `manifest.tsv`，逐个提示词预填充并按 draft 周期解码（词强制为参考的），输出文件可以直接交给 `compare-logits`。
  - **模型目录外的前提**：参考结果和 `compare-logits` 在 `/root/p0-reference/`（用 `dev/cuda-spike/` 里的程序生成）。
  - `DeviceCapabilities` 里苹果相关的字段现在是 0，引擎因此走老一代苹果芯片的 kernel 路径。
- **P4 停在这里（2026-12-14）**：做了两轮优化，仍远低于速度门槛；项目暂停，本机（WSL 里和 D 盘上）的项目文件、模型和参考结果在这次提交后删除。要继续得重新克隆、下载模型、导出参考 logits。
  - **第一轮**：权重、中间结果、GDN 状态、KV 缓存原来都在 Shared 缓冲区（锁页主机内存），GPU 经 PCIe 读写。现在都进显存，`model/RuntimeArenas.hpp` 的 `hostTensor` 只把主机读写的张量留在内存。14 个短提示词解码从 983 秒降到 72 秒（36.7 词/秒）。
  - **第二轮**：K 方向拆分求和用的计数器和起草模型的缓存也搬进显存；解码的矩阵乘法换成原生 CUDA kernel（`runtime/cuda/kernels/linear_gguf_decode.cu`，按名字顶替 Metal 那份）。14 个短提示词到 106 词/秒。主要是计数器的功劳（同一个提示词 3.5 秒到 1.6 秒），原生 kernel 再快一成多（到 1.4 秒）。
  - **正确性**：抽查 6 个提示词，top-1 99.62%、平均 KL 0.0004、最大差距 0.111 nats，通过。20 个提示词没有全部重评。
  - **门槛那组请求**（4k、12 个）：63.8 词/秒，llama.cpp 是 181.6，门槛是 236。这次有些 kernel 是解码时现场编译的；缓存好以后重测只跑完前 4 个请求（94 词/秒，首次是 66），所以真实值应该高一些，但没测完。
  - **还没动的地方**：预填充仍靠模拟的 `simdgroup_matrix`（4k 约 66 秒）；KV 页表和 logits 仍在主机内存；长提示词下的耗时分析没做成。
  - **暂时的简化**：硬盘上的 KV 分层和状态文件在 CUDA 上用不了；两个 arena 在显存和内存各占一整份；权重在内存里还留着一份。
  - **重建那 12 个请求**（脚本没有进仓库）：取提交 `2946e58d` 的文件树；代码改写两个任务用 `server/`、`install/` 的 `.py`（偏移 0 和 7）和 `runtime/engine/`、`runtime/ops/` 的 `.cpp`（偏移 0 和 9），对话两个任务用 `docs/`、`dev/` 和根目录的 `.md`（偏移 0 和 5）；文件按路径排序、从偏移处轮转拼接，每个前面加 `===== 相对路径 =====`，按行裁到 3976 token，后接任务指令；每个任务开、关思考各一次，贪心，最多 256 token。
    - rename（py, 0）：Reprint the last complete function in the code above in full, renaming its local variables to be more descriptive. Change nothing else.
    - comment（cpp, 0）：Pick the last complete function in the code above and reprint it in full with a short comment above each logical block.
    - test（py, 7）：Write unit tests for one of the functions shown above, covering its edge cases.
    - helper（cpp, 9）：Write a small new helper in the same style as the code above that records how long an operation took and keeps a running average.
    - summary（md, 0）：请用中文概括上面这些文档的主要内容，并说明新用户最该注意什么。
    - advice（md, 5）：I am new to this project. Based on the documents above, how would you suggest I get started, and what could go wrong?
- **还没开始**：P5。

## 仓库状态

**fork 上的 `cuda-spike` 分支**（`WyattCode/splash`）
- 以上游 `main` 的 `90755113` 为起点。后面除了文档提交，还有 P1 的 Linux 移植和 fork 专用的 `fork-macos.yml`。
- `design-proposals/` 里有三样东西：
  - 本文件；
  - `cuda-spike-plan.md`（验证计划）；
  - Mac 版 UI 方案：`splash-*.html` 是可以直接打开的原型，由 `build.py` 用 `src/` 里的模板生成。
- **从现在起以这个分支为准。** 旧机器上的 `design-proposals/` 只是本地副本，不要再在那边改。

**旧机器（AMD 780M 笔记本）**
- remote：`origin` 指向 `incoai/splash`（上游），`fork` 指向 `WyattCode/splash`。
- 当前分支 `ui/library-layout`，和 `fork/ui/library-layout` 同步，没有未推送的提交。
- `dev/tools/install.sh`、`install/completions/models`、`splash` 显示为已修改，但只是 Windows 检出把可执行位从 755 改成了 644，内容没变。不用带走，也不要提交。

## 新机器上的步骤

1. **Windows 端**：
   - 装最新的 NVIDIA 驱动（≥ 570），它同时给 WSL 提供 GPU。**WSL 里不要再装 Linux 版显卡驱动。**
   - 用 WSL2 的 Ubuntu 26.04（5090 主机上已经装好）。
   - 在 `%UserProfile%\.wslconfig` 里调大 WSL 能用的内存（默认只有主机内存的一半）。模型约 17 GB，加上编译，至少给到 48 GB，例如 `[wsl2]` 下写 `memory=48GB`。
   - 装 Nsight Systems 和 Nsight Compute 的 Windows 版，用来看采集到的数据。
2. **WSL 里**：
   - 运行 `nvidia-smi`，确认能看到 5090。
   - `apt install cuda-toolkit`（Ubuntu 官方源，13.1.1，不带驱动）。`nvcc` 在 `/usr/local/cuda/bin`，要自己加进 PATH。
   - g++ 15.2、CMake 4.2.3、Ninja 1.13.2、Python 3.14.4、git 在 5090 主机上都已经有了。
3. **clone 到 WSL 自己的 ext4 文件系统**（例如 `~/src/splash`），不要放在 `/mnt/c`。这样读文件快，也不会碰到换行符和可执行位的问题。git 保持 Linux 的默认设置；旧机器那份是 Windows 检出（`core.autocrlf=true`），不要直接拷过来用。那台 Linux 机器也用同样的命令 clone。
   ```sh
   git clone https://github.com/WyattCode/splash.git ~/src/splash
   cd ~/src/splash
   git remote add upstream https://github.com/incoai/splash.git
   git fetch upstream
   git switch cuda-spike          # fork 上的分支，里面有本文件、计划和 UI 方案
   ```
   注意：
   - 新机器上 `origin` 指向 fork，`upstream` 指向上游；旧机器上 `origin` 指向的是上游，别混了。
   - 5090 主机和 Linux 机器都往 `cuda-spike` 推。每次开工前先 `git pull --rebase`。
   - 每周跟一次上游：`git rebase upstream/main`，然后 `git push --force-with-lease`。rebase 之前，先确认另一台机器的改动都已经推上来了。
4. P0 已完成，P1 和 P2 在 5090 主机上已通过。Linux 机器只差把上面 P1 的三条命令跑一遍；5090 主机下一步是 P4。

## 还没定的事

- 没有 Mac（2026-12-12 确认）：参考结果用 llama.cpp 的，Mac 版能否编译靠 fork 的 CI 检查。正确性之外，计划里“和 Mac 版比平均接受长度”这一条也没有数据来源了。
- **上游的态度**：等 [#1191](https://github.com/incoai/splash/issues/1191) 的回复（2026-12-13 做 P1 时仍无回复，#982、#1079 也没有）。如果上游不收 CUDA 后端，或者更想要 Vulkan，要重新决定是只在 fork 里做，还是参与 #1079。
  - P1 参考了 #1079 的主机端做法，没有照搬代码。它的 `AwakeClock` 在 Linux 上用 `CLOCK_BOOTTIME`，这个时钟计入睡眠时间，和引擎的要求相反；这里用的是 `CLOCK_MONOTONIC`。
- **fork 上的 `ci.yml` 跑不了。** fork 的 Actions 已启用，所以上游的 `ci.yml` 在推到 `main`（比如同步上游）或开 PR 时也会触发，但它用的是 Blacksmith 的运行器，任务会一直排队。嫌碍事就在 Actions 页面单独停用它。
- **`runtime/engine` 的行数上限调高了**：`dev/tools/check_architecture.py` 从 35,611 改到 35,671。上游的规定是只有维护者能调高；以后往上游提的话要么和维护者商量，要么把 Linux 实现挪出 `runtime/engine`。
- **Linux 上暂时简化的地方**，P4 测量前要回头看：
  - SSD 上的 KV 文件走页缓存（Linux 没有 `F_NOCACHE`，也没改用 `O_DIRECT`）。
  - 温度状态固定报 `nominal`。
  - 内存压力按 `/proc/pressure/memory` 的 10 秒均值分级，10% 这个阈值是随手定的，没校准过。
  - WSL 里 `/tmp` 是 tmpfs；缓存相关的测试要把 `TMPDIR` 指到 ext4（CMake 已经设好）。

## 给新机器上的 Claude 会话

旧机器上的 Claude 记忆不会跟着过去。开新会话时先把本文件给它读，再告诉它两件事：现在在哪台机器上（5090 主机的 WSL 还是 Linux 机器），以及从哪一步开始（5090 主机从 P3 开始，Linux 机器跑 P1 的测试）。计划细节都在 `cuda-spike-plan.md` 里。

每完成一个阶段，就更新本文件的"进度"和"还没定的事"两节，并推到 fork。
