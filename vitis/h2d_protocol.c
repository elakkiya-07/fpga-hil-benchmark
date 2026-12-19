/*
 * h2d_protocol.c - Packet handling shared by the emulation and the physical board.
 *
 * Steps for every received packet:
 *   1. sanity-check the header (magic, count, exact length)
 *   2. if bad  -> reply with an error status and the same packet ID, compute nothing
 *   3. if good -> hand the A,B pairs to the PL plug (compute), reply with the results
 *
 * Bytes are read and written one at a time (rd32/wr32), so the code is independent of
 * the CPU's alignment rules and works the same on the laptop (x86) and the ARM.
 */
#include "h2d_protocol.h"

static uint16_t rd16(const uint8_t *p)
{
    return (uint16_t)(p[0] | (p[1] << 8));
}

static uint32_t rd32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void wr16(uint8_t *p, uint16_t v)
{
    p[0] = (uint8_t)v;
    p[1] = (uint8_t)(v >> 8);
}

static void wr32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)v;
    p[1] = (uint8_t)(v >> 8);
    p[2] = (uint8_t)(v >> 16);
    p[3] = (uint8_t)(v >> 24);
}

static uint32_t write_header(uint8_t *out, uint32_t id, uint16_t count, uint16_t flags)
{
    wr32(out + 0, H2D_MAGIC);
    wr32(out + 4, id);
    wr16(out + 8, count);
    wr16(out + 10, flags);
    return H2D_HDR_BYTES;
}

/* Reply that carries only a header: count = 0, status in flags[15:8]. */
static uint32_t error_reply(uint8_t *out, uint32_t id, uint16_t last,
                            uint16_t status, h2d_stats_t *st)
{
    st->tx_packets++;
    return write_header(out, id, 0, (uint16_t)(last | (status << 8)));
}

uint32_t h2d_handle_packet(const uint8_t *in, uint32_t in_len,
                           uint8_t *out, uint32_t out_cap,
                           h2d_compute_fn compute, h2d_stats_t *st)
{
    uint32_t magic, id;
    uint16_t count, last;

    st->rx_packets++;

    /* Too short to contain a header: we cannot even read the packet ID, so no reply. */
    if (in_len < H2D_HDR_BYTES || out_cap < H2D_MAX_PACKET) {
        st->rx_too_short++;
        return 0;
    }

    magic = rd32(in + 0);
    id    = rd32(in + 4);
    count = rd16(in + 8);
    last  = (uint16_t)(rd16(in + 10) & H2D_FLAG_LAST);

    /* ---- Sanity checks ---- */
    if (magic != H2D_MAGIC) {
        st->rx_rejected++;
        return error_reply(out, id, last, H2D_STATUS_BAD_MAGIC, st);
    }
    if (count == 0 || count > H2D_MAX_PAIRS) {
        st->rx_rejected++;
        return error_reply(out, id, last, H2D_STATUS_BAD_COUNT, st);
    }
    if (in_len != H2D_HDR_BYTES + (uint32_t)count * H2D_ITEM_BYTES) {
        st->rx_rejected++;
        return error_reply(out, id, last, H2D_STATUS_BAD_LENGTH, st);
    }

    /* ---- Compute: request payload -> PL plug -> reply payload ---- */
    if (compute(in + H2D_HDR_BYTES, count, out + H2D_HDR_BYTES) != 0) {
        st->compute_errors++;
        return error_reply(out, id, last, H2D_STATUS_COMPUTE, st);
    }

    st->rx_ok++;
    st->pairs_done += count;
    if (last) {
        st->last_seen++;
    }
    st->tx_packets++;
    return write_header(out, id, count, last) + (uint32_t)count * H2D_ITEM_BYTES;
}
