# Chess Made Simple delivery

The chess homepage uses [Resend confirmation and delivery](book-email.md). Keep the original Kit form 10360724 and its existing redirects intact for pending confirmations. Leave the Epsilon Records newsletter form 10170855 unchanged. Never publish the private reader link or include it on the signup or confirmation pages.

The private URL carries a 256-bit access key in the fragment. Preserve the fragment and disable link rewriting if it drops the fragment. Never commit the link, the key, or decrypted editions. Each asset is a 12-byte random nonce followed by AES-256-GCM ciphertext and tag, with the lowercase format extension as authenticated additional data. The reader uses browser Web Crypto over HTTPS and keeps the key in tab session storage. The reader makes no Kit API calls. Anyone with the link can share it or save an offline copy. This does not enforce per-user access or revoke access when someone unsubscribes.

## Test the delivery path

Use a fresh, consenting address. Open the Epsilon Chess confirmation link and verify that the page waits for a deliberate confirmation before sending the separate book email. Open the private link from the second email. Verify the reader unlocks, clears the key from the address bar and opens the complete HTML edition in a new tab via Read in browser and offers separate HTML, EPUB, PDF, MP3 and 15-track ZIP downloads. Compare each download with the private edition. Never log the confirmation URL or put it in a ticket.

Before switching redirects, check both /book/check-email/ and /book/ on the target deployment. Keep Kit’s redirects on https://epsilonchess.org. The production form-action policy excludes preview hosts. If production is unavailable, pause promotion until both routes are live. For isolated verification, open the pinned preview reader directly with the private fragment in a trusted browser without changing Kit’s redirects.

## Diagram checks

The HTML and EPUB use inline SVG with a square viewBox. Mark the containing EPUB chapters with the svg manifest property. Compare all 13 positions with the manuscript and inspect the diagram with the knight on f5. Check every cell at narrow and wide widths, including ranks without pieces. Keep the manuscript, decrypted downloads and delivery key outside the repository.
