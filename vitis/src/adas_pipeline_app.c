/*
 * Phases 3-6 - Bare-metal two-pass ADAS pipeline runner for ZedBoard (Vitis 2024.2 SDT)
 *
 * Verified hardware contract (from xparameters.h + adas_pipeline_top.v):
 *   - XPAR_AXI_GPIO_0_BASEADDR = 0x41200000 (dual-channel: Ch1 out[0], Ch2 in[13:0])
 *   - XPAR_AXI_VDMA_0_BASEADDR = 0x43000000 (SG=0, 8-bit AXIS, DRE=1, FSTORES=3)
 *   - Pass 1 (mode_overlay_replay = 0):
 *       MM2S streams 320x240 grayscale -> Canny -> M4 (captures gray_fb internally)
 *       S2MM receives 320x240 edge map
 *       Poll sticky m4_frame_done (GPIO Ch2 bit [0]) == 1
 *   - Pass 2 (mode_overlay_replay = 1):
 *       MM2S is NOT used (s_axis_tready = 0 in RTL)
 *       Single-shot replay from internal gray_fb -> M5 overlay -> S2MM
 *       Poll sticky m5_frame_done (GPIO Ch2 bit [2]) == 1
 *   - Toggle mode_overlay_replay back to 0 to clear sticky m5_frame_done
 */

#include <stdint.h>
#include "xparameters.h"
#include "xgpio.h"
#include "xaxivdma.h"
#include "xil_cache.h"
#include "xil_printf.h"
#include "xiltimer.h"
#include "sleep.h"
#include "ff.h"

#define IMG_W          320u
#define IMG_H          240u
#define FRAME_BYTES    (IMG_W * IMG_H)

#define GPIO_CH_CTRL   1u
#define GPIO_CH_STATUS 2u

#define INPUT_FILE     "0:/FRAMES/FRAME001.RAW"
#define EDGE_FILE      "0:/RESULTS/EDGE001.RAW"
#define OUT_FILE       "0:/RESULTS/OUT001.RAW"

/* 64-byte aligned DDR3 buffers (safe for 64-bit HP0 & cache lines) */
static uint8_t in_buf[FRAME_BYTES]   __attribute__((aligned(64)));
static uint8_t edge_buf[FRAME_BYTES] __attribute__((aligned(64)));
static uint8_t out_buf[FRAME_BYTES]  __attribute__((aligned(64)));

static XGpio    Gpio;
static XAxiVdma Vdma;
static FATFS    FatFs;

static int load_raw(const char *path, uint8_t *dst, uint32_t len)
{
    FIL f;
    UINT br = 0;
    FRESULT fr = f_open(&f, path, FA_READ);
    if (fr != FR_OK) return (int)fr;
    fr = f_read(&f, dst, len, &br);
    f_close(&f);
    return (fr == FR_OK && br == len) ? 0 : -1;
}

static int save_raw(const char *path, const uint8_t *src, uint32_t len)
{
    FIL f;
    UINT bw = 0;
    FRESULT fr = f_open(&f, path, FA_CREATE_ALWAYS | FA_WRITE);
    if (fr != FR_OK) return (int)fr;
    fr = f_write(&f, src, len, &bw);
    f_close(&f);
    return (fr == FR_OK && bw == len) ? 0 : -1;
}

static int vdma_init(void)
{
    XAxiVdma_Config *cfg = XAxiVdma_LookupConfig(XPAR_AXI_VDMA_0_BASEADDR);
    if (!cfg) return XST_FAILURE;
    if (XAxiVdma_CfgInitialize(&Vdma, cfg, cfg->BaseAddress) != XST_SUCCESS)
        return XST_FAILURE;

    /* Explicitly configure 1-frame counter on both MM2S and S2MM channels */
    XAxiVdma_FrameCounter fc = {0};
    fc.ReadFrameCount       = 1;
    fc.ReadDelayTimerCount  = 0;
    fc.WriteFrameCount      = 1;
    fc.WriteDelayTimerCount = 0;
    if (XAxiVdma_SetFrameCounter(&Vdma, &fc) != XST_SUCCESS)
        return XST_FAILURE;
    return XST_SUCCESS;
}

static int start_s2mm_single(uint8_t *dst)
{
    XAxiVdma_DmaSetup wr = {0};
    wr.VertSizeInput      = IMG_H;
    wr.HoriSizeInput      = IMG_W;
    wr.Stride             = IMG_W;
    wr.FrameDelay         = 0;
    wr.EnableCircularBuf  = 0;
    wr.EnableSync         = 0;
    wr.PointNum           = 0;
    wr.EnableFrameCounter = 1;
    wr.FixedFrameStoreAddr = 0;

    if (XAxiVdma_DmaConfig(&Vdma, XAXIVDMA_WRITE, &wr) != XST_SUCCESS)
        return XST_FAILURE;

    UINTPTR addrs[XPAR_AXI_VDMA_0_NUM_FSTORES];
    for (int i = 0; i < XPAR_AXI_VDMA_0_NUM_FSTORES; i++) addrs[i] = (UINTPTR)dst;
    if (XAxiVdma_DmaSetBufferAddr(&Vdma, XAXIVDMA_WRITE, addrs) != XST_SUCCESS)
        return XST_FAILURE;

    return XAxiVdma_DmaStart(&Vdma, XAXIVDMA_WRITE);
}

static int start_mm2s_single(uint8_t *src)
{
    XAxiVdma_DmaSetup rd = {0};
    rd.VertSizeInput      = IMG_H;
    rd.HoriSizeInput      = IMG_W;
    rd.Stride             = IMG_W;
    rd.FrameDelay         = 0;
    rd.EnableCircularBuf  = 0;
    rd.EnableSync         = 0;
    rd.PointNum           = 0;
    rd.EnableFrameCounter = 1;
    rd.FixedFrameStoreAddr = 0;

    if (XAxiVdma_DmaConfig(&Vdma, XAXIVDMA_READ, &rd) != XST_SUCCESS)
        return XST_FAILURE;

    UINTPTR addrs[XPAR_AXI_VDMA_0_NUM_FSTORES];
    for (int i = 0; i < XPAR_AXI_VDMA_0_NUM_FSTORES; i++) addrs[i] = (UINTPTR)src;
    if (XAxiVdma_DmaSetBufferAddr(&Vdma, XAXIVDMA_READ, addrs) != XST_SUCCESS)
        return XST_FAILURE;

    return XAxiVdma_DmaStart(&Vdma, XAXIVDMA_READ);
}

static int wait_gpio_bit(uint32_t bit_mask, uint32_t timeout_iters)
{
    for (uint32_t i = 0; i < timeout_iters; i++) {
        if (XGpio_DiscreteRead(&Gpio, GPIO_CH_STATUS) & bit_mask) return 0;
    }
    return -1;
}

static int wait_vdma_idle(u16 dir, uint32_t timeout_iters)
{
    for (uint32_t i = 0; i < timeout_iters; i++) {
        u32 sr = XAxiVdma_GetStatus(&Vdma, dir);
        if (sr & XAXIVDMA_SR_ERR_ALL_MASK) return -2;
        if (sr & XAXIVDMA_IXR_FRMCNT_MASK) {
            XAxiVdma_IntrClear(&Vdma, XAXIVDMA_IXR_FRMCNT_MASK, dir);
            return 0;
        }
    }
    return -1;
}

int main(void)
{
    XTime t0, t1, t2, t3;
    uint32_t st;

    xil_printf("\r\n=== ADAS Two-Pass Pipeline Bring-Up ===\r\n");

    if (XGpio_Initialize(&Gpio, XPAR_AXI_GPIO_0_BASEADDR) != XST_SUCCESS) {
        xil_printf("ERROR: GPIO init failed\r\n");
        return -1;
    }
    XGpio_SetDataDirection(&Gpio, GPIO_CH_CTRL,   0x0u);
    XGpio_SetDataDirection(&Gpio, GPIO_CH_STATUS, 0x3FFFu);
    XGpio_DiscreteWrite(&Gpio, GPIO_CH_CTRL, 0x0u);

    if (vdma_init() != XST_SUCCESS) {
        xil_printf("ERROR: VDMA init failed\r\n");
        return -1;
    }

    if (f_mount(&FatFs, "0:/", 1) != FR_OK) {
        xil_printf("ERROR: SD mount failed\r\n");
        return -1;
    }
    if (load_raw(INPUT_FILE, in_buf, FRAME_BYTES) != 0) {
        xil_printf("ERROR: Failed to read %s\r\n", INPUT_FILE);
        return -1;
    }

    /* Flush input buffer before DMA read; invalidate output buffers */
    Xil_DCacheFlushRange((UINTPTR)in_buf, FRAME_BYTES);
    Xil_DCacheInvalidateRange((UINTPTR)edge_buf, FRAME_BYTES);
    Xil_DCacheInvalidateRange((UINTPTR)out_buf, FRAME_BYTES);

    /* ---------- PASS 1: Canny + M4 (edge map -> edge_buf, gray_fb captured) ---------- */
    XAxiVdma_IntrClear(&Vdma, XAXIVDMA_IXR_ALL_MASK, XAXIVDMA_READ);
    XAxiVdma_IntrClear(&Vdma, XAXIVDMA_IXR_ALL_MASK, XAXIVDMA_WRITE);
    XTime_GetTime(&t0);
    if (start_s2mm_single(edge_buf) != XST_SUCCESS || start_mm2s_single(in_buf) != XST_SUCCESS) {
        xil_printf("ERROR: Pass 1 VDMA start failed\r\n");
        return -1;
    }
    if (wait_gpio_bit(0x1u, 10000000u) != 0) {
        xil_printf("ERROR: M4 sticky frame_done timeout (S2MM SR=0x%08lx)\r\n",
                   (unsigned long)XAxiVdma_GetStatus(&Vdma, XAXIVDMA_WRITE));
        return -1;
    }
    if (XAxiVdma_GetStatus(&Vdma, XAXIVDMA_WRITE) & XAXIVDMA_SR_ERR_ALL_MASK) {
        xil_printf("ERROR: Pass 1 S2MM error (SR=0x%08lx)\r\n",
                   (unsigned long)XAxiVdma_GetStatus(&Vdma, XAXIVDMA_WRITE));
        return -1;
    }
    if (XAxiVdma_GetStatus(&Vdma, XAXIVDMA_READ) & XAXIVDMA_SR_ERR_ALL_MASK) {
        xil_printf("ERROR: Pass 1 MM2S error (SR=0x%08lx)\r\n",
                   (unsigned long)XAxiVdma_GetStatus(&Vdma, XAXIVDMA_READ));
        return -1;
    }
    /* Wait for final S2MM burst flush into DDR3 */
    (void)wait_vdma_idle(XAXIVDMA_WRITE, 100000u);
    XTime_GetTime(&t1);

    /* Stop MM2S & S2MM before Pass 2 */
    XAxiVdma_DmaStop(&Vdma, XAXIVDMA_READ);
    XAxiVdma_DmaStop(&Vdma, XAXIVDMA_WRITE);

    /* ---------- PASS 2: Single-shot gray_fb replay -> M5 overlay -> out_buf ---------- */
    XAxiVdma_IntrClear(&Vdma, XAXIVDMA_IXR_ALL_MASK, XAXIVDMA_WRITE);
    XTime_GetTime(&t2);
    if (start_s2mm_single(out_buf) != XST_SUCCESS) {
        xil_printf("ERROR: Pass 2 S2MM start failed\r\n");
        return -1;
    }
    /* Rising edge 0->1 triggers pre-fetched single-shot replay of 76,800 pixels */
    XGpio_DiscreteWrite(&Gpio, GPIO_CH_CTRL, 0x1u);

    /*
     * Poll sticky m5_frame_done (GPIO Ch2 bit [2]) + S2MM error mask.
     * Note: Verified on ZedBoard silicon that single-shot replay writes all
     * 76,800 bytes cleanly while C_USE_S2MM_FSYNC=2 may hold SR[12]=0 until a
     * subsequent tuser SOF.
     */
    if (wait_gpio_bit(0x4u, 10000000u) != 0) {
        xil_printf("ERROR: M5 sticky frame_done timeout (S2MM SR=0x%08lx)\r\n",
                   (unsigned long)XAxiVdma_GetStatus(&Vdma, XAXIVDMA_WRITE));
        return -1;
    }
    usleep(100); /* Allow final S2MM HP0 burst to drain to DDR3 */
    if (XAxiVdma_GetStatus(&Vdma, XAXIVDMA_WRITE) & XAXIVDMA_SR_ERR_ALL_MASK) {
        xil_printf("ERROR: Pass 2 S2MM error (SR=0x%08lx)\r\n",
                   (unsigned long)XAxiVdma_GetStatus(&Vdma, XAXIVDMA_WRITE));
        return -1;
    }
    XTime_GetTime(&t3);
    XAxiVdma_DmaStop(&Vdma, XAXIVDMA_WRITE);

    /* Read final status before clearing mode_overlay_replay */
    st = XGpio_DiscreteRead(&Gpio, GPIO_CH_STATUS);
    XGpio_DiscreteWrite(&Gpio, GPIO_CH_CTRL, 0x0u);

    /* Invalidate caches after DMA writes */
    Xil_DCacheInvalidateRange((UINTPTR)edge_buf, FRAME_BYTES);
    Xil_DCacheInvalidateRange((UINTPTR)out_buf, FRAME_BYTES);

    uint32_t dep_warn = (st >> 3) & 0x1u;
    uint32_t raw_off  = (st >> 4) & 0x3FFu;
    int32_t  dep_off  = (raw_off & 0x200u) ? (int32_t)raw_off - 1024 : (int32_t)raw_off;

    uint32_t p1_us = (uint32_t)(((t1 - t0) * 1000000ULL) / COUNTS_PER_SECOND);
    uint32_t p2_us = (uint32_t)(((t3 - t2) * 1000000ULL) / COUNTS_PER_SECOND);
    uint32_t tot_us = (uint32_t)(((t3 - t0) * 1000000ULL) / COUNTS_PER_SECOND);
    uint32_t fps = (tot_us > 0) ? (1000000u / tot_us) : 0u;

    xil_printf("Status: dep_warn=%lu dep_offset=%ld\r\n", (unsigned long)dep_warn, (long)dep_off);
    xil_printf("Timing (PL+VDMA only): Pass1=%lu us | Pass2=%lu us | Total=%lu us | ~%lu FPS\r\n",
               (unsigned long)p1_us, (unsigned long)p2_us, (unsigned long)tot_us, (unsigned long)fps);

    if (save_raw(EDGE_FILE, edge_buf, FRAME_BYTES) == 0 &&
        save_raw(OUT_FILE,  out_buf,  FRAME_BYTES) == 0) {
        xil_printf("PASS: Saved %s and %s\r\n", EDGE_FILE, OUT_FILE);
    } else {
        xil_printf("ERROR: Failed saving output RAW files to SD\r\n");
        return -1;
    }

    return 0;
}
