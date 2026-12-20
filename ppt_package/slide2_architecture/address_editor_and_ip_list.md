# Slide 2 — IP List, VDMA vs DMA & Address Editor (`design_1.bd`)

## Target & Clock
- **Board / Part:** Digilent ZedBoard (`xc7z020clg484-1`)
- **Tool Version:** Vivado 2024.2 / Vitis 2024.2
- **PL Clock:** `FCLK_CLK0` (`clk_fpga_0`) = **100.000 MHz** (10.000 ns period, single clock domain across all PL blocks; 0 CDC crossings)
- **Reset:** `FCLK_RESET0_N` → `rst_ps7_0_100M/peripheral_aresetn` (active-low)

## Is It VDMA or DMA? Is AXI4-Lite Present?
- **Data movement IP:** **AXI VDMA (`xilinx.com:ip:axi_vdma:6.3`)** — *not* generic AXI DMA.
  - Mode: Simple/Direct Register mode (`C_INCLUDE_SG = 0`), **MM2S + S2MM enabled**
  - Bus widths: **64-bit AXI4** (memory side, burst = 8) ↔ **8-bit AXI4-Stream** (video side, DRE enabled)
  - Frame stores: `3` | Line buffer depth: `512` | `C_USE_MM2S_FSYNC = 0` | `C_USE_S2MM_FSYNC = 2` (`tuser` SOF)
- **AXI4-Lite Control Plane:** **YES** — `processing_system7_0/M_AXI_GP0` → `axi_interconnect_0` (`NUM_MI = 2`) →
  - `M00_AXI` → **`axi_vdma_0/S_AXI_LITE`** (`0x4300_0000`, `64K`)
  - `M01_AXI` → **`axi_gpio_0/S_AXI`** (`0x4120_0000`, `64K`)

## Complete IP Instance List (`design_1.bd`)
| Instance | VLNV | Role |
|---|---|---|
| `processing_system7_0` | `xilinx.com:ip:processing_system7:5.5` | Dual Cortex-A9 (650 MHz), DDR3 (512 MB), UART1, SD0, GP0, HP0 |
| `axi_vdma_0` | `xilinx.com:ip:axi_vdma:6.3` | Video DMA (MM2S DDR3→PL, S2MM PL→DDR3) |
| `axi_gpio_0` | `xilinx.com:ip:axi_gpio:2.0` | Dual-channel control/status (`Ch1[0]` out, `Ch2[13:0]` in) |
| `xlconcat_0` | `xilinx.com:ip:xlconcat:2.1` | Packs `{departure_offset[9:0], dep_warn, m5_done, m4_busy, m4_done}` |
| `axi_interconnect_0` | `xilinx.com:ip:axi_interconnect:2.1` | GP0 AXI4-Lite crossbar (`1×2`) |
| `smartconnect_0` | `xilinx.com:ip:smartconnect:1.0` | HP0 high-performance AXI4 interconnect (`MM2S` + `S2MM` → DDR3) |
| `rst_ps7_0_100M` | `xilinx.com:ip:proc_sys_reset:5.0` | Synchronized active-low reset generator |
| `adas_pipeline_top_0` | `xilinx.com:module_ref:adas_pipeline_top:1.0` | Custom Verilog M1–M5 pipeline + `gray_fb` (75 KB BRAM) |

## Verified Address Editor Table (matches `xparameters.h`)
| Master / Space | Slave Segment | Base Address | Range | High Address |
|---|---|---:|---:|---:|
| `/processing_system7_0/Data` (GP0) | `/axi_vdma_0/S_AXI_LITE/Reg` | `0x4300_0000` | `64K` | `0x4300_FFFF` |
| `/processing_system7_0/Data` (GP0) | `/axi_gpio_0/S_AXI/Reg` | `0x4120_0000` | `64K` | `0x4120_FFFF` |
| `/axi_vdma_0/Data_MM2S` (HP0) | `/processing_system7_0/S_AXI_HP0/HP0_DDR_LOWOCM` | `0x0000_0000` | `512M` | `0x1FFF_FFFF` |
| `/axi_vdma_0/Data_S2MM` (HP0) | `/processing_system7_0/S_AXI_HP0/HP0_DDR_LOWOCM` | `0x0000_0000` | `512M` | `0x1FFF_FFFF` |
| PS Peripheral (Fixed) | `UART1` (ZedBoard USB-UART `COM6`) | `0xE000_1000` | `4K` | `0xE000_1FFF` |
| PS Peripheral (Fixed) | `SD0` (ZedBoard SD card slot) | `0xE010_0000` | `4K` | `0xE010_0FFF` |
