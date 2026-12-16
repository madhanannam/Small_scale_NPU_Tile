# Small_Scale_NPU_Tile (`tiny_npu_top`)

An Output-Stationary (OS) systolic Neural Processing Unit (NPU) tile prototype built in SystemVerilog, designed with an AXI4-Lite control/status register (CSR) interface, AXI4-Stream DMA ingress/egress shim, skewed $4 \times 8$ systolic array, 4-stage post-processing vector (PPV) pipeline, and dual-bank ping-pong output SRAM.

FIND IMAGES at : top_level_ARCHITECTURE and also embeded in spec

FIND SPEC at : Small_Scale_NPU_Tile_SPEC/Small_Scale_NPU_Tile_SPEC_v1_x.pdf (Spec will be updated WRT bugs and improvements)
---

## Project Background
## Origin & 2-Week Learning Sprint

While I came into this project with a background in RTL design and AMBA protocols, I had **zero prior experience in AI hardware accelerators or NPU microarchitecture**. Over a focused **2-week sprint**, I learned the domain from scratch and built the entire IP block end-to-end:

- **Week 1 — NPU Fundamentals & Compute Core:** Learned systolic array dataflows, INT8 quantization, and output-stationary accumulation from the ground up—implementing the Processing Elements (PEs), input skewing, and post-processing vector pipeline in SystemVerilog.
- **Week 2 — Integration & Verification:** Wrapped the compute core with AXI4-Lite CSRs and AXI4-Stream DMA interfaces, and built a self-checking testbench with a golden reference model and corner-case stimulus.


##  Note & Prototype Perspective

> **Note from Madhan Annam:** This document and project were developed with the help of Gemini. As a beginner in RTL and hardware design, I started with approachable building blocks like an INT8 MAC and ReLU before scaling into a tiled Output-Stationary systolic architecture, AXI4-Lite CSRs, AXI4-Stream DMA shimming, and ping-pong buffering. Please do not expect perfection—this is a working learning prototype, and every module here reflects real design trade-offs, cycle-accurate handshakes, and lessons learned along the way.

---

## Architecture Overview

`tiny_npu_top` integrates three top-level subsystems:

1. **AXI4-Lite CSR Block (`tiny_npu_csr`)**
   * Provides a 64-byte word-aligned register space (`0x00`–`0x20`) for tile configuration (`a_base_addr`, `b_base_addr`, `bias_addr`, `k_len`), `tile_start` / `soft_clear` / `irq_out` control, sticky completion/saturation status (`tile_done_sticky`, `rd_bank_valid`, `rd_bank_sat`), PPV parameters (`relu_en`, `leaky_en`, `is_signed`, `scale_mult`, `scale_shift`), and DMA ingress address/target setup (`dma_target_sel`, `dma_start_addr`, `dma_addr_load`).
2. **AXI4-Stream DMA Shim (`tiny_npu_dma_shim`)**
   * **Ingress path:** Accepts 64-bit AXI4-Stream beats (`s_axis_*`) and routes them to Input SRAM (`A`, 32-bit/beat), Weight SRAM (`B`, 64-bit/beat), or Bias SRAM (`256-bit` assembled across four 64-bit beats).
   * **Egress path:** Prefetches rows from the active ping-pong output SRAM bank (`rd_bank_valid`) and streams them out on `m_axis_*` with `m_axis_tlast` asserted on the final row of the tile before acknowledging bank release (`rd_bank_done_ack`).
3. **Compute Tile (`tiny_npu_tile`)**
   * **Front-End SRAMs (`tiny_npu_frontend_srams` + `sram`):** Synchronous 1-cycle read-latency memories for activations (`A`), weights (`B`), and biases (`BIAS`), unpacked into signed lanes.
   * **Tile Control FSM (`tiny_npu_tile_ctrl`):** Sequences `ST_IDLE` $\rightarrow$ `ST_CLEAR` $\rightarrow$ `ST_FEED` $\rightarrow$ `ST_FLUSH` $\rightarrow$ `ST_DRAIN`, aligning `k_len` inner-dimension beats and `R + C - 1` skew/flush cycles with SRAM read latency.
   * **OS Systolic Array (`systolic_array_os` + `pe_os`):** Skewed $4 \times 8$ grid of output-stationary processing elements (`pe_os`) performing signed `DATA_W x DATA_W` multiplies accumulated into `ACC_W` (default 32-bit) registers with vertical accumulator draining.
   * **Post-Processing Vector Unit (`post_proc_vector`):** 4-stage per-lane pipeline performing 32-bit bias addition, optional ReLU / Leaky ReLU ($\ggg 2$), round-to-nearest fixed-point scaling/shifting (`scale_mult`, `scale_shift`), and signed/unsigned saturation clamping to 8-bit with per-lane `sat_flag`.
   * **Ping-Pong Output SRAM (`ping_pong_output_sram`):** Dual `sram` banks allowing PPV tile writes and external consumer reads to overlap cleanly with sticky per-bank saturation tracking.

---

## Future Improvements & Next Steps

* **BF16 / FP16 Datapath Support:** Extend `pe_os`, `systolic_array_os`, and `post_proc_vector` beyond fixed-point INT8/INT32 to support `bfloat16` (or selectable INT8 / BF16 modes) for wider dynamic range without manual per-layer scale tuning.
* **Richer Activations (GELU, SiLU / Swish, Tanh):** Expand `post_proc_vector` beyond ReLU and arithmetic-shift Leaky ReLU using lookup tables (LUTs) or piecewise-linear approximations for GELU and SiLU used in modern transformer and vision backbones.
* **Multi-Tile & Chained Layer Execution:** Support multi-tile matrix multiplication across larger $M, N, K$ dimensions, partial-sum accumulation across tiles, and direct tile-to-tile or activation-buffer chaining to reduce host/DMA intervention.
* **DMA & Bus Enhancements:** Add backpressure/burst control on the DMA ingress path, explicit error/underflow/overflow status flags in CSRs, and scatter-gather or descriptor-queue support.
* **Verification & PPA Benchmarking:** Build a constrained-random SystemVerilog/cocotb testbench with golden reference models across edge cases (`k_len = 1`, saturation boundaries, `soft_clear` mid-stream, backpressure) and run synthesis/STA to measure area, power, and maximum clock frequency (`Fmax`).
       ********************* Test benches are avaliable with a single transaction, multiple transactions and corner cases  ***************
===================================================================================================================


EXTRA_CONTENT(OLD Content)
## Architecture & Module Breakdown

* **`npu-top`:** Top-level integration wrapper connecting the external DMA interface (`DMA-SHIM`), Control and Status Registers (`CSR`), and the compute core (`npu-tile`).
* **`DMA-SHIM`:** Interface/shim layer handling data movement between external/system memory and the NPU subsystem under controller coordination.
* **`CSR` (Control & Status Registers):** Configuration and status register block holding execution parameters, tile/mode settings, and status flags.
* **`npu-tile`:** Core compute tile housing the control FSM and datapath stages.
* **`npu-controller` / `Ctrl (FSM)`:** Central control unit containing the Finite State Machine (FSM) that coordinates `frontend SRAMs`, `systolic array`, `PPV`, and `OP-SRAM`, as well as external data and control interactions with `DMA-SHIM` and `CSR`.
* **`frontend SRAMs`:** On-chip SRAM banks staging input operands for the compute pipeline:
  * **`Act`:** Input activation SRAM
  * **`Weight`:** Weight SRAM
  * **`Bias`:** Bias SRAM
* **`systolic array`:** 2D array of Processing Elements (PE) and Multiply-Accumulate (MAC) units performing core GEMM/matrix-multiply operations on data fed from the frontend SRAMs.
* **`PPV` (Post-Processing Vector):** Post-processing stage downstream of the systolic array that applies vector operations and activation functions, including **ReLU** and **Leaky ReLU**.
* **`OP-SRAM` (`B0`, `B1`):** Double-buffered **ping-pong output SRAM** with two banks (`B0` and `B1`) to overlap output read-out/transfer with ongoing compute cycles.

## Data & Control Flow
1. **Configuration:** Host/system writes configuration and control parameters into `CSR`.
2. **Data Staging:** `Ctrl (FSM)` coordinates `DMA-SHIM` and `frontend SRAMs` to load `Act`, `Weight`, and `Bias` data.
3. **Matrix Compute:** `systolic array` processes `Act` and `Weight` streams through its PE/MAC grid under `Ctrl (FSM)` sequencing.
4. **Post-Processing & Ping-Pong Buffering:** Results pass through `PPV` (ReLU / Leaky ReLU) and write into `OP-SRAM` banks (`B0` / `B1`) in ping-pong fashion while execution status is reported via `CSR`.


