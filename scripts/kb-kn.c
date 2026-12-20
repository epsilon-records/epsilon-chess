// Offline generator only. Compile against Fathom as described in docs/draw-offers.md.
#include "tbprobe.c"

int main(int argc, char **argv) {
    if (argc != 2 || !tb_init(argv[1])) return 1;
    unsigned legal = 0, exceptions = 0;
    for (unsigned key = 0; key < (1u << 25); key++) {
        unsigned king = key >> 19;
        // Reflect the bishop's king into the a1-d1-d4 triangle.
        if (king % 8 > 3 || king / 8 > king % 8) continue;
        uint64_t wk = 1ULL << king, bk = 1ULL << ((key >> 13) & 63);
        uint64_t b = 1ULL << ((key >> 7) & 63), n = 1ULL << ((key >> 1) & 63);
        Pos p = {wk | b, bk | n, wk | bk, 0, 0, b, n, 0, 0, 0, key & 1};
        if (!is_valid(&p)) continue;
        unsigned outcome = tb_probe_wdl(p.white, p.black, p.kings, 0, 0, b, n, 0, 0, 0, 0, p.turn);
        if (outcome == TB_RESULT_FAILED) return 2;
        legal++;
        if (outcome != TB_DRAW) {
            printf("%u\n", key);
            exceptions++;
        }
    }
    fprintf(stderr, "%u legal, %u non-draws\n", legal, exceptions);
    return 0;
}
