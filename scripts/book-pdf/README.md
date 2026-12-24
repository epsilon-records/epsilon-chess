# Chess Made Simple PDF edition

`build.mjs` prints the public PDF edition from `public/book/html.bin`, the same
self-contained whimsical file the reader tab decrypts, so the PDF and the HTML
edition cannot drift. `print.css` carries the design into print: cream paper,
chapter hues, openers with original artwork, the seven-question callouts,
step-through diagrams with a static move list, the extra boards and the
promotion finale. `verify.py` compares the result with the approved manuscript.

The manuscript, the decrypted HTML and the unencrypted PDF are never committed.
Only the sealed `public/book/pdf.bin` is. The delivery key stays in
`~/.local/state/epsilon-book/Kit-delivery.txt` (or `BOOK_DELIVERY_KEY_FILE`).

## Build

Playwright is deliberately not a repository dependency; there is no need to run
this on every pull request.

    export PLAYWRIGHT_CORE=~/.local/share/pnpm/store/v11/links/@/playwright-core/1.66.0/*/node_modules/playwright-core
    export CHROMIUM=~/.cache/ms-playwright/chromium_headless_shell-1260/chrome-headless-shell-linux64/chrome-headless-shell
    node scripts/book-pdf/build.mjs --plain /private/tmp/chess-made-simple.pdf

Without the environment variables the script finds the package in the local
pnpm store and the browser in the ms-playwright cache. `--plain` keeps an
unencrypted copy outside the repository for proofreading; omit it for the
ordinary seal-only build. Defaults write `public/book/pdf.bin`; `--html-bin`
and `--out` override the paths.

## Verify

    python3 scripts/book-pdf/verify.py

The script decrypts `public/book/html.bin` and `public/book/pdf.bin`, then
checks 15 chapters in the manuscript order, every paragraph, and every square
of all 13 positions against `~/.local/state/agent/chess-made-simple-fresh/Chess
Made Simple.html`, and confirms every manuscript passage still survives in the
printed PDF text.

`--manuscript`, `--key-file`, `--html`, `--pdf`, `--html-bin` and `--pdf-bin`
override the default locations for an isolated check.
