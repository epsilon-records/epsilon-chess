# Formatting and static analysis

Run every local check in CI mode from the repository root with one command:

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm run check
```

`npm run check` runs `scripts/check.mjs`, which also runs the same checks in the
`Lint and static analysis` GitHub Actions workflow on Linux. Formatting was applied in
[#301](https://github.com/epsilon-records/epsilon-chess/pull/301); `.git-blame-ignore-revs`
lists that squash commit so blame skips the bulk reformat.

## Checks

| Area | Command and configuration |
| - | - |
| Rust formatting | `cargo fmt --manifest-path <manifest> -- --check` for each independent crate |
| Rust lint | `cargo clippy --all-targets --locked -- -D warnings` for each crate |
| Rust dependencies | `cargo deny --config deny.toml check` for each crate |
| Swift formatting | `swift-format lint --strict --configuration .swift-format` on every Swift file (or the equivalent `swift format lint` subcommand when the standalone binary is not on `PATH`) |
| Swift lint | `swiftlint lint --config .swiftlint.yml` |
| JavaScript, TypeScript, JSON, YAML, HTML, CSS format | `prettier --check .` with `.prettierrc.json` and `.prettierignore` |
| JavaScript and TypeScript lint | `eslint .` with `.js`/`.ts` recommended rules plus type-aware promise, template, assertion and `await` rules in `eslint.config.js`; the type-aware rules cover production code in `netlify/lib`, `netlify/functions`, `scripts`, `public`, `board` and `sdk/typescript/src` |
| TypeScript types | `tsc -p sdk/typescript/tsconfig.build.json` and `tsc -p sdk/typescript/tsconfig.json --noEmit` |
| CSS lint | `stylelint "public/**/*.css"` with `.stylelintrc.json` |
| Python lint and format | `ruff check .` and `ruff format --check .` with `ruff.toml` (`E4`, `E7`, `E9`, `F`, `I`, `B`) |
| Shell lint and format | `shellcheck` and `shfmt -l` over every `.sh` file, with `.editorconfig` |
| Workflow lint | `actionlint` over `.github/workflows/` |
| C/C++ format and analysis | `clang-format --dry-run --Werror` and `clang-tidy` with `.clang-format`/`.clang-tidy` on C/C++ sources outside vendored code |

The Linux workflow pins its tool versions (`cargo-deny` 0.22.3, `ruff`, `clang-format`,
`clang-tidy`, `shfmt`, `actionlint` and SwiftLint 0.65.1) and uses the Swift toolchain
already installed on the `ubuntu-24.04` runner. JavaScript tool versions are pinned in `package.json` and
`package-lock.json`.

## Narrow exceptions

- `scripts/check.mjs` skips `scripts/kb-kn.c` for `clang-tidy` because it includes the external
  Fathom `tbprobe.c`, which is not vendored. `clang-format` still checks that file.
- `eslint.config.js` applies type-aware rules to production JavaScript/TypeScript; test files
  still run the recommended JavaScript and TypeScript rules.
- `.stylelintrc.json` leaves whitespace/empty-line rules to Prettier and disables only
  `no-descending-specificity` for the two stylesheets, where the flagged selectors belong to
  independent components rather than one cascade.
- `.swiftlint.yml` selects correctness rules that do not duplicate `swift-format`.
  `EngineMatchTests.swift` used to block `swift-format` 6.4.4 at a tuple-assignment closure; the
  tuple assignment was rewritten as explicit property assignments, so it is formatted and checked
  like every other Swift file.
- `scripts/check.mjs` ignores only actionlint's `concurrency.queue` schema error while retaining
  that valid GitHub Actions key in the scheduled and publication workflows; actionlint 1.7.12
  predates the key.
- `deny.toml` allows wildcard requirements only for local path dependencies (`allow-wildcard-paths`)
  and explicitly allows the permissive licenses already in the Rust SDK dependency graph.
