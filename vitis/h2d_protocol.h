/*
 * h2d_protocol.h - Packet format and packet handling for the H2D/D2H adder benchmark.
 *
 * This file and h2d_protocol.c are SHARED: the same source is compiled
 *   - by gcc on the laptop  (emulation: virtual_board.exe), and
 *   - by Vitis for the ARM  (physical board).
 *
 * ---------------- Packet format (all multi-byte fields little-endian) ----------------
 * Header, 12 bytes, same layout in both directions:
 *   offset 0   u32  magic      0x31443248 = ASCII "H2D1" -> "this packet is ours"
 *   offset 4   u32  packet_id  chosen by MATLAB (1, 2, 3, ...), copied into the reply
 *   offset 8   u16  count      number of A,B pairs (request) or results (reply), 1..180
 *   offset 10  u16  flags      bit 0      = LAST (last packet of the data set)
 *                              bits 15..8 = status, replies only (0 = OK, see H2D_STATUS_*)
 *
 * Request payload: count x 8 bytes, each = [A u32][B u32]
 *   -> exactly one AXI-Stream input beat of adder_axis (tdata[31:0]=A, [63:32]=B)
 * Reply payload:   count x 8 bytes, each = [sum u32][bit0 carry, bit1 overflow][3 zero bytes]
 *   -> exactly one AXI-Stream output beat of adder_axis ({30'b0, ovf, carry, sum})
 *
 * Largest packet: 12 + 180*8 = 1452 bytes (fits in one Ethernet frame, no IP fragmentation).
 */
#ifndef H2D_PROTOCOL_H
#define H2D_PROTOCOL_H

#include <stdint.h>

#define H2D_MAGIC          0x31443248u   /* "H2D1" */
#define H2D_HDR_BYTES      12u
#define H2D_ITEM_BYTES     8u            /* one A,B pair or one result */
#define H2D_MAX_PAIRS      180u
#define H2D_MAX_PACKET     (H2D_HDR_BYTES + H2D_MAX_PAIRS * H2D_ITEM_BYTES)
#define H2D_FLAG_LAST      0x0001u

/* Status codes sent back in flags[15:8] */
#define H2D_STATUS_OK          0u
#define H2D_STATUS_BAD_MAGIC   1u   /* magic is not "H2D1"                    */
#define H2D_STATUS_BAD_COUNT   2u   /* count is 0 or more than 180            */
#define H2D_STATUS_BAD_LENGTH  3u   /* packet length != 12 + 8*count          */
#define H2D_STATUS_COMPUTE     4u   /* the PL/compute step reported an error  */

/*
 * The "PL plug": compute C = A + B for n items.
 *   in  : n x 8 bytes in request-payload format (= AXI-Stream input beats)
 *   out : n x 8 bytes in reply-payload format  (= AXI-Stream output beats)
 * Returns 0 on success, non-zero on failure.
 * Board:     DMA -> adder_axis in the PL -> DMA.
 * Emulation: a C model of adder_axis.
 */
typedef int (*h2d_compute_fn)(const uint8_t *in, uint32_t n, uint8_t *out);

/* Counters, so both the board and the emulation can report what happened. */
typedef struct {
    uint32_t rx_packets;     /* every packet handed to h2d_handle_packet     */
    uint32_t rx_too_short;   /* shorter than a header: no reply possible     */
    uint32_t rx_rejected;    /* failed a sanity check: error reply sent      */
    uint32_t rx_ok;          /* passed all checks and computed               */
    uint32_t compute_errors; /* compute step failed                          */
    uint32_t tx_packets;     /* replies built                                */
    uint32_t pairs_done;     /* A,B pairs computed                           */
    uint32_t last_seen;      /* packets that carried the LAST flag           */
} h2d_stats_t;

/*
 * Handle one received packet and build the reply.
 *   in, in_len : the received packet (UDP payload)
 *   out, out_cap : buffer for the reply (at least H2D_MAX_PACKET bytes)
 *   compute    : the PL plug
 *   st         : counters, updated
 * Returns the reply length in bytes, or 0 if no reply should be sent
 * (packet too short to even contain a packet ID).
 */
uint32_t h2d_handle_packet(const uint8_t *in, uint32_t in_len,
                           uint8_t *out, uint32_t out_cap,
                           h2d_compute_fn compute, h2d_stats_t *st);

#endif /* H2D_PROTOCOL_H */
