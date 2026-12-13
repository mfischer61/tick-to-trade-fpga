/* t2t.c - software reference of the same tick-to-trade path, for comparison.
 *
 * Same wire format, same 4-level book, same imbalance strategy and risk
 * checks (rate limit expressed per message here). Reads the feed file
 * produced by gen_feed.py, processes it in a tight loop, and reports
 * per-message latency percentiles measured with clock_gettime around the
 * parse -> book -> strategy -> risk -> encode path for each message.
 *
 *   gcc -O3 -march=native -o t2t t2t.c && ./t2t feed.bin
 */
#define _GNU_SOURCE
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define LEVELS 4

static inline uint32_t be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}
static inline uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + ts.tv_nsec;
}
static int cmp_u64(const void *a, const void *b) {
    uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
    return x < y ? -1 : x > y;
}

typedef struct {
    uint32_t bpx[LEVELS], bqt[LEVELS], apx[LEVELS], aqt[LEVELS];
} book_t;

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s feed.bin\n", argv[0]); return 1; }
    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror("feed"); return 1; }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t *buf = malloc(n);
    if (fread(buf, 1, n, f) != (size_t)n) { perror("read"); return 1; }
    fclose(f);

    const uint32_t imb_sh = 2, clip = 100, max_qty = 100, max_pos = 1000;
    book_t bk; memset(&bk, 0, sizeof bk);
    int64_t pos = 0;
    uint32_t token = 1, orders = 0, msgs = 0;
    uint8_t out[14];
    volatile uint8_t sink = 0;

    size_t cap = n / 10 + 16;
    uint64_t *lat = malloc(cap * sizeof *lat);
    size_t nl = 0;

    for (int rep = 0; rep < 2; rep++) {        /* rep 0 warms caches, rep 1 measured */
        memset(&bk, 0, sizeof bk); pos = 0; token = 1; orders = 0; msgs = 0; nl = 0;
        long i = 0;
        while (i < n) {
            uint64_t t0 = now_ns();
            const uint8_t *p = buf + i;
            int len;
            if (p[0] == 'L') {
                len = 11;
                int bid = p[1] == 'B';
                int lvl = p[2] & 3;
                uint32_t px = be32(p + 3), q = be32(p + 7);
                if (bid) { bk.bpx[lvl] = px; bk.bqt[lvl] = q; }
                else     { bk.apx[lvl] = px; bk.aqt[lvl] = q; }
                uint32_t bbp = bk.bpx[0], bbq = bk.bqt[0], bap = bk.apx[0], baq = bk.aqt[0];
                int tight = bbq && baq && bap == bbp + 1;
                int buy  = tight && (uint64_t)bbq >= ((uint64_t)baq << imb_sh);
                int sell = tight && (uint64_t)baq >= ((uint64_t)bbq << imb_sh);
                if (buy || sell) {
                    uint32_t oq = buy ? (baq < clip ? baq : clip) : (bbq < clip ? bbq : clip);
                    uint32_t opx = buy ? bap : bbp;
                    int64_t np = pos + (buy ? (int64_t)oq : -(int64_t)oq);
                    if (oq && oq <= max_qty && llabs(np) <= max_pos) {
                        pos = np;
                        out[0] = 'O';
                        out[1] = token >> 24; out[2] = token >> 16; out[3] = token >> 8; out[4] = token;
                        out[5] = buy ? 'B' : 'S';
                        out[6] = oq >> 24; out[7] = oq >> 16; out[8] = oq >> 8; out[9] = oq;
                        out[10] = opx >> 24; out[11] = opx >> 16; out[12] = opx >> 8; out[13] = opx;
                        sink ^= out[13];
                        token++; orders++;
                    }
                }
            } else if (p[0] == 'T') {
                len = 10;
            } else {
                len = 1;
            }
            uint64_t t1 = now_ns();
            if (rep && p[0] == 'L') lat[nl++] = t1 - t0;
            i += len;
            msgs++;
        }
    }
    qsort(lat, nl, sizeof *lat, cmp_u64);
    printf("{\"messages\": %u, \"orders\": %u, \"lat_ns_p50\": %lu, \"lat_ns_p99\": %lu, "
           "\"lat_ns_p999\": %lu, \"lat_ns_max\": %lu}\n",
           msgs, orders, lat[nl / 2], lat[nl * 99 / 100], lat[nl * 999 / 1000], lat[nl - 1]);
    (void)sink;
    return 0;
}
