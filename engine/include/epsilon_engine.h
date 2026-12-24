// C interface to the Epsilon Chess engine (Rust). See engine/src/ffi.rs.
// Every char* returned must be released with ec_string_free. Colors: 0 white, 1 black.
#ifndef EPSILON_ENGINE_H
#define EPSILON_ENGINE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct Game ECGame;

char *ec_setup_error(const char *fen);
ECGame *ec_game_new(const char *fen);
void ec_game_free(ECGame *game);
char *ec_game_state(const ECGame *game);
bool ec_game_record_score(ECGame *game, const char *score);
bool ec_game_play(ECGame *game, const char *uci);
void ec_game_undo(ECGame *game);
void ec_game_resign(ECGame *game, uint32_t color);
void ec_game_agree_draw(ECGame *game);
// NULL claims now. Otherwise the legal intended UCI move is checked but not played.
bool ec_game_claim_draw(ECGame *game, const char *intended);
void ec_game_flag(ECGame *game, uint32_t color);

char *ec_decide(const char *position, uint32_t max_depth, uint32_t time_ms, uint32_t mate_moves,
                bool use_book);
char *ec_move_quality(const char *position, const char *uci);
char *ec_decide_with_style(const char *position, uint32_t max_depth, uint32_t time_ms,
                           uint32_t mate_moves, bool use_book, uint32_t style);
char *ec_decide_with_elo(const char *position, uint32_t max_depth, uint32_t time_ms,
                         uint32_t mate_moves, bool use_book, uint32_t style, uint32_t elo);
bool ec_accepts_draw(const char *position, uint32_t color, uint32_t depth, uint32_t time_ms);
bool ec_has_mating_material(const char *fen, uint32_t color);

int32_t eb_render_v1(const uint8_t *input, uint8_t *out, int32_t size, int32_t flags,
                     uint32_t light, uint32_t dark);
int32_t eb_hit_v1(int32_t x, int32_t y, int32_t size, int32_t flipped);

void ec_string_free(char *s);
const char *ec_version(void);

#ifdef __cplusplus
}
#endif

#endif
