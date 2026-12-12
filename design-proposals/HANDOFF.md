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
- **还没开始**：P1 及以后。引擎代码一行没改。

## 仓库状态

**fork 上的 `cuda-spike` 分支**（`WyattCode/splash`）
- 以上游 `main` 的 `90755113` 为起点，后面只有文档提交，没有代码改动。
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
4. P0 已完成，两台机器都从 **P1** 开始。

## 还没定的事

- 没有 Mac（2026-12-12 确认）：参考结果用 llama.cpp 的，Mac 版能否编译靠 fork 的 CI 检查。正确性之外，计划里“和 Mac 版比平均接受长度”这一条也没有数据来源了。
- **上游的态度**：等 [#1191](https://github.com/incoai/splash/issues/1191) 的回复。如果上游不收 CUDA 后端，或者更想要 Vulkan，要重新决定是只在 fork 里做，还是参与 #1079。

## 给新机器上的 Claude 会话

旧机器上的 Claude 记忆不会跟着过去。开新会话时先把本文件给它读，再告诉它两件事：现在在哪台机器上（5090 主机的 WSL 还是 Linux 机器），以及从哪一步开始（现在两台都从 P1 开始）。计划细节都在 `cuda-spike-plan.md` 里。

每完成一个阶段，就更新本文件的"进度"和"还没定的事"两节，并推到 fork。
