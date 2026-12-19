/*
 * h2d_board.c - The program that runs on the PYNQ-Z2's ARM processor (the PS).
 *
 * Job: MATLAB --UDP--> [this program] --DMA--> adder_axis (PL) --DMA--> [this program] --UDP--> MATLAB
 *
 * What is in this file (top to bottom):
 *   1. Settings       - IP address, UDP port, DMA address, timeouts
 *   2. DMA plug       - h2d_compute_fn for the real PL: copy pairs -> DMA -> adder -> DMA -> copy results
 *   3. UDP receive    - lwIP calls this for every packet that arrives on port 5001
 *   4. main()         - start Ethernet + lwIP with a fixed IP, then loop forever
 *
 * The packet rules (checks, error replies, reply header) are NOT here: they are in
 * ../core/h2d_protocol.c, the same file that passed the laptop emulation with MATLAB.
 *
 * Design notes
 *   - Fixed IP 192.168.10.10, no DHCP (a direct cable has no DHCP server).
 *   - No timer interrupt is used. The platform has no "tick timer" selected
 *     (XILTIMER_tick_timer = None), so the few periodic lwIP jobs (ARP table ageing,
 *     cable link check) are run from the main loop by reading the ARM global timer.
 *   - The AXI DMA is driven through its registers directly, in "simple" mode, with the
 *     same register sequence that passed the VIP simulation (S2MM first, then MM2S).
 *   - The DMA reads/writes DDR directly, but the ARM keeps copies of memory in its data
 *     cache. So: FLUSH the input buffer before the DMA reads it, INVALIDATE the output
 *     buffer before and after the DMA writes it. Without this, results can be stale.
 */
#include <stdint.h>
#include <string.h>

#include "xparameters.h"
#include "xil_io.h"
#include "xil_cache.h"
#include "xil_printf.h"
#include "xiltimer.h"          /* XTime_GetTime(), COUNTS_PER_SECOND (ARM global timer) */

#include "lwip/init.h"
#include "lwip/netif.h"
#include "lwip/ip_addr.h"
#include "lwip/pbuf.h"
#include "lwip/udp.h"
#include "lwip/etharp.h"
#include "netif/xadapter.h"

#include "h2d_protocol.h"

/* ============================== 1. Settings ============================== */

#define BOARD_IP_1  192            /* board:  192.168.10.10 */
#define BOARD_IP_2  168
#define BOARD_IP_3  10
#define BOARD_IP_4  10
#define GW_IP_4     1              /* laptop: 192.168.10.1 (not really used, same subnet) */
#define H2D_UDP_PORT 5001          /* must match h2d_host.m "Port" */

/* Ethernet MAC address of the board (any value that is unique on your cable is fine). */
static unsigned char board_mac[6] = { 0x00, 0x0a, 0x35, 0x00, 0x01, 0x02 };

/* AXI DMA register map (AXI DMA v7.1, simple mode, 32-bit addresses) */
#define DMA_BASE        XPAR_AXI_DMA_0_BASEADDR     /* 0x40400000 */
#define MM2S_DMACR      0x00u   /* memory -> stream (to the adder): control  */
#define MM2S_DMASR      0x04u   /*                                   status   */
#define MM2S_SA         0x18u   /*                                   source address */
#define MM2S_LENGTH     0x28u   /*                                   bytes (writing it STARTS the transfer) */
#define S2MM_DMACR      0x30u   /* stream -> memory (from the adder): control */
#define S2MM_DMASR      0x34u   /*                                   status   */
#define S2MM_DA         0x48u   /*                                   destination address */
#define S2MM_LENGTH     0x58u   /*                                   buffer bytes; after the end = bytes received */

#define DMACR_RS        0x00000001u  /* run/stop                          */
#define DMACR_RESET     0x00000004u  /* soft reset (resets both channels)  */
#define DMASR_HALTED    0x00000001u
#define DMASR_IDLE      0x00000002u
#define DMASR_ERR_MASK  0x00000070u  /* bits 6:4 = internal, slave, decode error */
#define DMASR_IOC       0x00001000u  /* bit 12 = transfer complete             */
#define DMASR_IRQ_ALL   0x00007000u  /* bits 14:12, write 1 to clear           */

#define DMA_TIMEOUT_US  10000u       /* 10 ms; one 180-pair packet needs ~ a few us */

/* DMA buffers: 64-byte aligned (cache line is 32 bytes, DMA needs 8-byte alignment)
 * and a whole number of cache lines long, so cache flush/invalidate never touches
 * any other variable. They live in DDR (the linker script puts all data in DDR). */
#define DMA_BUF_BYTES   1472u                        /* >= 180*8 = 1440, multiple of 32 */
static uint8_t dma_src[DMA_BUF_BYTES] __attribute__((aligned(64)));  /* pairs  -> PL */
static uint8_t dma_dst[DMA_BUF_BYTES] __attribute__((aligned(64)));  /* results <- PL */

/* Packet buffers (plain CPU memory, no DMA). */
static uint8_t rx_buf[H2D_MAX_PACKET];
static uint8_t tx_buf[H2D_MAX_PACKET];

static struct netif board_netif;
static h2d_stats_t  stats;

/* Extra board-only counters */
static uint32_t dma_errors;          /* DMA error bit / wrong byte count / timeout */
static uint32_t tx_fail;             /* reply could not be sent (out of memory etc.) */
static XTime    dma_ticks_total;     /* time spent inside the DMA plug (global timer ticks) */
static uint32_t dma_calls;

/* ============================== Small helpers ============================== */

static inline void dma_wr(uint32_t off, uint32_t v) { Xil_Out32(DMA_BASE + off, v); }
static inline uint32_t dma_rd(uint32_t off)         { return Xil_In32(DMA_BASE + off); }

static XTime now_ticks(void)
{
    XTime t;
    XTime_GetTime(&t);
    return t;
}

static uint32_t ticks_to_us(XTime ticks)
{
    return (uint32_t)((ticks * 1000000ull) / (XTime)COUNTS_PER_SECOND);
}

/* Reset the DMA (both channels) and wait until the reset bit clears. 0 = OK. */
static int dma_reset(void)
{
    XTime start = now_ticks();
    dma_wr(MM2S_DMACR, DMACR_RESET);
    while (dma_rd(MM2S_DMACR) & DMACR_RESET) {
        if (ticks_to_us(now_ticks() - start) > DMA_TIMEOUT_US) {
            return -1;
        }
    }
    return 0;
}

/* ============================== 2. DMA plug ==============================
 * Same signature as the emulation's C adder model (h2d_compute_fn), so
 * h2d_protocol.c does not know or care that the real PL is doing the work.
 *   in  : n items of 8 bytes [A][B]          (request payload)
 *   out : n items of 8 bytes [sum][flags][0] (reply payload)
 * Returns 0 = OK, non-zero = failure (protocol then replies with status 4 = COMPUTE).
 */
static int pl_compute(const uint8_t *in, uint32_t n, uint8_t *out)
{
    const uint32_t bytes = n * H2D_ITEM_BYTES;
    uint32_t mm2s_sr = 0, s2mm_sr = 0, got;
    XTime start;

    if (n == 0 || bytes > DMA_BUF_BYTES) {
        return 1;
    }
    start = now_ticks();

    /* a) Copy the pairs into the aligned DMA buffer and push them out of the cache to DDR. */
    memcpy(dma_src, in, bytes);
    Xil_DCacheFlushRange((INTPTR)dma_src, DMA_BUF_BYTES);

    /* b) Drop any cached copy of the output buffer, so no old cache line can later be
     *    written back on top of the results the DMA is about to put in DDR. */
    Xil_DCacheInvalidateRange((INTPTR)dma_dst, DMA_BUF_BYTES);

    /* c) Clear old "done/error" flags, then arm the RECEIVE side first (S2MM), so it is
     *    ready before the first result leaves the adder. */
    dma_wr(MM2S_DMASR, DMASR_IRQ_ALL);
    dma_wr(S2MM_DMASR, DMASR_IRQ_ALL);

    dma_wr(S2MM_DMACR, DMACR_RS);
    dma_wr(S2MM_DA,    (uint32_t)(UINTPTR)dma_dst);
    dma_wr(S2MM_LENGTH, bytes);                  /* exactly n results, as in the VIP test.
                                                    TLAST early -> got < bytes (caught below);
                                                    TLAST late  -> DMA error bit (caught below) */

    /* d) Start the SEND side (MM2S): writing LENGTH starts the transfer. */
    dma_wr(MM2S_DMACR, DMACR_RS);
    dma_wr(MM2S_SA,    (uint32_t)(UINTPTR)dma_src);
    dma_wr(MM2S_LENGTH, bytes);

    /* e) Wait until both sides report done (IOC) or an error, with a timeout. */
    for (;;) {
        mm2s_sr = dma_rd(MM2S_DMASR);
        s2mm_sr = dma_rd(S2MM_DMASR);
        if ((mm2s_sr | s2mm_sr) & DMASR_ERR_MASK) {
            break;                                           /* error -> handled below */
        }
        if ((mm2s_sr & DMASR_IOC) && (s2mm_sr & DMASR_IOC)) {
            break;                                           /* both finished */
        }
        if (ticks_to_us(now_ticks() - start) > DMA_TIMEOUT_US) {
            break;                                           /* timeout -> handled below */
        }
    }

    got = dma_rd(S2MM_LENGTH);   /* bytes actually received (ends at the adder's TLAST) */

    if (((mm2s_sr | s2mm_sr) & DMASR_ERR_MASK) ||
        !(mm2s_sr & DMASR_IOC) || !(s2mm_sr & DMASR_IOC) ||
        got != bytes) {
        dma_errors++;
        xil_printf("DMA ERROR: n=%u MM2S_SR=0x%08x S2MM_SR=0x%08x got=%u bytes (want %u)\r\n",
                   (unsigned)n, (unsigned)mm2s_sr, (unsigned)s2mm_sr,
                   (unsigned)got, (unsigned)bytes);
        if (dma_reset() != 0) {
            xil_printf("DMA ERROR: reset did not finish\r\n");
        }
        return 1;
    }

    /* f) The DMA wrote DDR behind the cache's back: invalidate again, then read. */
    Xil_DCacheInvalidateRange((INTPTR)dma_dst, DMA_BUF_BYTES);
    memcpy(out, dma_dst, bytes);

    dma_ticks_total += now_ticks() - start;
    dma_calls++;
    return 0;
}

/* ============================== Status print ============================== */

static void print_stats(const char *why)
{
    uint32_t avg_us = dma_calls ? ticks_to_us(dma_ticks_total / dma_calls) : 0;

    xil_printf("[%s] rx=%u ok=%u rejected=%u short=%u compute_err=%u tx=%u tx_fail=%u "
               "pairs=%u last=%u dma_err=%u avg_dma_us=%u\r\n",
               why,
               (unsigned)stats.rx_packets, (unsigned)stats.rx_ok,
               (unsigned)stats.rx_rejected, (unsigned)stats.rx_too_short,
               (unsigned)stats.compute_errors, (unsigned)stats.tx_packets,
               (unsigned)tx_fail, (unsigned)stats.pairs_done,
               (unsigned)stats.last_seen, (unsigned)dma_errors, (unsigned)avg_us);
}

/* ============================== 3. UDP receive ==============================
 * lwIP calls this from xemacif_input() in the main loop (not from an interrupt),
 * once per UDP packet that arrives on port 5001. It must free the pbuf p.
 */
static void udp_rx(void *arg, struct udp_pcb *pcb, struct pbuf *p,
                   const ip_addr_t *addr, u16_t port)
{
    uint32_t in_len, copy_len, out_len;
    ip_addr_t reply_addr;
    struct pbuf *q;
    err_t err;

    (void)arg;
    if (p == NULL) {
        return;
    }

    /* Copy the UDP payload into one flat buffer (lwIP may split it over several pbufs).
     * in_len keeps the TRUE length, so an over-long packet is still reported as BAD_LENGTH;
     * h2d_protocol.c never reads past 12 + 8*count <= H2D_MAX_PACKET bytes. */
    in_len   = p->tot_len;
    copy_len = (in_len > H2D_MAX_PACKET) ? H2D_MAX_PACKET : in_len;
    pbuf_copy_partial(p, rx_buf, (u16_t)copy_len, 0);

    ip_addr_copy(reply_addr, *addr);   /* addr points into p: copy before freeing p */
    pbuf_free(p);

    /* The packet rules + PL compute (same code as the emulation, plus the DMA plug). */
    out_len = h2d_handle_packet(rx_buf, in_len, tx_buf, sizeof(tx_buf), pl_compute, &stats);

    if (out_len > 0) {
        q = pbuf_alloc(PBUF_TRANSPORT, (u16_t)out_len, PBUF_RAM);
        if (q == NULL) {
            tx_fail++;
        } else {
            pbuf_take(q, tx_buf, (u16_t)out_len);
            err = udp_sendto(pcb, q, &reply_addr, port);   /* back to MATLAB's IP and port */
            if (err != ERR_OK) {
                tx_fail++;
            }
            pbuf_free(q);
        }
    }

    /* Same idea as the virtual board: print a summary when MATLAB marks the last packet.
     * (Printing happens after the reply was sent, so it does not delay MATLAB.) */
    if (in_len >= H2D_HDR_BYTES && (rx_buf[10] & H2D_FLAG_LAST)) {
        print_stats("LAST packet");
    }
}

/* ============================== 4. main ============================== */

int main(void)
{
    ip_addr_t ipaddr, netmask, gw;
    struct udp_pcb *pcb;
    XTime last_1s;
    const XTime one_second = (XTime)COUNTS_PER_SECOND;

    xil_printf("\r\n===== H2D/D2H adder board program =====\r\n");

    /* DMA: start from a clean state. */
    if (dma_reset() != 0) {
        xil_printf("ERROR: AXI DMA did not come out of reset (is the bitstream loaded?)\r\n");
        return -1;
    }
    xil_printf("AXI DMA at 0x%08x reset OK\r\n", (unsigned)DMA_BASE);

    /* lwIP + Ethernet with a FIXED address (no DHCP). */
    IP4_ADDR(&ipaddr,  BOARD_IP_1, BOARD_IP_2, BOARD_IP_3, BOARD_IP_4);
    IP4_ADDR(&netmask, 255, 255, 255, 0);
    IP4_ADDR(&gw,      BOARD_IP_1, BOARD_IP_2, BOARD_IP_3, GW_IP_4);

    lwip_init();
    if (!xemac_add(&board_netif, &ipaddr, &netmask, &gw, board_mac,
                   XPAR_XEMACPS_0_BASEADDR)) {
        xil_printf("ERROR: could not start the Ethernet interface\r\n");
        return -1;
    }
    netif_set_default(&board_netif);
    netif_set_up(&board_netif);

    /* UDP "server" on port 5001. */
    pcb = udp_new();
    if (pcb == NULL) {
        xil_printf("ERROR: udp_new failed (out of memory)\r\n");
        return -1;
    }
    if (udp_bind(pcb, IP_ADDR_ANY, H2D_UDP_PORT) != ERR_OK) {
        xil_printf("ERROR: cannot bind UDP port %d\r\n", H2D_UDP_PORT);
        return -1;
    }
    udp_recv(pcb, udp_rx, NULL);

    xil_printf("Board IP %d.%d.%d.%d, listening on UDP port %d\r\n",
               BOARD_IP_1, BOARD_IP_2, BOARD_IP_3, BOARD_IP_4, H2D_UDP_PORT);
    xil_printf("Waiting for MATLAB (h2d_host) ...\r\n");

    /* Forever: take packets from the Ethernet hardware and give them to lwIP
     * (lwIP then calls udp_rx). Once per second, run lwIP's periodic jobs. */
    last_1s = now_ticks();
    for (;;) {
        xemacif_input(&board_netif);

        if (now_ticks() - last_1s >= one_second) {
            last_1s += one_second;
            etharp_tmr();                    /* ARP table ageing (ARP_TMR_INTERVAL = 1 s) */
            eth_link_detect(&board_netif);   /* notices cable unplug / re-plug            */
        }
    }

    /* never reached */
    return 0;
}
