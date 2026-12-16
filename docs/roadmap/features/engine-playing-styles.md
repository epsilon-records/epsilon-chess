# Engine playing styles

Status: implementation in PR #111.

Epsilon Engine exposes four qualitative profiles:

- **Balanced:** normal single-principal-variation search.
- **Tactical:** searches several close root alternatives and applies a bounded preference to checks, captures, forks, and forcing opportunities.
- **Positional:** searches several close root alternatives and applies a bounded preference to quiet improvements and safer piece placement.
- **Beginner-friendly:** uses a fixed reduced search budget and deterministic selection among candidate lines.

The profiles are behavioral presets, not calibrated Elo ratings. They do not promise a rating, win rate, or fixed playing strength. The beginner-friendly profile uses a fixed skill budget; the other profiles retain full search strength and apply only a bounded root-choice bias.

The selected profile is persisted locally and is applied to Epsilon Engine for both timed and untimed games. External UCI engines retain their own settings; the Epsilon profile selector is hidden when an external engine is selected.

Validation covers profile-to-search settings, legal moves, deterministic choices for identical positions, Rust engine tests, Swift bridge tests, and macOS/iOS builds.
