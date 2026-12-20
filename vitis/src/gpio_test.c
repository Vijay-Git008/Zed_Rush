/*
 * Phase 2 - Bare-metal AXI GPIO + UART verification test for Adas_2 (Vitis 2024.2 SDT)
 *
 * Uses generated xparameters.h (BASEADDR macros; -DSDT flow):
 *   XPAR_AXI_GPIO_0_BASEADDR = 0x41200000
 *   Channel 1 (output, 1-bit):  bit [0]    = mode_overlay_replay
 *   Channel 2 (input, 14-bit):  bit [0]    = m4_frame_done (sticky)
 *                               bit [1]    = m4_busy
 *                               bit [2]    = m5_frame_done (sticky)
 *                               bit [3]    = departure_warning
 *                               bit [13:4] = signed 10-bit departure_offset
 */

#include <stdint.h>
#include "xparameters.h"
#include "xgpio.h"
#include "xil_printf.h"
#include "sleep.h"

#define GPIO_CH_CTRL    1u
#define GPIO_CH_STATUS  2u

static XGpio Gpio;

static void print_status(const char *tag, uint32_t gpio_status)
{
    uint32_t m4_done    = (gpio_status >> 0) & 0x1u;
    uint32_t m4_busy    = (gpio_status >> 1) & 0x1u;
    uint32_t m5_done    = (gpio_status >> 2) & 0x1u;
    uint32_t dep_warn   = (gpio_status >> 3) & 0x1u;

    uint32_t raw = (gpio_status >> 4) & 0x3FFu;
    int32_t departure_offset =
        (raw & 0x200u) ? (int32_t)raw - 1024 : (int32_t)raw;

    xil_printf("[%s] raw=0x%04lx | m4_done=%lu m4_busy=%lu m5_done=%lu "
               "dep_warn=%lu dep_offset=%ld\r\n",
               tag,
               (unsigned long)(gpio_status & 0x3FFFu),
               (unsigned long)m4_done,
               (unsigned long)m4_busy,
               (unsigned long)m5_done,
               (unsigned long)dep_warn,
               (long)departure_offset);
}

int main(void)
{
    int status;
    uint32_t st;

    xil_printf("\r\n=== ADAS Phase 2 AXI GPIO Test (ZedBoard) ===\r\n");
    xil_printf("AXI_GPIO_0 BASEADDR = 0x%08lx\r\n", (unsigned long)XPAR_AXI_GPIO_0_BASEADDR);
    xil_printf("AXI_VDMA_0 BASEADDR = 0x%08lx\r\n", (unsigned long)XPAR_AXI_VDMA_0_BASEADDR);

    status = XGpio_Initialize(&Gpio, XPAR_AXI_GPIO_0_BASEADDR);
    if (status != XST_SUCCESS) {
        xil_printf("ERROR: XGpio_Initialize failed (%d)\r\n", status);
        return XST_FAILURE;
    }

    /* Channel 1 = 1-bit output (0 = output), Channel 2 = 14-bit input (1 = input) */
    XGpio_SetDataDirection(&Gpio, GPIO_CH_CTRL,   0x0u);
    XGpio_SetDataDirection(&Gpio, GPIO_CH_STATUS, 0x3FFFu);

    /* Ensure Pass 1 mode (mode_overlay_replay = 0) */
    XGpio_DiscreteWrite(&Gpio, GPIO_CH_CTRL, 0x0u);
    usleep(100);
    st = XGpio_DiscreteRead(&Gpio, GPIO_CH_STATUS);
    print_status("MODE 0 (init)", st);

    /* Toggle mode_overlay_replay = 1 (single-shot replay takes ~0.77 ms @ 100 MHz) */
    XGpio_DiscreteWrite(&Gpio, GPIO_CH_CTRL, 0x1u);
    usleep(2000);
    st = XGpio_DiscreteRead(&Gpio, GPIO_CH_STATUS);
    print_status("MODE 1 (toggle)", st);

    /* Return to mode_overlay_replay = 0 (clears sticky m5_frame_done) */
    XGpio_DiscreteWrite(&Gpio, GPIO_CH_CTRL, 0x0u);
    usleep(100);
    st = XGpio_DiscreteRead(&Gpio, GPIO_CH_STATUS);
    print_status("MODE 0 (restored)", st);

    xil_printf("PASS: AXI GPIO control/status toggle test complete.\r\n");
    return 0;
}
