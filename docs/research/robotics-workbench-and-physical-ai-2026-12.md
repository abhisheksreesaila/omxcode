# Progressing the GPU Robotics Workbench (`omxplorer` + `omxcore.robot`) and Choosing the Right Physical AI Thesis for Modular Research

**Date:** 2026-12-07  
**Status:** Primary-source technical investigation for Abhishek Sreesaila's Modular Research Year-1 proposal (`omxlabs.tech/modular/`).  
**Local baselines audited:**
- `/home/abhisheksreesaila/Projects/omxlabs/omxcore/robotics.html` (concepts, moments index, M0 `0.36` phrase-search negative result, `0.744` by-example R-precision)
- `/home/abhisheksreesaila/Projects/omxlabs/omxcore/robotics-limits.html` (ABI v2 error codes, GPU/Host/Arrow budgets, codec/format/SQL limits, planned C symbols)
- `/home/abhisheksreesaila/Projects/omxlabs/omxcore/robotics-plugins.html` & `robotics-c-api.html` (`include/omxcore_robot.h`, `OMX_CAP_DEVICE_INPUT`, `omx_frames_view`, `omx_embedder`, `omx_decoder`, `omx_reader`)
- `/home/abhisheksreesaila/Projects/mxapp/mojo-ui/docs/omxplorer-pitch-deck.html` (63,344 DROID runs, 16.8M rows, `0.10 ms` GPU search, `omxcode` automatic MCP tool symmetry)
- `/home/abhisheksreesaila/Projects/mxapp/mojo-ui/docs/briefs/modular-research-microsite.md` (draft Year-1 agenda & kill criteria)
- `/home/abhisheksreesaila/Projects/mxapp/mojo-ui/docs/research/max-pytorch.md` (MAX 26.6/26.7 architecture, removal of TorchScript/ONNX in 25.4–25.5, `.mef` & `libmax.so` C API)

---

## Executive Verdict & Modular Research Interview Defense

### 1. The Verdict in Three Sentences
1. **On the Workbench (Q1):** Neither **Foxglove** (cloud ETL + Temporal/KEDA GPU workers + S3 LanceDB IVF + CPU DataFusion), nor **Rerun** (Rust CPU `ChunkStore` + HTTP/2 `Redap` + external Python/PyTorch `RerunIterableDataset`), nor **NVIDIA Isaac/Omniverse** (simulation/generation monolith with Python export glue) executes **video decode, neural embedding/rollout, relational SQL, exact vector joins, and agent-callable UI controls inside a single zero-Python GPU address space**. `omxcore.robot` (`include/omxcore_robot.h` ABI v2) *already* wires NVDEC planar RGB device pointers (`OMX_CAP_DEVICE_INPUT`) directly to plugins—its highest-leverage Year-1 move is replacing the Python-only `embeddinggemma` bridge with a **zero-Python C/Mojo `libmax.so` temporal clip & rollout plugin (ABI v3)**, adding **NVDEC H.264/HEVC + macOS VideoToolbox + native `MCAP`/`OpenUSD` readers**, and closing **CPU TPC-H to `>= 1.0x` DuckDB parity**.
2. **On the Physical AI Model Transition (Q2):** **Do not pitch pure JEPA ("Physical AI Without the LLM Pill") as an ideological bet against VLAs.** Primary sources from 2025–2026 show the frontier has *converged* on two-rate hybrid architectures (`VLA-JEPA` `arXiv:2602.10098`, `GR00T N1.5` FLARE, `GR00T 2` Nov 2026 World-Action Model) because pure `V-JEPA 2 / 2.1` lacks a text encoder, requires a goal image at test time, suffers visual-entropy confounding in raw unconditioned prediction error (`arXiv:2611.01815`), and runs CEM planning at **14–16 seconds per action (`~0.07 Hz`)** (`arXiv:2506.09985`, `arXiv:2603.14482`) versus **30–120 Hz (`38–73 ms/chunk`)** for KV-cached flow-matching Action Experts (`pi0` / `pi0.5`, `GR00T`, `SmolVLA`).
3. **What Abhishek Can Authentically Defend to Lattner, Dakkak, Davis, and Hagog:** Lead with **Option C (Empirical Zero-Python MAX Multimodal ABI & Sim-to-Real Eval Engine)** as the unifying research instrument, paired with **Option B + A at the compiler/kernel layer**. Concretely: use `omxcore` + `omxplorer` + `libmax.so` to run the first zero-Python head-to-head benchmark across 63,344 DROID episodes + Isaac Lab `OpenUSD`/`MCAP` traces comparing `V-JEPA 2.1` dynamics, `pi0.5`/`SmolVLA` action-expert latents, and `Cosmos-Embed1` tokens—and target **Fused Multi-Step Flow-Matching ODE + Shared Prefix-KV + Phase-Persistent Sparse-MoE Action Experts** (extending `omxpert`'s 79% top-30% expert locality directly into Physical AI across NVIDIA + Qualcomm Snapdragon unified memory) alongside **Slot-Compressed Batched Latent-MPC Verification** as the flagship Modular Research compiler papers.

### 2. Critical Pre-Interview Audit of `modular-research-microsite.md` (Three Whiteboard Traps to Fix Now)
Before sending `omxlabs.tech/modular/` to `research@modular.com`, tighten three claims in `docs/briefs/modular-research-microsite.md` (Act II, lines 20–26) that a compiler or ML systems interviewer can challenge from primary sources:

| Current Draft Claim in `modular-research-microsite.md` | Primary-Source Trap | Calibrated, Bulletproof Replacement |
| :--- | :--- | :--- |
| **"Motivated by the M0 `0.36` static-text failure... index 63k+ robot episodes by `V-JEPA 2.1` latent dynamics"** | **Pure `V-JEPA 2 / 2.1` has no text encoder** (`arXiv:2506.09985`, `arXiv:2603.14482`). By itself it upgrades *by-example* temporal action retrieval (`ds.search(like=...)`), **not** text-phrase search (`ds.search(phrase=...)`). | State explicitly: `V-JEPA 2.1` tubelets fix temporal **by-example** action disambiguation, while text-phrase search (`P@10 > 0.60` target) requires benchmarking **`VL-JEPA`** (`arXiv:2512.10942`), a 4-layer **attentive probe**, and **`Cosmos-Embed1`** inside `libomx_max.so`. |
| **"Index 63k+ robot episodes by... prediction-surprise"** | **Raw unconditioned `V-JEPA 2` prediction error fails as a pure physical-surprise signal.** Hristov et al. (`arXiv:2611.01815`, NeurIPS 2026 Workshop) proved native L1 latent error is heavily confounded by texture/motion entropy (`57.51%` on IntPhys 2 vs `50%` chance). | Specify **action-conditioned counterfactual surprise**: measure `V-JEPA 2.1-AC` residual conditioned on actual commanded action $a_t$ minus a zero-action/static baseline, joined in `omxcore` SQL with proprioceptive gripper-width/torque predicates—and report raw vs. action-conditioned precision as a falsifiable experiment. |
| **"Online (50 Hz): fuse visual encode + 1,024-trajectory CEM latent-MPC rollouts... into one zero-host-sync MAX graph & Mojo megakernel (`<= 20 ms`)"** | **Violates Tensor Core FLOP roofline on dense patch tokens.** At $256^2$, `V-JEPA 2.1-AC` (300M predictor) processes 256 patch tokens/frame; 300 samples $\times$ 15 CEM iters $\times$ 8 steps takes **14 s/action** on RTX 4090 (`arXiv:2603.14482`, Table 5) because it executes ~5.5 PFLOPs. Scaling to 1,024 samples $\times$ 10 iters $\times$ 8 steps is ~15 PFLOPs—impossible inside a 20 ms (~3.3 TFLOP on RTX 4090) budget via kernel fusion alone. | Make **Slot / Object-Token Compression ($256 \to 4\text{--}8$ latent slots, $32\text{--}64\times$ token reduction) + 1–2 iter warm-started MPPI** a **mandatory mathematical precondition** for 20–50 Hz latent rollouts, OR run latent rollout verification at **2–5 Hz (System 2)** feeding a **50 Hz fused Flow-Matching Sparse-MoE Action Expert (System 1)**. |

---

## Part 1 — Progressing the Robotics Workbench (`omxplorer` + `omxcore.robot`) Past Foxglove, Rerun, and NVIDIA Glue

### 1.1 Where `omxcore.robot` + `omxplorer` Stand Today (Ground Truth Audit)
From `robotics.html`, `robotics-limits.html`, `robotics-plugins.html`, `robotics-c-api.html`, and `omxplorer-pitch-deck.html`:
- **What is already genuinely differentiated:**
  - **Single-process Mojo stack:** `omxcore` (13 MB zero-Python CPU/GPU SQL + `VectorIndex` engine, `1.77x` Linux / `2.01x` M4 Mac geomean speedup on 100 seeded SF1 queries; `0.7 ms` 10M-row 6-table RTX 3090 GPU join) + `omxcode` (every UI widget is automatically an MCP tool with zero second API) + `omxplorer` (63,344 DROID episodes, 16.8M telemetry rows, `0.10–1.0 ms` exact GPU vector search, synchronized video + 16-channel waveform cursor).
  - **Zero-copy GPU plugin contract already exists in C (`include/omxcore_robot.h`, ABI v2):** `omx_dataset_embed` decodes GOP batches on NVDEC into planar uint8 RGB (`n x 3 x H x W`) in CUDA memory and passes `omx_frames_view` (`on_device = 1`, raw CUDA device pointer) **with zero host copy** to any native `omx_embedder` declaring `OMX_CAP_DEVICE_INPUT`, guarded by pre-allocation memory budgets (`OMX_E_BUDGET` at 90% free VRAM, 90% `MemAvailable`, and 16 GiB / 50% RAM Arrow stream cap).
- **The exact bottlenecks documented in `robotics-limits.html`:**
  1. **Python-bound neural embedder split:** The only real neural embedder (`embeddinggemma`, 768-dim) is a Python plugin (`omxcore.plugins`). Because `mx` and native Mojo binaries link zero Python, native `mx robot` sees only `meancolor` (48-dim 4$\times$4 RGB mean on host CPU, `OMX_CAP_HOST_INPUT`, no `embed_text`).
  2. **Single-frame (`1-to-1`) `omx_embedder` signature & M0 `P@10 = 0.36` FAIL:** `embed_frames(self, const omx_frames_view *frames, float *out)` maps $n$ isolated frames sampled at `fps=1` to $n$ vectors. Single frames carry zero motion direction or contact transition, causing phrase search on 10 blind task paraphrases to fail (`P@10 = 0.36` vs `0.60` goal bar) on look-alike manipulation tasks, even though episode-mean by-example search reaches `R-precision = 0.744` across 1,851 episodes (`0.9–1.0` on real-robot sets).
  3. **Codec & platform gaps:** Built-in `nvdec` and `plugins/dav1d` decode **8-bit 4:2:0 AV1 only**; H.264 and HEVC return `OMX_E_UNSUPPORTED`, and Apple silicon lacks a `VideoToolbox` decoder plugin.
  4. **Format & export lock-in:** Only `LeRobotDataset v3` is built in (earlier LeRobot versions raise `VersionError`; `aloha_hdf5` is a Python `OMX_CAP_OWN_FRAMES` example; ROS 2 `MCAP`, `OpenUSD`, robomimic HDF5, and RLDS are absent; `omx_dataset_export` refuses non-LeRobot readers).
  5. **SQL, multi-GPU, & TPC-H gaps:** `VECTOR` columns support only `dot(v, ?)` (no group-mean `ds.search(like=...)` spelling in SQL, no vector projection or temporal window diffs); `device="cuda:1"` returns `OMX_E_UNSUPPORTED`; and full 22-query CPU TPC-H trails DuckDB at `0.56x–0.83x` due to correlated subqueries (Q17/Q21) and multi-way join ordering (Q5/Q7/Q8).

---

### 1.2 Primary-Source Teardown of Foxglove, Rerun, and NVIDIA Isaac / Omniverse / Cosmos

#### A. Foxglove (2026 Architecture: MCAP + Cloud DataFusion + LanceDB + `Cosmos-Embed1`)
- **What Foxglove does well (Primary sources: `mcap.dev`; Lujan & Blight, *Building semantic search for robotics data*, Dec 7, 2026; *Introducing Semantic Search*, Sep 2, 2026; *Grafana Integration*, Aug/Sep 2026):**
  - **Fleet & field operations standard:** `MCAP` is the universal append-only, chunk-indexed container for multi-schema ROS 2 / Protobuf / FlatBuffers messages (`mcap.dev`). On-robot `Foxlet` daemons (SQLite-backed `controller.db`) watch edge directories and stream recordings to Primary/Edge Sites, paired with WebRTC live teleop/inspection and a Grafana plugin for fleet health telemetry.
  - **Two-tier offboard Semantic Search (shipped Aug–Dec 2026):** Samples 1 fps frames for static image-text object/anomaly queries and multi-frame clips encoded with **NVIDIA `Cosmos-Embed1`** (`nvidia/Cosmos-Embed1-336p/448p`, 8-frame EVA-ViT-G + Q-Former + BERT text encoder) for temporal action search (e.g., *"package dropped"*).
  - **Cloud BYOS query stack:** Orchestrates GPU ingestion workers via **Temporal + KEDA Kubernetes HPA**, writes IVF-quantized vectors to **LanceDB** on customer S3/GCS buckets, and joins MCAP metadata/message predicates with vector search via **Apache DataFusion** `TableProviders` (using 10$\times$ over-retrieval + temporal IoU deduplication to collapse consecutive matching frames into episode ranges) (`foxglove.dev/blog/building-semantic-search-for-robotics-data`).
  - **Agentic workflows (Foxglove 3.0+):** Built-in Agent Sidebar, MCP server, and event-triggered *Automations* that auto-tag uploads and file Linear/Jira tickets.
- **Hard architectural gaps:**
  1. **Heavy distributed cloud ETL vs. instant local GPU exploration:** Requiring Kubernetes, Temporal, KEDA GPU pools, S3 object storage, and LanceDB means a researcher cannot drop 63,344 local runs onto a workstation GPU and query/re-embed interactively in one process.
  2. **LanceDB IVF index maintenance & partition skew bottleneck:** As Foxglove's own Dec 7, 2026 engineering post explicitly documents, continuous appends land *unindexed* in Lance tables—forcing slow brute-force scans if compacted too rarely, or write-commit conflicts, S3 partition-fetch stalls, and query-server OOMs when skewed embedding distributions overload IVF partitions (`foxglove.dev/blog/building-semantic-search-for-robotics-data`).
  3. **Row-oriented MCAP deserialization & CPU query execution:** MCAP packs opaque per-message payloads (CDR/Protobuf). Analytical aggregations across 16.8M+ numeric state rows joined with embeddings run on CPU DataFusion workers over S3 rather than compiled GPU SIMD/CUDA kernels in VRAM.
  4. **Zero sim-to-real physics or in-loop policy counterfactuals:** Foxglove treats models strictly as offboard cloud indexers; it cannot load an `OpenUSD` sim trace alongside a real run and execute a `.mef` policy head in-process to test counterfactual action chunks.

#### B. Rerun (`v0.25 -> v0.32–0.35+`, 2025–2026: `.rrd`, Arrow `ChunkStore`, `Redap`, and "The Data Layer Tax")
- **What Rerun does well (Primary sources: West, *The data layer tax for robot learning*, Apr 2026, `rerun.io/blog/data-layer-tax`; *A new data layer for robot learning*, `rerun.io/blog/data-layer-for-robot-learning`; crates `re_chunk`, `re_chunk_store`, `re_redap_client`):**
  - **Best-in-class multi-rate Arrow storage model:** Every `.rrd` recording is a stream of **Chunks** (`re_chunk` — Apache Arrow `RecordBatch`es tagged with `rerun:entity_path`, `rerun:component`, `rerun:id`), allowing "tall" chunks (1 kHz joint states) and "wide" chunks (3D point clouds, video references) without null-padding bloat. `ChunkStore` compacts micro-batches online (~384 KiB or ~4,096 rows) with $O(\log N)$ `latest-at` and `range` queries.
  - **Layered MCAP & LeRobot v3 workflows:** Natively ingests `.mcap` into Arrow chunk layers (`v0.25` $\to$ `v0.32+`) and supports **immutable base recordings with derived overlay layers** (embeddings, SAM 2 masks, reward scores like SARM) plus `LeRobotDataset v3` import/export.
  - **GOP-aware PyTorch DataLoader (`RerunIterableDataset`):** Rerun explicitly identified that random frame access on a 30-frame video GOP decodes an average of **15 frames to use 1 frame** (12$\times$15 = 180 frame decodes for a 3-camera, 4-history VLA sample!), introducing `BlockShuffle` and `VideoFrameDecoder` to amortize GOP decodes per segment block (`rerun.io/blog/data-layer-tax`, `rerun.io/docs/howto/dataloader`).
- **Hard architectural gaps:**
  1. **Still pays a two-runtime CPU $\leftrightarrow$ Python-GPU tax:** Rerun's `ChunkStore`, `re_dataframe`, and `Redap` catalog execute on **Rust CPU + Apache DataFusion** over host Arrow buffers, while neural embedding, reward scoring, and VLA policy evaluation run in an **external Python/PyTorch process** over IPC/gRPC. Decoded video and telemetry must still cross from Rust/host memory into Python/PyTorch GPU tensors.
  2. **60k-episode analytical ceiling in OSS local mode:** Local `ChunkStore` is an in-memory per-recording/small-catalog store; fleet-wide cross-episode vector + SQL analytics across 63,344 episodes requires standing up Rerun's commercial **Rerun DB / Redap** backend rather than running sub-millisecond compiled GPU SQL + exact GPU `VectorIndex` joins locally.
  3. **Viewer-first UI vs. automatic MCP symmetry:** Rerun's `egui`/`wgpu` viewer requires SDK scripting or blueprint APIs for automation, whereas `omxplorer` (`omxcode`) exposes every interactive UI control directly to agents over MCP by construction.

#### C. NVIDIA Isaac Sim (`v5.0–6.1`) / Isaac Lab (`v2.2–3.0`, `arXiv:2511.04831`) / Omniverse (`OpenUSD`, `NuRec`/`3DGUT`) / Cosmos
- **What NVIDIA does well (Primary sources: `arXiv:2511.04831`; `3DGUT` `arXiv:2412.12507`; `Instant NuRec` `arXiv:2607.14203`; `Cosmos` `arXiv:2501.03575`, `arXiv:2511.00062`, `arXiv:2606.02800`, `arXiv:2611.06627`; `NVIDIA-Omniverse-blueprints/cosmos-dataset-search`):**
  - **Real-to-Sim-to-Real physics & neural reconstruction:** `Omniverse NuRec` (`NVIDIA/NuRec`, `NVIDIA/instant-nurec`) reconstructs distorted fisheye/rolling-shutter robot logs in ~1.5 s into 3D Gaussian Splatting `.usdz` `OpenUSD` stages (`ParticleField` + PhysX / Warp-Newton collision meshes) via **3DGUT** (`nv-tlabs/3dgrut`), feeding massively parallel GPU RL/imitation in `Isaac Lab 3.0` (`isaac-sim/IsaacLab`) and photorealistic domain translation via `Cosmos-Transfer2.5` and `Cosmos 3` interactive simulators.
- **Hard architectural gaps:**
  1. **Generation monolith, zero cross-episode analytical workbench:** Isaac Sim/Lab generates synthetic rollouts at massive scale, and `cosmos-dataset-search` wraps `Cosmos-Embed1` + Milvus + cuVS microservices for video search, **but there is no unified analytical workbench** joining 63,344 real `LeRobot`/`MCAP` trajectories with 50,000 `OpenUSD` Isaac sim rollouts in SQL + synchronized video/telemetry to answer *"Why does policy v4 fail 38% more often on real specular boxes than in NuRec sim?"* Engineers still dump HDF5/Parquet and write multi-day Python glue scripts.
  2. **Strict NVIDIA CUDA / NIM hardware lock-in:** Tied exclusively to NVIDIA GPUs (PhysX/Warp/TensorRT/cuVS/NIM), offering zero portable execution path to Apple M-series Metal, AMD Instinct/Radeon, or Qualcomm Snapdragon (Oryon + Adreno + Hexagon unified LPDDR5X)—the exact multi-silicon mandate of Modular + Qualcomm (`Modular 26.7`).

---

### 1.3 Side-by-Side Comparison Table 1: Robotics Data & Workbench Stack (2026)

| Dimension | **Foxglove (2026 Cloud + Agentic 3.0)** | **Rerun (`v0.32–0.35+` / Redap / Rerun DB)** | **NVIDIA Isaac Lab 3.0 + Omniverse + Cosmos** | **`omxplorer` + `omxcore.robot` (Today -> Year-1 Target)** |
| :--- | :--- | :--- | :--- | :--- |
| **Primary Storage & In-Memory Model** | Row-oriented **MCAP** (`mcap.dev`) on S3/GCS BYOS + cloud **LanceDB** IVF partitions | `.rrd` **Apache Arrow `ChunkStore`** (~384 KiB / 4,096-row compaction) + MCAP layers | **`OpenUSD` (`.usd`/`.usdz`)** stages + NuRec `3DGUT` splats + HDF5/RLDS exports | **LeRobot v3** Parquet + MP4 (`0.2 s` 100M-row open) -> **Year 1:** + zero-copy **`MCAP`** & **`OpenUSD`** native C/Mojo readers |
| **Cross-Episode SQL + Vector Analytics (60k+ runs)** | Cloud **Apache DataFusion** (CPU) + LanceDB ANN (subject to IVF partition skew & compaction lag) | **DataFusion** (CPU) over `Redap` / commercial **Rerun DB**; OSS `ChunkStore` is RAM-bound | Separate **Cosmos Dataset Search** microservice (Milvus + cuVS); no unified telemetry SQL | **In-process compiled Mojo GPU/SIMD SQL + exact GPU `VectorIndex`** (`0.10–1.0 ms` over 63,344 runs; Year 1: `>=1.0x` full TPC-H parity) |
| **CPU-GPU Serialization & Video Decode Tax** | High: S3 fetch $\to$ Temporal/KEDA GPU worker decode $\to$ LanceDB write $\to$ CPU query server | Medium-High: Rust CPU `ChunkStore` / GOP `BlockShuffle` $\to$ IPC/host copy $\to$ Python PyTorch GPU | Low *inside* sim (PhysX/Warp GPU), **High** *post-sim* (export HDF5/MP4 $\to$ Python eval glue) | **Zero-copy in-process (`OMX_CAP_DEVICE_INPUT`)**: NVDEC VRAM RGB $\to$ **Year 1:** `libmax.so` `.mef` + H.264/HEVC/VideoToolbox + GOP VRAM ring-buffer |
| **Neural Embeddings & Action Search** | 1 fps image-text + **`Cosmos-Embed1`** 8-frame action search (cloud-managed pipeline) | User-computed external Python embeddings logged back as derived Arrow chunk layers | **`Cosmos-Embed1`** (256/768d) & **`Cosmos-Tokenizer`** in PyTorch/NIM microservices | Today: `meancolor` (C) + single-frame `embeddinggemma` (Python, M0 phrase `0.36` FAIL) -> **Year 1:** zero-Python **`libomx_max.so`** (`V-JEPA 2.1`, `Cosmos-Embed1`, VLA latents) |
| **Sim-to-Real Failure Comparison** | Side-by-side MCAP replay only; no `OpenUSD` physics or in-process policy execution | Visualizes URDF/meshes + overlays, but policy rollouts require external Python scripts | Generates `NuRec` `3DGUT` digital twins & `IsaacLab-Arena` evals, lacks interactive SQL trace diffing | **Year 1:** Join real `MCAP`/`LeRobot` & sim `OpenUSD` contact/pose tables in one GPU SQL query + live in-process `.mef` counterfactual replay |
| **Closed-Loop Agentic Debugging** | Foxglove 3.0 Agent Sidebar, MCP server, & webhook *Automations* over cloud recordings | Python/Rust SDK automation; viewer UI controls are not auto-exposed as MCP tools | Python/Omniverse Kit scripting; no lightweight MCP workbench | **1:1 UI = Agent (`omxcode`)**: every button/filter/scrubber is automatically an in-process MCP tool (`filter_rows`, `seek_video`, `replay_chunk`) |
| **Silicon Portability** | Cloud x86 + NVIDIA GPU workers; browser/Electron client | Rust CPU + `wgpu` viewer (cross-platform), ML tied to PyTorch/CUDA | **NVIDIA GPU lock-in** (CUDA / TensorRT / Warp / NIM) | **Mojo + MAX 26.7+**: NVIDIA CUDA, AMD ROCm, Apple M-series Metal, **Qualcomm Snapdragon (Oryon/Adreno/Hexagon)** |

---

### 1.4 Highest-Leverage Year-1 Systems & Kernel Roadmap for `omxcore.robot` + `omxplorer`
Ordered strictly by leverage against the limits documented in `/home/abhisheksreesaila/Projects/omxlabs/omxcore/robotics-limits.html`:

1. **ABI v3 Temporal Clip & Multimodal MAX Plugin (`include/omxcore_robot.h` + `plugins/max_multimodal/libomx_max.so`):**
   - **Why:** Fixes both the Python-only embedder bottleneck (`mx` cannot run `embeddinggemma`) and the M0 `P@10 = 0.36` single-frame failure in one architectural stroke.
   - **Exact C ABI addition:** Keep ABI v2 backwards-compatible (`omx_embedder.embed_frames`), and add `OMX_PLUGIN_ABI_VERSION = 3` capabilities `OMX_CAP_TEMPORAL_CLIP`, `OMX_CAP_ACTION_COND`, and `OMX_CAP_ROLLOUT` with a strided clip descriptor:
     ```c
     typedef struct omx_clips_view {
         int64_t        n_clips, window_t, channels, height, width; /* [N, T, 3, H, W] planar uint8 RGB */
         int32_t        on_device;                                  /* 1: CUDA/Metal/MAX device pointer */
         int64_t        device_id;
         const uint8_t *rgb_data;
         const float   *proprio_actions; /* optional [N, T, D_act] time-aligned state/action slice (NULL if unconditioned) */
         int64_t        action_dim;
     } omx_clips_view;
     ```
   - **Zero-Python `libmax.so` execution:** `libomx_max.so` loads compiled device-specific `.mef` artifacts via MAX's C API (`max/include/max/c`: `M_RuntimeContext`, `M_AsyncCompiledModel`, `M_AsyncTensor`, `M_loadSafetensors` / `M_loadGGUF`), wrapping NVDEC's device pointer directly into an `M_AsyncTensor` (`on_device = 1`) and writing both `vector` (`FLOAT[dim]`) and optional `surprise` (`FLOAT`, action-conditioned L1 latent prediction residual) directly into `omxcore`'s `moments` GPU table.

2. **Multi-Codec Hardware Video Decode + GOP Sliding-Window VRAM Cache:**
   - **Why:** Unblocks >90% of field ROS 2 `MCAP`, raw DROID MP4s, and Isaac Sim renders (which use H.264/HEVC rather than AV1) and eliminates the 15$\times$ random-access GOP decode amplification documented by Rerun (`rerun.io/blog/data-layer-tax`).
   - **What to build:**
     - Turn on `cudaVideoCodec_H264` and `cudaVideoCodec_HEVC` (8-bit & 10-bit P010 $\to$ planar RGB) inside `omxcore`'s built-in `nvdec` decoder (reusing the bit-exact integer YUV-to-RGB GPU kernel in `robotics.html`).
     - Ship `plugins/videotoolbox/libomx_videotoolbox.dylib` (`CVMetalTextureCache` zero-copy unified memory) to unblock the native macOS M4 GPU release promised in `omxplorer-pitch-deck.html` Slide 9, plus V4L2/Qualcomm VPU decode for Snapdragon Linux (`omxome`).
     - Add a **GOP ring-buffer in VRAM** during `omx_dataset_embed` and `ds.decode`: decode each GOP once sequentially and slice overlapping $T$-frame temporal tubelets (`T = 8` or `16` at 4–8 fps) in device memory without re-seeking keyframes.

3. **Zero-Copy Native Readers for `MCAP` and `OpenUSD` / Isaac NuRec (`plugins/mcap`, `plugins/openusd`) + Multi-GPU:**
   - **Why:** Connects `omxplorer` directly to production robot fleets (ROS 2 `MCAP`) and sim-to-real labs (`Isaac Lab 3.0` / `OpenUSD`) without Python ETL conversions.
   - **What to build:**
     - `plugins/mcap` (C/Mojo `omx_reader`): Memory-map `.mcap` chunk indices, zero-copy decode numeric CDR/FlatBuffers telemetry channels into streaming Arrow batches (bypassing the single-shot 16 GiB import cap via chunked paged tables), and expose `foxglove.CompressedVideo` byte offsets via `OMX_CAP_VIDEO_REFS` directly to `nvdec` without writing temporary `.mp4` files.
     - `plugins/openusd` (C/Mojo `omx_reader`): Read Isaac Lab / Omniverse trajectory layers (rigid-body poses, contact-force spikes, `NuRec` camera extrinsics, domain-randomization seeds) into `episodes` / `frames` tables so sim and real runs share identical SQL schemas.
     - Implement the planned C functions in `robotics-limits.html` (`omx_dataset_set_device`, `omx_dataset_set_budget`, `omx_dataset_describe`, `omx_dataset_decode_device`) and enable data-parallel multi-GPU embedding across `cuda:0..N-1` (e.g., `2x RTX 3090`).

4. **Multimodal Physical AI SQL + CPU TPC-H `>= 1.0x` DuckDB Parity:**
   - **Why:** Eliminates every SQL caveat in `robotics-limits.html` and `modular-research-microsite.md`.
   - **What to build:**
     - **CPU query planner:** Subquery decorrelation (fixing TPC-H Q17/Q21) and cardinality-aware multi-way hash-join ordering (fixing Q5/Q7/Q8) to lift full 22-query TPC-H geomean from `0.56x–0.83x` to **`>= 1.0x` vs. DuckDB**.
     - **First-class `VECTOR` SQL:** Give `ds.search(like=[3, 7])` a first-class SQL spelling (`mean_unit(vector)` aggregate + `cosine(v1, v2)` + window functions `l1_dist(pred_vector, lead(vector, 1) OVER (PARTITION BY episode ORDER BY t))`), enabling pure-SQL sim-to-real distribution drift and surprise queries across 63k+ episodes in `<5 ms` on GPU.

---

## Part 2 — Physical AI Model Transition: JEPA vs. VLA + Flow-Matching MoE vs. Model-Agnostic MAX Eval Engine

### 2.1 Option A — Latent World Models (JEPA Family: `V-JEPA 2`, `V-JEPA 2-AC`, `V-JEPA 2.1`, `LeJEPA`, `VLA-JEPA`)

#### Primary-Source Technical Facts
- **`V-JEPA 2` & `V-JEPA 2-AC` (Assran et al., Meta FAIR, June 2025 — `arXiv:2506.09985`; repo: `github.com/facebookresearch/vjepa2`):**
  - **Parameters & Pretraining:** Self-supervised masked spatiotemporal tubelet L1 prediction with 3D-RoPE on `VideoMix22M` (>1M hours of video): `ViT-L/16` (**304M**), `ViT-H/16` (**~600M**), `ViT-g/16` (**1.03B**). `V-JEPA 2-AC` freezes the 1B `ViT-g` encoder and post-trains a **~300M** (24-layer, 16-head) block-causal Transformer predictor on **<62 hours** of unlabeled DROID Franka trajectories at **4 fps (`256x256`)** conditioned on 7D end-effector delta actions.
  - **What it actually outputs:** Dense spatiotemporal patch embeddings $z \in \mathbb{R}^{N_{\text{patches}} \times D}$ (e.g., 256 spatial tokens/frame $\times$ width 1408 for `ViT-g`)—**not** a pooled text-aligned vector, **not** pixels, and **not** motor actions.
  - **Control loop & exact latency:** Receding-horizon Model Predictive Control (MPC) via the **Cross-Entropy Method (CEM)** minimizing latent L1 distance $\|\hat{z}_{t+T} - z_{\text{goal}}\|_1$ to an encoded **goal image**. With **800 candidate samples $\times$ 10 CEM iterations $\times$ horizon $T = 1$**, planning takes **16 seconds per action (`~0.06 Hz`)** on an RTX 4090 (vs. 240 seconds for pixel-diffusion Cosmos at 80 samples) (`arXiv:2506.09985`; `3 s` in matched `2603.14482` implementation).
- **`V-JEPA 2.1` (Mur-Labadia et al., Meta FAIR, March 2026 — `arXiv:2603.14482`; repo: `github.com/facebookresearch/vjepa2`):**
  - **Parameters & Architecture:** Scales from `ViT-B` (**80M**) and `ViT-L` (**300M**) to `ViT-g/16` (**1.01B** encoder + **55.4M** hierarchical predictor) and `ViT-G/16` (**~2B**, width 1664 at $384^2$) trained on `VisionMix-163M` using Dense Predictive Loss (supervising visible context + masked tokens) and Deep Self-Supervision across intermediate layers.
  - **Horizon & Planning Gains:** Dense spatial features suppress short-horizon drift, allowing CEM to extend from $T=1$ to an **8-step horizon (2 seconds at 4 Hz)** with **300 samples $\times$ 15 iterations**, raising real-robot Franka cup-grasping success from **60% (`V-JEPA 2-AC`) to 80%**—at a wall-clock latency of **14 seconds per action (`~0.07 Hz`)** (`arXiv:2603.14482`, Sec. 3.3).
- **`LeJEPA` (Balestriero & LeCun, Nov 2025 — `arXiv:2511.08544`; repo: `github.com/galilai-group/lejepa`):**
  - Replaces brittle collapse-prevention heuristics (EMA target nets, stop-grad, asymmetric schedules) with **SIGReg** (*Sketched Isotropic Gaussian Regularization* via random 1D projections), scaling cleanly up to `ViT-g` (**1.8B**). Used as a collapse-free representation backbone for compact latent planners (*LeWorldModel / LeWM*), not a standalone text-conditioned controller.
- **`VL-JEPA` (`arXiv:2512.10942`, Dec 2025) & `VLA-JEPA` (`arXiv:2602.10098`, Feb 2026; repo: `github.com/ginwind/VLA-JEPA`):**
  - `VL-JEPA` (**1.6B**: 304M `V-JEPA 2 ViT-L` + Llama-3 predictor) aligns video latents to text targets.
  - `VLA-JEPA` (**~3B**: `Qwen3-VL-2B` + frozen `V-JEPA 2` target encoder + flow-matching action head) **abandons test-time CEM search entirely**: it uses leakage-free JEPA latent world prediction during training to align the VLM's representations with physical transitions, then executes a **flow-matching action head at ~10 Hz** (interfacing with 20 Hz robot loops) (`arXiv:2602.10098`).

#### Verdict on Option A for `omxcore` + Modular Research
- **What it fixes in `omxcore`:** `V-JEPA 2.1` spatiotemporal tubelets directly solve single-frame `embeddinggemma`'s blindness to **motion direction and temporal state change** (`77.7%` top-1 on Something-Something-v2 look-alike directional actions), dramatically upgrading **`ds.search(like=clip)`** for drops, slips, and reversals.
- **Where pure JEPA falls short (4 hard limits):**
  1. **Cannot fix text-phrase `P@10 = 0.36` alone:** No text encoder without `VL-JEPA`, a supervised attentive probe (`arXiv:2506.09985` App. C), or a hybrid video-text embedder.
  2. **Raw prediction-error surprise is confounded (`arXiv:2611.01815`):** Hristov et al. (*When Does Latent Prediction Error Support Physical Surprise Claims in Video World Models?*, NeurIPS 2026 Workshop, `github.com/3-ml/jepa-surprise`) showed across IntPhys2, Physion++, PushT, and Kubric that raw `V-JEPA 2` prediction error responds more strongly to texture motion and rendering complexity than physical impossibility—requiring **action-conditioned baseline subtraction** rather than naive L1 error ranking.
  3. **Requires goal images & drifts past ~8 steps (2 s):** Autoregressive rollouts compound latent error beyond 8 steps (`arXiv:2506.09985`, `arXiv:2603.14482`) and require a visual goal frame rather than natural language instructions.
  4. **CEM MPC is 3 orders of magnitude slower than 50 Hz motor control:** `14–16 s/action` (`~0.07 Hz`) cannot control contact-rich dexterous manipulation directly without either extreme token compression (`256 -> 4..8` slots) or a fast System-1 reactive policy underneath.

---

### 2.2 Option B — VLA + Flow-Matching Action Experts & Sparse MoE (`pi0` / `pi0.5` / `openpi`, `GR00T N1/1.5/2`, `SmolVLA`, MoE-VLA)

#### Primary-Source Technical Facts
- **Physical Intelligence `pi0` (`arXiv:2410.24164`), `pi0.5` (`arXiv:2504.16054`), & Real-Time Chunking (`arXiv:2506.07339`; repo: `github.com/Physical-Intelligence/openpi`):**
  - **Dual-Expert Architecture (~3.3B total):** Routes vision + language prefix tokens through a **3B PaliGemma** VLM backbone and routes proprioception $q_t$ + noisy action chunk $A_t^\tau \in \mathbb{R}^{50 \times d_a}$ through a narrower **~300M Gemma Action Expert** (width 1024, MLP 4096) via block-wise causal attention.
  - **2–10 Hz Prefix KV Cache + 50 Hz Flow-Matching Execution:** The 3B VLM runs **once per chunk**, freezing its **Prefix KV Cache**. Only the 300M Action Expert runs inside the **$K = 10$ forward Euler ODE denoising steps** ($\Delta\tau = 0.1$), producing a 50-step (1-second) continuous action chunk in **~73 ms** on an RTX 4090 for **50 Hz** real-time dexterous control (`arXiv:2410.24164`), smoothed asynchronously across chunk boundaries via Real-Time Chunking (`arXiv:2506.07339`). `pi0.5` adds hierarchical semantic subtask prediction and knowledge insulation (`arXiv:2504.16054`).
- **NVIDIA `GR00T N1` (`arXiv:2503.14734`), `GR00T N1.5` (June 2025), & `GR00T 2` (Nov 2026 Whitepaper; repo: `github.com/NVIDIA/Isaac-GR00T`):**
  - **`GR00T N1` (2.2B):** 1.34B Eagle-2 VLM (**10 Hz** System 2) + ~860M Diffusion Transformer flow-matching action head (**120 Hz** System 1, `63.9 ms` per 16-step chunk on L40 BF16).
  - **`GR00T N1.5` (~3B):** Frozen 2.1B Eagle-2.5 VLM + DiT flow-matching head trained with **FLARE** (*Future Latent Representation Alignment* — a JEPA-style latent world-modeling loss alongside flow matching; `~56.3 ms` PyTorch latency).
  - **`GR00T 2` (Nov 2026 World-Action Model, 2B core DiT + frozen `Cosmos-Reason1` VLM + `Wan 2.1` Video VAE):** Jointly denoises 1–2 future video latent steps and 2–4 action-chunk steps (`152.8 ms` standard, **`38.4 ms` for distilled `GR00T 2 Turbo`** on RTX 5090; `124.0 ms` on 120W Jetson Thor), driving **50–60 Hz** controllers (`research.nvidia.com/labs/gear/gr00t-2`).
- **Hugging Face `SmolVLA` (`arXiv:2506.01844`, June 2025; repo: `github.com/huggingface/lerobot`):**
  - **~450M total** (compact `SmolVLM-2` backbone with layer skipping + **~100M** Flow-Matching Transformer action expert, $K=10$ Euler steps over 50-step chunks), sustaining **30 Hz (`33 ms`)** closed-loop control via `lerobot`'s asynchronous policy-server/executor queue on consumer GPUs and edge boards.
- **Mixture-of-Action-Experts (2025–2026 Primary Papers):**
  - **`AdaMoE`** (*Action-Specialized Mixture of Experts for VLA Learning*, `arXiv:2510.14300`): Sparsely expands flow-matching action experts via decoupled routers to scale multi-task capacity without violating real-time latency caps.
  - **`HiMoE-VLA`** (`arXiv:2512.05693`): Uses Action-Space MoE boundary layers + Heterogeneity-Balancing MoE inner layers to eliminate negative transfer across embodiments (single-arm, bimanual, humanoid).
  - **`PAMAE`** (Jun 2026) & ***Emergent Compositional Skills in MoE VLAs*** (`arXiv:2607.20771`): Show phase-aware MoE routers decompose manipulation into specialized primitive experts (reach, grasp alignment, contact insertion, release).

#### Direct Connection to Abhishek's `omxpert` & Unmet VLA Workbench / Compiler Needs
1. **`omxpert` Transfers 1-to-1 to Physical AI Action Experts:** In `omxpert`, Abhishek proved empirically on a 125B MoE (`Qwen3.8-Flash-Next`) that a narrow domain/user distribution activates **top 30% experts for 79% of tokens** (vs. 44% cross-user) and lifted decode `31.9 -> 49–54 tok/s` with a custom Mojo expert layer (while documenting the Day-4 `2.4–3.6x` two-lane PCIe slowdown). In Physical AI, **a deployed robot has one fixed physical embodiment and stays in one manipulation phase across an entire 0.5–2.0 s window ($10\text{--}100$ consecutive ODE denoising steps)**! That guarantees massive temporal expert locality in SRAM/L2 and unified LPDDR5X memory (`Snapdragon` Horizon-3 moonshot).
2. **What VLA Engineers Desperately Lack in Their Workbench Today:**
   - **Failure Attribution (System 2 Perception vs. Router vs. System 1 Action Trajectory):** Recent Oct–Nov 2026 studies—**`RESCUE`** (`arXiv:2610.13516`, evaluating 128,340 counterfactual branches at saved action-chunk boundaries for `pi0.5` and OpenVLA-OFT) and **Sobolewski et al.** (`arXiv:2610.27277`, CoRL 2026 Workshop, *Failure Attribution for VLA Models*)—prove that off-the-shelf loggers cannot separate *visual corruption / VLM misgrounding* from *action-head multimodality / chunk-boundary divergence*.
   - **In-Process Counterfactual Action-Chunk Replay:** In `omxplorer`, pausing DROID run `F00118` at $t = 12.50\text{ s}$ (230 ms before the drop at $12.73\text{ s}$) and invoking a `.mef` VLA action expert via `libmax.so` lets the engineer or MCP agent re-denoise 32 counterfactual noise seeds, swap the text prompt, or mask a distracted wrist camera **live in `<70 ms`**, overlaying the counterfactual gripper trajectory directly on the 16-channel telemetry waveform.

---

### 2.3 Option C — Zero-Python MAX Multimodal Plugin & Sim-to-Real Eval Engine (`libomx_max.so`) + Sharpest MAX Compiler Paper

#### Why Option C (Synthesizing A & B Empirically) Is the Strongest Modular Research Position
- **Matches Modular's exact codebase reality (`docs/research/max-pytorch.md` + `Modular 26.7`):** Since MAX 25.4–25.5 removed TorchScript, ONNX, and `torch` dependencies, MAX (`26.7+`, open-sourced compiler & runtime in Oct 2026) runs **only native MAX `Graph` / `max.nn` `Module` / `.mef` artifacts**, and currently ships **zero** robotics policies, video embedders, or world models (`PipelineTask` has only `TEXT_GENERATION`, `EMBEDDINGS_GENERATION` [text], `PIXEL_GENERATION`, `AUDIO_GENERATION`, and `/models/.../infer` KServe is still a `TODO` stub).
- **Turns ideological debate into a publishable, reproducible Modular Research benchmark:** By building `plugins/max_multimodal/libomx_max.so` against `libmax.so` (`max/include/max/c`) and `omxcore_robot.h` ABI v3, Abhishek brings **the first native Physical AI model suite onto MAX** and measures all three paradigms head-to-head on identical hardware and identical datasets (**63,344 DROID episodes + 1,851 LeRobot v3 M0 benchmark + matched Isaac Lab 3.0 `OpenUSD`/`MCAP` sim rollouts**):
  1. **Temporal Latent World Model:** `V-JEPA 2.1` (`ViT-L` 300M / `ViT-g` 1B) + `V-JEPA 2.1-AC` predictor (+ `VL-JEPA` / attentive text probe) — testing both look-alike action retrieval (`P@10` vs. `0.36` single-frame baseline) and **raw vs. action-conditioned counterfactual surprise precision** on DROID's 6,729 grip-loss failures (directly testing `arXiv:2611.01815` at 63k-episode scale!).
  2. **VLA + Flow-Matching Action-Expert Latents:** `SmolVLA` (450M) & `pi0.5`-class (300M Action Expert + frozen VLM prefix) — testing whether pre-action suffix latents and flow velocity variance $\|v_\theta(A_t^\tau, o_t)\|$ across seeds predict impending drops/hesitations better than visual world models, while enabling live counterfactual chunk replay in `omxplorer`.
  3. **Contrastive Physical-AI Video-Text Baseline:** `Cosmos-Embed1-336p/448p` (768-dim 8-frame Q-Former) & `Cosmos-Tokenizer` (`CV/DV` causal wavelet-3D conv) — testing Foxglove/NVIDIA's exact 2026 retrieval baseline in-process without cloud microservices.

#### Quantitative Kernel Audit: Which Bottleneck Makes the Sharpest Modular Research Compiler Paper?

| Compiler / Kernel Paper Candidate | Workload & Arithmetic Profile (`batch=1` robot control) | Stock PyTorch Eager Bottleneck | MAX Graph + Mojo Fusion Opportunity | Verdict for Modular Research Paper |
| :--- | :--- | :--- | :--- | :--- |
| **Paper 1 (Recommended Flagship):** ***Multi-Step Flow-Matching ODE + Shared Prefix-KV + Phase-Persistent Sparse-MoE Fusion*** (`pi0.5` / `SmolVLA` / `HiMoE-VLA` / `VLA-JEPA`) | Static VLM Prefix KV ($512\text{--}1024$ tokens) + **$K=10$ sequential Euler steps** over tiny Suffix ($H=16\text{--}50$ action tokens, `batch=1`) through 100M–300M Action Expert (+ Sparse-MoE FFNs). **100% memory-bandwidth & launch bound** (arithmetic intensity $<10$ FLOPs/byte at `batch=1, seq=50`). | Launches **200–400 tiny kernels per chunk**; re-streams Action-Expert / active MoE weights from HBM/LPDDR5X **10 separate times** across $\tau \in [0,1]$; pays host-sync/router dispatch tax at every MoE layer. | Compile all $K=10$ Euler ODE steps into **one zero-host-sync MAX Graph**: fuse block-causal Shared-Prefix-KV FlashAttention + pin active phase/embodiment MoE experts (`omxpert` 79% locality) across $\tau$ steps in SRAM/L2 + fuse Euler update $A^{\tau+\Delta\tau} = A^\tau + \Delta\tau v_\theta$. | **SHARPEST PRIMARY PAPER.** Attacks the exact loop running on every 30–120 Hz deployed robot in 2026; directly leverages Abhishek's `omxpert` MoE kernel work; delivers an outsized `2–4x` latency/energy win on **both NVIDIA GPUs and bandwidth-constrained Qualcomm Snapdragon LPDDR5X (~136 GB/s)**. |
| **Paper 2 (Companion Frontier Kernel):** ***Slot-Compressed Batched Latent-MPC (MPPI/CEM) Rollout & Scoring Megakernel*** (`Slot-JEPA` / `LeWM` / `V-JEPA 2.1-AC`) | Roll out $B = 256\text{--}1,024$ candidate 7-DoF action sequences over $H = 8$ steps + compute L1/Sinkhorn goal cost + top-$k$ mean/std Gaussian refit. *(Requires compressing 256 spatial patch tokens $\to$ $4\text{--}8$ object slots first so total compute drops from ~15 PFLOPs to ~50–150 GFLOPs!)* | Once slot-compressed, PyTorch stalls on $H \times I$ loop launches, tiny batched slot-attention GEMMs, intermediate tensor materialization, and host-device sync on `topk` CEM refit. | Fuse multi-step batched slot-predictor rollout + L1/value cost reduction + in-register/shared-memory `top_k` MPPI/CEM distribution update into **one persistent MAX Graph custom op** with zero host sync across planning iterations. | **STRONG COMPANION / SYSTEM-2 VERIFIER PAPER**—*provided* the slot-compression precondition ($256 \to 4\text{--}8$ tokens) is stated explicitly so the 20–50 ms roofline math holds under peer review. |

---

### 2.4 Side-by-Side Comparison Table 2: 2026 Physical AI Paradigms for Modular Research & `omxplorer`

| Dimension | **Option A: Pure Latent World Models (JEPA)** (`V-JEPA 2/2-AC` `2506.09985`, `V-JEPA 2.1` `2603.14482`, `LeJEPA` `2511.08544`) | **Option B: VLA + Flow-Matching + Sparse MoE** (`pi0` `2410.24164`, `pi0.5` `2504.16054`, `GR00T N1/1.5/2` `2503.14734`, `SmolVLA` `2506.01844`, `HiMoE-VLA` `2512.05693`) | **Option C (Recommended): Zero-Python MAX Multimodal ABI + Head-to-Head Eval & Dual Fusion** (`libomx_max.so` + `omxcore` + `omxplorer` + `libmax.so`) |
| :--- | :--- | :--- | :--- |
| **Model Output & Parameter Scale** | Dense spatiotemporal patch latents $z \in \mathbb{R}^{N \times D}$ (**80M–2B** encoder + **55M–300M** causal predictor) | Continuous action chunks $A_t \in \mathbb{R}^{H \times d_a}$ ($H=16\text{--}50$); **450M** (`SmolVLA`) to **2.2B–3.3B** (1.3B–3B VLM + **100M–860M** Flow Action Expert) | **Any `.mef`-compiled MAX Graph** via C ABI v3: emits `VECTOR(d)` embeddings, scalar `surprise` residuals, and counterfactual action chunks `[K, H, d_a]` |
| **Deployed Control Frequency & Latency** | **`~0.06–0.07 Hz` (`14–16 s/action` on RTX 4090)** via 300–800 sample $\times$ 10–15 iter CEM MPC (`3 s` at $T=1$) | **2–10 Hz** VLM Prefix KV update + **30–120 Hz** motor execution (`33 ms` `SmolVLA`, `38.4 ms` `GR00T 2 Turbo`, `56–73 ms` `GR00T N1.5` / `pi0`) | Benchmarks real-time **50 Hz (`<= 20 ms`)** fused Flow-Matching Sparse-MoE Action Experts + **2–20 Hz** Slot-Compressed Latent Rollout Verifiers |
| **Fixes `omxcore` M0 `P@10 = 0.36` Look-Alike Action Failure?** | **By-example (`like=`): YES** (strong directional tubelets). **Text-phrase (`phrase=`): NO** without `VL-JEPA` (`2512.10942`) or text probe. | **Partially:** VLM prefixes align text, and Action-Expert velocity fields encode motor intent, but untested as a fast 63k-episode retrieval index. | **Empirically settles it:** measures `P@10` & `R-precision` across `V-JEPA 2.1` (+ `VL-JEPA`), `Cosmos-Embed1`, and VLA action-expert latents on identical DROID + LeRobot splits |
| **Failure / Drop & Slip Mining (`F00118` @ `12.73 s`)** | Raw L1 error is confounded by visual entropy (`arXiv:2611.01815`); requires **action-conditioned counterfactual residual** (`V-JEPA 2.1-AC`). | Enables **chunk-boundary divergence & perception-vs-action failure attribution** (`RESCUE` `2610.13516`, `2610.27277`) via multi-seed flow variance. | Combines **SQL telemetry predicates + `V-JEPA 2.1-AC` action-conditioned surprise + live `<70 ms` VLA counterfactual chunk replay** in one window |
| **Fit with Abhishek's Proven `omxpert` & `omxcore` Track Record** | Medium: requires inventing/training a new Sparse-MoE + Slot-JEPA predictor from scratch before kernel work pays off | High on `omxpert` (phase/embodiment MoE routing in Action Experts), Medium on `omxcore` unless embedded in the workbench | **Maximum (10/10):** Unifies `omxcore` (zero-copy GPU SQL/vectors), `omxplorer` (63k DROID + MCP), `omxconsole` (MAX porting), and `omxpert` (Mojo MoE kernels) |
| **Primary Failure Modes & Honest Kill Criteria** | No text goal input; 8-step rollout drift; 14s dense CEM latency; visual-complexity false positives on raw surprise | VLM visual priors overriding language; chunk-boundary chatter without RTC (`2506.07339`); cross-embodiment negative transfer without MoE | `.mef` device-specific recompile cost; C API churn in `max/include/max/c`; porting 3D-RoPE / Q-Former / DiT ops cleanly into `max.nn` |

---

## Primary-Source References & Citations

### Local OMX Labs Baseline Architecture
1. **`omxcore.robot` Concepts, M0 Benchmark & Limits:** `/home/abhisheksreesaila/Projects/omxlabs/omxcore/robotics.html`, `robotics-limits.html`, `robotics-plugins.html`, `robotics-c-api.html` (`include/omxcore_robot.h` ABI v2).
2. **`omxplorer` Workbench & DROID Fleet Metrics:** `/home/abhisheksreesaila/Projects/mxapp/mojo-ui/docs/omxplorer-pitch-deck.html` (live tour: https://app.omxlabs.tech).
3. **Modular Research Microsite Draft Brief:** `/home/abhisheksreesaila/Projects/mxapp/mojo-ui/docs/briefs/modular-research-microsite.md`.
4. **MAX Non-LLM & `libmax.so` C API Audit:** `/home/abhisheksreesaila/Projects/mxapp/mojo-ui/docs/research/max-pytorch.md`.

### Robotics Workbenches, Formats & Sim-to-Real Infrastructure
5. **Foxglove Engineering (Dec 7, 2026):** Eric Lujan & Jen Blight, *Building semantic search for robotics data* — https://foxglove.dev/blog/building-semantic-search-for-robotics-data (Temporal + KEDA GPU workers, LanceDB IVF maintenance trade-offs on S3/GCS, Apache DataFusion `TableProviders`, temporal IoU deduplication).
6. **Foxglove Semantic Search & NVIDIA Cosmos Action Search (Sep 2, 2026):** https://foxglove.dev/blog/introducing-semantic-search ; Search docs: https://docs.foxglove.dev/docs/data/search ; Fleet & Foxlet architecture: https://docs.foxglove.dev/docs/fleet/overview & https://docs.foxglove.dev/docs/fleet/foxlet ; Grafana plugin: https://foxglove.dev/blog/foxglove-now-integrates-with-grafana ; MCAP specification: https://mcap.dev.
7. **Rerun Engineering (Apr 2026):** Nikolaus West, *The data layer tax for robot learning* — https://rerun.io/blog/data-layer-tax (15$\times$ GOP=30 random-access decode overhead, VLA 50–100 action-chunk alignment, `QoQ` `arXiv:2603.09056` 33.5% DROID failure rate, dataset mixing).
8. **Rerun Architecture & Data Platform (2025–2026):** *A new data layer for robot learning* — https://rerun.io/blog/data-layer-for-robot-learning ; Chunk & Arrow `.rrd` docs (`re_chunk`, `re_chunk_store`, `re_redap_client`): https://github.com/rerun-io/rerun ; PyTorch `RerunIterableDataset` & `BlockShuffle`: https://rerun.io/docs/howto/dataloader.
9. **Hugging Face LeRobot & Dataset v3.0:** Cadene et al., *LeRobot: State-of-the-art Machine Learning for Real-World Robotics in PyTorch* (ICLR 2026) — https://github.com/huggingface/lerobot ; `LeRobotDataset v3.0` chunked Parquet + MP4 specification (`lerobot >= 0.4.0`).
10. **NVIDIA Isaac Lab, NuRec (`3DGUT`), & Cosmos WFMs:**
    - *Isaac Lab: A GPU-Accelerated Simulation Framework for Multi-Modal Robot Learning* — https://arxiv.org/abs/2511.04831 | https://github.com/isaac-sim/IsaacLab & https://github.com/isaac-sim/IsaacLab-Arena.
    - *3DGUT: Enabling Distorted Cameras and Secondary Rays in Gaussian Splatting* (CVPR 2025 Oral) — https://arxiv.org/abs/2412.12507 | https://github.com/nv-tlabs/3dgrut.
    - *Instant NuRec: Feed-Forward 3D Gaussian Reconstruction for Driving Scene Simulation* (July 2026) — https://arxiv.org/abs/2607.14203 | https://github.com/NVIDIA/NuRec & https://github.com/NVIDIA/instant-nurec.
    - *Cosmos World Foundation Model Platform for Physical AI* (`Cosmos-Tokenizer`) — https://arxiv.org/abs/2501.03575 | https://github.com/NVIDIA/Cosmos-Tokenizer.
    - *World Simulation with Video Foundation Models for Physical AI* (`Cosmos-Predict2.5` / `Cosmos-Transfer2.5`) — https://arxiv.org/abs/2511.00062 ; *Cosmos 3: Omnimodal World Models for Physical AI* — https://arxiv.org/abs/2606.02800 ; *Interactive World Simulation with Cosmos for Physical AI* — https://arxiv.org/abs/2611.06627.
    - **NVIDIA `Cosmos-Embed1` & Dataset Search Blueprint:** https://huggingface.co/nvidia/Cosmos-Embed1-448p | https://github.com/NVIDIA-Omniverse-blueprints/cosmos-dataset-search.

### Latent World Models (JEPA Family) & Physical Surprise Analysis
11. **V-JEPA 2 & V-JEPA 2-AC:** Assran et al. (Meta FAIR), *V-JEPA 2: Self-Supervised Video Models Enable Understanding, Prediction and Planning* (June 2025) — https://arxiv.org/abs/2506.09985 | https://github.com/facebookresearch/vjepa2.
12. **V-JEPA 2.1:** Mur-Labadia et al. (Meta FAIR), *V-JEPA 2.1: Unlocking Dense Features in Video Self-Supervised Learning* (March 2026) — https://arxiv.org/abs/2603.14482 | https://github.com/facebookresearch/vjepa2.
13. **LeJEPA:** Balestriero & LeCun, *LeJEPA: Provable and Scalable Self-Supervised Learning Without the Heuristics* (Nov 2025) — https://arxiv.org/abs/2511.08544 | https://github.com/galilai-group/lejepa.
14. **VL-JEPA & VLA-JEPA:** *VL-JEPA* (Dec 2025) — https://arxiv.org/abs/2512.10942 ; *VLA-JEPA: Enhancing Vision-Language-Action Model with Latent World Model* (Feb 2026) — https://arxiv.org/abs/2602.10098 | https://github.com/ginwind/VLA-JEPA.
15. **Critique of Native JEPA Prediction Error as Physical Surprise:** Hristov, Slavov, & Vasilev, *When Does Latent Prediction Error Support Physical Surprise Claims in Video World Models?* (Nov 2026, NeurIPS 2026 Workshop) — https://arxiv.org/abs/2611.01815 | https://github.com/3-ml/jepa-surprise.

### VLA, Flow-Matching Action Experts, Sparse MoE & Counterfactual Attribution
16. **$\pi_0$, $\pi_{0.5}$, Real-Time Chunking & `openpi`:**
    - Black et al. (Physical Intelligence), *$\pi_0$: A Vision-Language-Action Flow Model for General Robot Control* — https://arxiv.org/abs/2410.24164.
    - Physical Intelligence, *$\pi_{0.5}$: a Vision-Language-Action Model with Open-World Generalization* — https://arxiv.org/abs/2504.16054.
    - Black et al., *Real-Time Execution of Action Chunking Flow Policies* (NeurIPS 2025) — https://arxiv.org/abs/2506.07339.
    - Official codebase: https://github.com/Physical-Intelligence/openpi.
17. **NVIDIA GR00T N1 / N1.5 / 2:**
    - *GR00T N1: An Open Foundation Model for Generalist Humanoid Robots* — https://arxiv.org/abs/2503.14734 | https://github.com/NVIDIA/Isaac-GR00T.
    - *GR00T N1.5 Technical Report* (FLARE alignment, June 2025) & *GR00T 2: Scaling Robot Foundation Models for Generalization, Dexterity, and Adaptation* (Nov 2026 World-Action Model Whitepaper) — https://research.nvidia.com/labs/gear/gr00t-2/assets/gr00t2_whitepaper.pdf.
18. **SmolVLA:** Shukor et al. (Hugging Face), *SmolVLA: A Vision-Language-Action Model for Affordable and Efficient Robotics* (June 2025) — https://arxiv.org/abs/2506.01844 | https://huggingface.co/lerobot/smolvla_base.
19. **Sparse Mixture-of-Action-Experts in VLAs:**
    - *AdaMoE: Action-Specialized Mixture of Experts for Vision-Language-Action Learning* — https://arxiv.org/abs/2510.14300.
    - *HiMoE-VLA: Hierarchical Mixture-of-Experts for Generalist Vision-Language-Action Policies* — https://arxiv.org/abs/2512.05693.
    - *Emergent Compositional Skills in Mixture-of-Experts VLAs* — https://arxiv.org/abs/2607.20771.
20. **VLA Counterfactual Action-Chunk Replay & Failure Attribution:**
    - Ahmedt-Aristizabal et al., *RESCUE: Is This Alarm Worth Acting On? Counterfactual Evaluation of VLA Runtime Monitors* (Oct 2026) — https://arxiv.org/abs/2610.13516.
    - Sobolewski et al., *What Would Removing This Corruption Change? Failure Attribution for Vision-Language-Action Models* (Oct 2026, CoRL 2026 Workshop) — https://arxiv.org/abs/2610.27277.
    - Peng et al., *Counterfactual VLA: Self-Reflective Vision-Language-Action Model with Adaptive Reasoning* — https://arxiv.org/abs/2512.24426.

### Modular MAX & Modular Research (2026)
21. **Modular Research Launch (Dec 6, 2026):** Abdul Dakkak, *Announcing Modular Research* — https://www.modular.com/blog/announcing-modular-research.
22. **Modular 26.7 Open-Source MAX Compiler & Runtime (Oct 22, 2026):** https://www.modular.com/blog & https://github.com/modular/modular (`max/include/max/c`, `max.nn` unified eager/compiled `Module`, `@F.functional` fusion, custom ops across NVIDIA, AMD, Apple Silicon, and Qualcomm accelerators).
