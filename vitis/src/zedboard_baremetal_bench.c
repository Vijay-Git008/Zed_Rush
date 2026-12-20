/*
 * Slide 5 Bare-Metal Hardware Benchmark on Physical ZedBoard (XC7Z020)
 * Runs 50 back-to-back two-pass ADAS frames purely in DDR3 (no SD card I/O)
 * using Zynq Global Timer (325 MHz) and writes exact stats to fixed DDR3 struct
 * @ 0x01500000 so XSDB can read back 100% genuine silicon numbers cleanly.
 */
#include <stdint.h>
#include "xparameters.h"
#include "xgpio.h"
#include "xaxivdma.h"
#include "xil_cache.h"
#include "xiltimer.h"
#include "sleep.h"

#define IMG_W       320u
#define IMG_H       240u
#define FRAME_BYTES (IMG_W * IMG_H)
#define N_FRAMES    50u

#define IN_ADDR     0x01000000u  /* Pre-loaded with synth_lane_320x240.bin */
#define EDGE_ADDR   0x01100000u
#define OUT_ADDR    0x01200000u
#define STATS_ADDR  0x01500000u

typedef struct {
    uint32_t magic;          /* 0xADA50050 */
    uint32_t n_frames;
    uint32_t timer_hz;       /* 325000000 */
    uint32_t pl_clk_hz;      /* 100000000 */
    uint32_t avg_p1_ticks;
    uint32_t avg_p2_ticks;
    uint32_t avg_tot_ticks;
    uint32_t min_tot_ticks;
    uint32_t max_tot_ticks;
    uint32_t last_gpio_ch2;
    uint32_t last_mm2s_sr;
    uint32_t last_s2mm_sr;
    uint32_t errors;
} BenchStats;

static XGpio    Gpio;
static XAxiVdma Vdma;

static int start_chan(u16 dir, uint32_t addr)
{
    XAxiVdma_DmaSetup cfg = {0};
    cfg.VertSizeInput      = IMG_H;
    cfg.HoriSizeInput      = IMG_W;
    cfg.Stride             = IMG_W;
    cfg.EnableFrameCounter = 1;
    if (XAxiVdma_DmaConfig(&Vdma, dir, &cfg) != XST_SUCCESS) return -1;
    UINTPTR bufs[3] = { addr, addr, addr };
    if (XAxiVdma_DmaSetBufferAddr(&Vdma, dir, bufs) != XST_SUCCESS) return -1;
    return XAxiVdma_DmaStart(&Vdma, dir);
}

int main(void)
{
    volatile BenchStats *st = (volatile BenchStats *)STATS_ADDR;
    st->magic = 0x12340000u;
    st->errors = 0u;

    XGpio_Initialize(&Gpio, XPAR_AXI_GPIO_0_BASEADDR);
    XGpio_SetDataDirection(&Gpio, 1u, 0x0u);
    XGpio_SetDataDirection(&Gpio, 2u, 0x3FFFu);
    XGpio_DiscreteWrite(&Gpio, 1u, 0x0u);

    XAxiVdma_Config *vcfg = XAxiVdma_LookupConfig(XPAR_AXI_VDMA_0_BASEADDR);
    XAxiVdma_CfgInitialize(&Vdma, vcfg, vcfg->BaseAddress);
    XAxiVdma_FrameCounter fc = {1, 0, 1, 0};
    XAxiVdma_SetFrameCounter(&Vdma, &fc);

    Xil_DCacheFlushRange(IN_ADDR, FRAME_BYTES);

    uint64_t sum_p1 = 0, sum_p2 = 0, sum_tot = 0;
    uint64_t min_tot = 0xFFFFFFFFFFFFFFFFULL, max_tot = 0;

    for (uint32_t f = 0; f < N_FRAMES; f++) {
        XTime t0, t1, t2, t3;

        /* PASS 1: DDR3 -> MM2S -> M1-M4 -> S2MM -> EDGE_ADDR (+ gray_fb capture) */
        XAxiVdma_IntrClear(&Vdma, XAXIVDMA_IXR_ALL_MASK, XAXIVDMA_READ);
        XAxiVdma_IntrClear(&Vdma, XAXIVDMA_IXR_ALL_MASK, XAXIVDMA_WRITE);
        XTime_GetTime(&t0);
        if (start_chan(XAXIVDMA_WRITE, EDGE_ADDR) != 0 || start_chan(XAXIVDMA_READ, IN_ADDR) != 0) {
            st->errors++; break;
        }
        uint32_t guard = 0;
        while (((XGpio_DiscreteRead(&Gpio, 2u) & 0x1u) == 0u) && (++guard < 5000000u)) {}
        if (guard >= 5000000u) { st->errors++; break; }
        XTime_GetTime(&t1);
        st->last_mm2s_sr = XAxiVdma_GetStatus(&Vdma, XAXIVDMA_READ);
        XAxiVdma_DmaStop(&Vdma, XAXIVDMA_READ);
        XAxiVdma_DmaStop(&Vdma, XAXIVDMA_WRITE);

        /* PASS 2: single-shot gray_fb -> M5 overlay -> S2MM -> OUT_ADDR */
        XAxiVdma_IntrClear(&Vdma, XAXIVDMA_IXR_ALL_MASK, XAXIVDMA_WRITE);
        XTime_GetTime(&t2);
        if (start_chan(XAXIVDMA_WRITE, OUT_ADDR) != 0) {
            st->errors++; break;
        }
        XGpio_DiscreteWrite(&Gpio, 1u, 0x1u);
        guard = 0;
        while (((XGpio_DiscreteRead(&Gpio, 2u) & 0x4u) == 0u) && (++guard < 5000000u)) {}
        if (guard >= 5000000u) { st->errors++; break; }
        XTime_GetTime(&t3);
        st->last_gpio_ch2 = XGpio_DiscreteRead(&Gpio, 2u);
        st->last_s2mm_sr  = XAxiVdma_GetStatus(&Vdma, XAXIVDMA_WRITE);
        XAxiVdma_DmaStop(&Vdma, XAXIVDMA_WRITE);
        XGpio_DiscreteWrite(&Gpio, 1u, 0x0u);

        uint64_t dp1 = (uint64_t)(t1 - t0);
        uint64_t dp2 = (uint64_t)(t3 - t2);
        uint64_t dt  = (uint64_t)(t3 - t0);
        sum_p1  += dp1;
        sum_p2  += dp2;
        sum_tot += dt;
        if (dt < min_tot) min_tot = dt;
        if (dt > max_tot) max_tot = dt;
    }

    st->n_frames      = N_FRAMES;
    st->timer_hz      = COUNTS_PER_SECOND;
    st->pl_clk_hz     = 100000000u;
    st->avg_p1_ticks  = (uint32_t)(sum_p1 / N_FRAMES);
    st->avg_p2_ticks  = (uint32_t)(sum_p2 / N_FRAMES);
    st->avg_tot_ticks = (uint32_t)(sum_tot / N_FRAMES);
    st->min_tot_ticks = (uint32_t)min_tot;
    st->max_tot_ticks = (uint32_t)max_tot;
    st->magic         = 0xADA50050u;
    Xil_DCacheFlushRange(STATS_ADDR, sizeof(BenchStats));
    return 0;
}
