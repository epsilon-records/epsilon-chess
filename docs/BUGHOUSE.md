# Bughouse rules foundation (experimental)

The engine exposes a deterministic two-board `Bughouse` state machine. Board 0 is A;
board 1 is B; color 0 is White and 1 is Black. Team 0 is A-white/B-black;
team 1 is A-black/B-white. Both boards start in the standard position.

Normal moves use UCI; drops use uppercase piece notation such as `N@f3`.
Captures transfer to the partner's bank, promoted captures revert to pawns,
and a drop consumes exactly one bank piece. Pawns cannot be dropped on the
first/eighth rank. A dropped pawn on its starting rank can double-step.
Normal moves and drops must leave the moving king safe. An occupied square
cannot be used for a drop.

This MVP follows the waiting-for-a-piece approach described in the
[Chess.com Bughouse rules](https://support.chess.com/en/articles/8615092-what-is-bughouse):
a check with no normal reply is not mate if some future piece drop could
legally answer it, even with an empty bank. An unblockable checkmate ends both
boards. A stalemated player waits for a transfer or authoritative timeout.
Standard repetition, fifty-move and insufficient-material draws are not used.
This is a chosen ruleset, not a claim that every bughouse federation uses it.

The rules module has no network, clock, account or database dependencies.
A match service must serialize both boards' events in one transaction,
authenticate seats, enforce authoritative clocks and expected versions,
deduplicate commands, persist state and events, and stop both boards atomically.
A forfeit call is a trusted internal transition only; never expose it without
authorization and clock validation. The 20,000-action resource ceiling requires
an explicit match-service adjudication policy before public deployment.

The app and web interfaces, team invitations, matchmaking, clocks, reconnect,
spectators and ratings are outstanding. Do not market the variant as playable
until those integrations and concurrency tests pass.

Run focused tests: `cargo test --manifest-path engine/Cargo.toml bughouse`.
