# tela-rocm → AMD RX 7700 XT (`gfx1101`) 移植交接与分阶段执行手册

> 建档时间：2026-12-27（`dashone`）  
> 上游基线：`renatofrlopes/tela-rocm`（`upstream`，原面向 Windows + AMD RDNA4 `gfx1201` RX 9070）  
> 个人仓库：`zhangbawan/tela-rocm`（`origin`）  
> 工作分支：`feature/dashone/antigravity/gfx1101-port`（基于 `origin/main`，禁止直接向 `main` 提交）

---

## 0. 交接约束（必须遵守）

1. **当前项目处于「筹备待命态」**：未经用户在对话中明确指定阶段（如“执行阶段 0”），**严禁**自动安装工具链、升级显卡驱动、下载模型、编译或修改系统配置。
2. **`dashone` 磁盘落盘红线**：**严禁向 `C:` 盘安装大体积工具链或缓存**。VS 2022 Build Tools、AMD HIP SDK 7.2 等开发工具一律安装至 NVMe **`H:\Apps\`**，构建缓存/临时文件放 `H:\DevCache\`，模型放 **`G:\`**，且**不使用软链接（`mklink`）**。
3. **Git 分支规范**：禁止直接在 `main` 上修改/提交/推送；所有移植改动留在 `feature/dashone/antigravity/gfx1101-port` 分支，提交信息一行简述，不加 `Co-Authored-By` 等工具尾注。
4. **驱动与反作弊红线**：若后续涉及升级 AMD 显卡驱动，重启后**必须立即复核并重新关闭 `RX 7700 XT` 的 `EnableUlps=0`**（否则空载掉驱动可能复发）；严禁改动无关的代理/网络服务（`v2rayN`/`xray`/`Tailscale`/`MacNasDirect`/`Syncthing`）。
5. **与 `video-studio` 生产主线隔离**：本仓库为独立实验项目，**不得改动 `H:\workspace\video-studio` 稳定主线**（`video-studio` 继续走 Colab 出片 + 本机 ComfyUI Qwen 换装 + RIFE 补帧）。

---

## 1. 目标与背景

将社区移植版 `renatofrlopes/tela-rocm`（基于 `sfumato-ai/tela` 的 C++20 / HIP 引擎，零 Python 运行时，支持 MiniMax-H3 `Ref2VA` / `FL2VA`、W4A8/INT8 量化、Plato Keys、SeedVR2 超分与 `tela studio` 网页端）从 **RDNA4 (`gfx1201`, RX 9070 16 GB)** 移植并适配到 `dashone` 本机的 **AMD Radeon RX 7700 XT（RDNA3 `gfx1101`, 12 GB VRAM）**。

- **技术可行性结论**：`tela-rocm` 在 AMD 上已伪装成 `sm_86`（RTX 3090 路径），主力走 **W4A8 + INT8 + BF16**（不依赖 FP8 与 Blackwell NVFP4），这三种精度正好都在 RDNA3 (`gfx1101`) 原生矩阵加速硬件能力范围内。
- **核心预期边界**：`dashone` 为 **12 GB 显存 + 31.1 GB 系统内存**（比原作者的 16 GB RX 9070 紧 4 GB），大分辨率视频仍会触发 host RAM 流式换入换出；定位为**可止损的技术实验与本地备选方案**，完成后以实测耗时对比 Colab 决定去留。

---

## 2. `dashone` 硬件与环境基线（2026-12-27 切核显后实测）

| 项目 | 实测状态 |
| --- | --- |
| **操作系统** | Windows 11 专业版（10.0.26200），hostname `dashone` |
| **CPU 与核显** | AMD Ryzen 7 7800X3D；核显 `AMD Radeon(TM) Graphics` 已接 **主板 MSI MAG B650M MORTAR 背板 DP 1.4 口**，直出 **`2560 × 1440 @ 240 Hz`** |
| **独显** | `AMD Radeon RX 7700 XT`（RDNA3 **`gfx1101`**, 12 GB VRAM, **27 CU**），**0 显示器挂载**（12 GB 显存 100% 干净专供算力） |
| **稳态与电源** | RX 7700 XT 注册表 `EnableUlps = 0`（核显 `1`）；当前 `平衡` 电源计划交流电 PCIe ASPM = **`0x0`（关闭）**；`GPU-TempLogger` 正常运行 |
| **双卡枚举序号（切线后）** | • **ROCm / HIP**：`0` = 核显（`gfx1036`, 1 CU），**`1` = RX 7700 XT（`gfx1101`, 27 CU）** — 运行 `tela.exe` **必设 `HIP_VISIBLE_DEVICES=1`**<br>• **Vulkan**：`0` = 核显，**`1` = RX 7700 XT** |
| **内存与 NVMe 空间** | RAM `31.1 GB`；`G:` 剩余约 `235 GB`、`H:` 剩余约 `171 GB`（`C:` 仅约 `56 GB`，勿装大工具链） |
| **已有构建工具** | `cmake`（`H:\Apps\WinLibs\mingw64\bin\cmake.exe`）、`ninja`（`H:\Apps\WinLibs\mingw64\bin\ninja.exe`）、`git`（`H:\Apps\Git\cmd\git.exe`） |
| **缺失工具（阶段 0 安装）** | 1. **VS 2022 Build Tools**（仅「使用 C++ 的桌面开发」工作负载，建议落 `H:\Apps\VS2022BuildTools`）<br>2. **AMD HIP SDK 7.2 for Windows**（建议落 `H:\Apps\ROCm\7.2`，配 `HIP_PATH`） |
| **显卡驱动** | 当前 `32.0.13066.12`（`2025-06-10`, Adrenalin 25.x）。**阶段 1 先测现有驱动能否直接跑通 HIP SDK 7.2**；若报 `no ROCm-capable device is detected` 再征得用户确认升级至 Adrenalin **`26.1.1+`**。升级重启后**必重跑**：<br>`Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\0000' -Name EnableUlps -Value 0` |
| **可复用现有模型**（`G:\Comfy-Desktop\ComfyUI-Shared\models\`） | • `vae\minimax_h3_video_vae_fp16.safetensors`（`4.85 GB`）<br>• `vae\minimax_h3_audio_vae_fp32.safetensors`（`0.56 GB`）<br>• `text_encoders\qwen3vl_8b_w4a8.safetensors`（`5.88 GB`，可配 Plato Key 替代 25.6 GB 32B 编码器）<br>*(阶段 3 才需额外下载 `MiniMax-H3-INT4` ~`11.8 GB` + 对应 Plato Key ~`41–81 MB`)* |

> 补充记录：`C:\Windows\LiveKernelReports\WATCHDOG\` 在 `2026-12-26 14:04–14:57` 曾产生 5 个轻量通用 `WATCHDOG-*.dmp`（未升级为 `AMD_WATCHDOG` 掉驱动），阶段 1/2 压测算子时需留意是否复现超时。

---

## 3. RDNA4 (`gfx1201`) → RDNA3 (`gfx1101`) 关键代码地图

### 3.1 架构核心差异（WMMA 寄存器布局）

| 维度 | RDNA4 (`gfx1201` / RX 9070) | RDNA3 (`gfx1101` / RX 7700 XT) |
| --- | --- | --- |
| **原厂精度** | FP8 / INT8 / INT4 / BF16 / FP16 | **INT8 / BF16 / FP16**（无原生 FP8 / NVFP4） |
| **Wave 宽度** | wave32 | wave32（与 CUDA warp 1:1 映射） |
| **WMMA 片段布局** | **非复制分区**：lanes 0–15 持 `K=0..7`，lanes 16–31 持 `K=8..15`（8-byte / 2 VGPR） | **半波镜像复制**：lanes 0–15 与 lanes 16–31 持相同完整 16 元素操作数（宽度翻倍，寄存器压力更大） |
| **Builtin 语法** | `__builtin_amdgcn_wmma_*_w32_gfx12(...)` | `__builtin_amdgcn_wmma_*_w32(..., opsel)` |

### 3.2 构建与核心文件清单

- **构建入口（必改）**：
  - `native/hip/hip.cmake`：默认 `set(CMAKE_HIP_ARCHITECTURES gfx1201)` → 改为参数化支持 `-DCMAKE_HIP_ARCHITECTURES=gfx1101`（或自动读取传参）。
  - `native/hip/build.cmd`：默认硬编码 `C:\Program Files (x86)\Microsoft Visual Studio\2022\...` 与 `C:\Program Files\AMD\ROCm\7.2\` → 改为优先读取环境变量或探测 `H:\Apps\` 自定义路径，并支持透传 `-DCMAKE_HIP_ARCHITECTURES=gfx1101`。
- **HIP 兼容层与兜底层**：
  - `native/hip/include/tela_hip/runtime.h`：伪装 compute capability `8.6`（RTX 3090 路径）及 64 KB LDS 限制。
  - `native/hip/include/tela_hip/wmma.h`：核心 INT8 WMMA 封装（仅 ~32 行，当前直调 `_w32_gfx12`）。
  - `native/hip/include/tela_hip/ptx_emu.h`：PTX 软件模拟兜底层，**阶段 1 用来零重写快速跑通并与阶段 2 逐位对拍精度基准**。
  - `native/hip/src/blas_hip.cu`：`hipBLASLt` + `hipBLAS` 稠密 GEMM 回退与大 M 行分块。
  - `native/hip/src/launch_profiler.cpp`：`TELA_HIP_PROFILE=<tsv>` 逐核 GPU Event 耗时剖析器。
- **阶段 2 热路径算子（按预期收益排序）**：
  1. `native/src/kernels/linear/w4a8_wmma.cuh`（W4A8 主力 GEMM + 融合 SwiGLU + BF16 WMMA LoRA）
  2. `native/src/kernels/linear/int8.cu`（INT8 WMMA GEMM / Gate / SwiGLU / QKV+RoPE epilogues）
  3. `native/src/kernels/attn/dense.cu`（DiT INT8 Sage 注意力 `attend_dense_wmma`）
  4. `native/src/models/h3/kernels/video_vae_attn.cu`（视频 VAE 解码 INT8 注意力 `attend_dec_wmma`）
  5. `native/src/kernels/attn/spark/exact.cu`（Spark 精确稀疏/稠密注意力 `exact_sparse_wmma` / `exact_dense_wmma`）
  6. `native/src/kernels/conv/convolve.cu` & `native/src/kernels/conv/conv3d_bf16.cu`（3D 卷积隐式 GEMM）
- **现成精度单测（阶段 1/2 闭环核心）**：
  - `l0`：`kernels_linear_int8`、`kernels_linear_w4a8`、`kernels_linear_bf16`、`kernels_linear_int4`、`conv3d_bf16_matrix`、`dense_gemm_tall_m`、`vae_dec_attn`、`liteca_kernels`、`plato_key_gpu`、`seedvr2_ops`、`video_vae_patch_and_conv3d` 等 50+ 项。
  - `l1`：`kernels_attn_dense`、`kernels_attn_spark`、`kernels_conv_convolve`。

---

## 4. 五阶段执行蓝图与止损闸门

| 阶段 | 工作内容 | 主导方 | 验收标准 | 止损闸门 |
| --- | --- | --- | --- | --- |
| **阶段 0：前置环境** | 确认并安装 VS 2022 Build Tools（C++）与 AMD HIP SDK 7.2 到 `H:\Apps\`；更新 `build.cmd` / `hip.cmake` 支持自定义路径与 `gfx1101` | 用户授权安装，AI 配环境与脚本 | `vcvars64.bat`、`clang++.exe`、`HIP_PATH` 就位，`C:` 盘无大体积增量 | 若用户放弃安装或磁盘策略变更则暂停 |
| **阶段 1：兜底层最小冒烟（0 模型下载）** | 以 `-DCMAKE_HIP_ARCHITECTURES=gfx1101` 编译，RDNA4 专属 WMMA 分支先切回 `ptx_emu.h` + `hipBLASLt`；跑 `HIP_VISIBLE_DEVICES=1 tela.exe doctor` 与基础 `l0` 单测 | AI 主导 | `doctor` 正确识别 `RX 7700 XT`；基础 `l0` 单测通过且**不掉驱动** | 若现有驱动报错不兼容且用户不愿升驱动，或冒烟即触发频繁 TDR/死机 → **立即止损** |
| **阶段 2：逐个移植 RDNA3 WMMA 热路径** | 按 `w4a8_wmma.cuh` → `int8.cu` → `dense.cu` / `video_vae_attn.cu` → `spark/exact.cu` → `convolve.cu` / `conv3d_bf16.cu` 顺序重写 `gfx1101` WMMA 布局，每改完一个核即编译查 VGPR 溢出并跑对应 `l0/l1` 单测对拍 FP64 / `ptx_emu` | AI 自动循环（改代码→编译→查溢出→跑单测） | 对应 `l0/l1` 单测全绿，无热循环寄存器大面积溢出，耗时较兜底层显著下降 | 单核遇到硬件/编译器幽灵并发 bug 且两轮未定位 → 保留 `hipBLASLt`/`ptx_emu` 稳定回退分支 |
| **阶段 3：短片端到端实测** | 用户下载 `MiniMax-H3-INT4`（~11.8 GB）与 Plato Key 到 `G:`，复用现有 `video_vae_fp16`、`audio_vae_fp32`、`qwen3vl_8b_w4a8`；跑 `512×512 · 25–39 帧` 带声音短片 + `TELA_HIP_PROFILE` 抓耗时与峰值显存/内存 | 用户下权重，AI 实测与剖析 | 成功输出可播 MP4（带音轨），拿到真实耗时与流式换页数据 | 若 12 GB 显存 + 31 GB 内存导致严重换页抖动或单段耗时远劣于预期 → 评估止损 |
| **阶段 4：深优或收口** | 针对 `TELA_HIP_PROFILE` 前 2 名瓶颈继续压榨；按需实测 `Ref2VA` + `Character Swap V1.5 + 8步 Turbo` LoRA 兼容性；对比 Colab 成本后决定留用、提 PR 或归档 | 用户拍板 | 产出对比结论文档与可复现构建脚本 | — |

---

## 5. 可直接复制的启动提示词（给新项目会话使用）

- **启动阶段 0**：
  > 请按 `docs/GFX1101_HANDOFF.md` 执行**阶段 0**：先只读核对 `H:\Apps\` 剩余空间与安装路径，列出 VS 2022 Build Tools（C++ 工作负载）与 AMD HIP SDK 7.2 for Windows 的精确安装命令/步骤并等我确认后再装；同时不要动显卡驱动。
- **启动阶段 1**：
  > 请按 `docs/GFX1101_HANDOFF.md` 执行**阶段 1**：先改造 `native/hip/hip.cmake` 与 `native/hip/build.cmd` 支持 `gfx1101` 和 `H:\Apps\`，把 RDNA4 专属 WMMA 分支在 `gfx1101` 下先切回 `ptx_emu.h` + `hipBLASLt` 兜底层，编出 `tela.exe` 并设 `HIP_VISIBLE_DEVICES=1` 实测 `doctor` 和核心 `l0` 单测（若触发驱动不兼容或 TDR 立刻停下汇报）。
- **启动阶段 2（逐核移植）**：
  > 请按 `docs/GFX1101_HANDOFF.md` 执行**阶段 2**：先从 `wmma.h` + `native/src/kernels/linear/int8.cu` 与 `w4a8_wmma.cuh` 开始，适配 RDNA3 (`gfx1101`) 的半波复制 WMMA 布局，每改完一个核就编译检查 VGPR/LDS 溢出并跑通对应 `l0` 单测；把改动和耗时对比记录下来。
- **启动阶段 3**：
  > 我已把 `MiniMax-H3-INT4` 和 Plato Key 下载到 `G:\` 了，请按 `docs/GFX1101_HANDOFF.md` 执行**阶段 3**：复用现有 VAE 与 `qwen3vl_8b_w4a8`，开 `TELA_HIP_PROFILE` 跑一条 `512×512 · 25 帧` 短片并汇报耗时、峰值显存/内存与瓶颈 Top 5。
