# Small_scale_NPU_Tile
Parameterized SystemVerilog RTL implementation of a small-scale NPU / GEMM accelerator featuring a 2D systolic array of MAC PEs, input SRAMs, output ping-pong SRAM, post-processing vector unit (ReLU, Leaky ReLU), DMA, and CSR.

==================================================================================================================================================================
================================================================ 
==================================================================================================================================================================

Small-Scale NPU / GEMM Accelerator (npu-top)
RTL hardware architecture for a small-scale Neural Processing Unit (NPU) and General Matrix Multiplication (GEMM) accelerator. The design is structured hierarchically into npu-top and npu-tile with a centralized FSM controller (npu-controller / Ctrl) orchestrating external transfers, on-chip memory banks, systolic matrix compute, and post-processing vector stages.

====================================================================================================================                                                                   
   +-----------------------+           +-------------------------+  
   |       DRAM            |           |           cpu           |  
   +-----------+-----------+           +------------+------------+  
               |                                    |
               |                                    |
+--------------v------------------------------------v----------------+
| npu-top      |AXI_S                             AXI_lite           |
|              |                                    |                |
|  +-----------v-----------+           +------------v------------+   |
|  |       DMA-SHIM        |           |           CSR           |   |
|  +-----------+-----------+           +------------+------------+   |
|              | (bus)                              |                |
|  +-----------v------------------------------------v------------+   |
|  | npu-tile                                                      |  |
|  |                                                               |  |
|  |                  +-------------------------+                  |  |
|  |                  |       Ctrl (FSM)        |                  |  |
|  |                  +--+-------+-------+------+                  |  |
|  |                     |       |       |      |                  |  |
|  |  +---------------+  |  +----v----+  |  +---v---+  +---------+  |  |
|  |  |frontend SRAMs |  |  |systolic |  |  |  PPV  |  | OP-SRAM |  |  |
|  |  |  - Act        +--+->|  array  +--+->|       +--+>|[B0][B1] |  |  |
|  |  |  - Weight     |     | (PE/MAC)|  |  |(ReLU/ |  | (Ping-  |  |  |
|  |  |  - Bias       |     +---------+  |  | Leaky)|  |  Pong)  |  |  |
|  |  +---------------+                 |  +-------+  +---------+  |  |
|  +---------------------------------------------------------------+  |
+-------------------------------------------------------------------+

===================================================================================================================

├── rtl/
│   ├── npu_top.sv
│   ├── dma_shim.sv
│   ├── csr.sv
│   ├── npu_tile.sv
│   ├── npu_controller.sv      # FSM controller
│   ├── frontend_srams.sv      # Act, Weight, Bias SRAMs
│   ├── systolic_array.sv      # PE / MAC array
│   ├── ppv.sv                 # Post-Processing Vector (ReLU, Leaky ReLU)
│   └── op_sram.sv             # Ping-pong banks B0 & B1
├── tb/
├── scripts/
└── docs/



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


