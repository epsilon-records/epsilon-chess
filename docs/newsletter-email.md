# Epsilon Chess newsletter

The public Epsilon Chess newsletter signup is **off by default**. While `CHESS_NEWSLETTER_MODE` is unset or not a recognised active mode, the homepage, book signup, privacy page and existing Kit form 10360724 stay as they are. The code follows the consent-first pattern used by [epsilon-chess#285](https://github.com/epsilon-records/epsilon-chess/pull/285) and the other three branded newsletter audiences, without changing the book flow or its `BOOK_*` variables.

1. A visitor submits an address to `/api/v1/newsletter-signup` (legacy `/api/newsletter-signup` remains a compatible alias). Resend sends one branded confirmation email with a 12-hour link. Nothing is written to Kit.
2. The link opens `/newsletter/confirm/#<token>`; opening it changes nothing. Only a deliberate same-origin POST from the button records consent.
3. After consent, the address is created in Kit only if it is absent, the dedicated newsletter tag is added, and one branded welcome email is sent. Existing form 10360724 members or tagged subscribers get no duplicate mail.
4. Cancelled, bounced, complained, inactive and unknown Kit records are suppressed and never reactivated. Existing active subscribers on another Kit list may join and keep their other tags.
5. Both emails carry a stop link to `/newsletter/unsubscribe/#<token>` (and a one-click `List-Unsubscribe` header). A stop blocks future signups for that address, removes the dedicated tag or unsubscribes a subscriber created by this flow, and retries if Kit is unavailable. Other Kit lists are kept; if a stopped subscriber is also on form 10360724, `newsletter_stop_review` is logged for the owner to reconcile in Kit.

The pending address is encrypted in Netlify Blobs (AES-256-GCM with keys derived from `CHESS_NEWSLETTER_SIGNUP_SECRET`). Logs contain event names only, never addresses, links, tokens or keys. Pending confirmations expire after 12 hours; confirmed work expires after 24 hours. The rolling one-hour window allows 100 requests total, 10 per client IP and 3 per address, with at least 10 minutes between attempts. Resend idempotency keys are `chess-newsletter/<job id>/confirm` and `chess-newsletter/<job id>/welcome`, so retries and lost replies cannot create a second email. Keep Resend open and click tracking off for `madebyepsilon.com`; the confirmation token is in the fragment.

The sender is fixed in `netlify/lib/newsletter-email.mjs` as `Epsilon Chess <chess@madebyepsilon.com>`, on the verified `madebyepsilon.com` domain. See [changing the sender](book-email.md#changing-the-sender) for what happens to retries and links already sent. `CHESS_NEWSLETTER_REPLY_TO` sets the reply address and defaults to the existing documented mailbox `nate@epsilonchess.org`. Edit the confirmation and welcome copy in `netlify/i18n/` ([website languages](i18n.md#emails)); the copy and the mode-dependent privacy wording in `public/privacy/index.html` are **flagged for owner approval** before public activation.

## Modes, scopes and environment variables

Set these on the `epsilonchess.org` Netlify site in the **Production** context, **Functions** scope only. No Builds-scope variable is needed because the static pages ask `/api/v1/newsletter-status` when they load (the legacy `/api/newsletter-status` route remains an alias); previews and unpublished production deploys always return `{ "open": false }` and refuse requests. Never commit values, print them in logs or paste them into tickets.

| Name | Secret | Value / purpose |
| - | - | - |
| `CHESS_NEWSLETTER_MODE` | no | Unset/`off` (default) keeps the site unchanged and pauses queued mail/enrolment; stop links still work. `controlled` accepts only `CHESS_NEWSLETTER_TEST_ADDRESS` while the public site stays unchanged. `public` reveals the signup and accepts everyone. `drain` hides the form, refuses new signups and finishes outstanding confirmations/welcome. |
| `CHESS_NEWSLETTER_SIGNUP_SECRET` | yes | 32 independent random bytes as unpadded base64url (43 characters). Protects tokens, encrypted pending addresses and rate-limit hashes. Keep it stable while jobs or delivered links exist. |
| `CHESS_NEWSLETTER_TAG_ID` | no | Numeric ID of the new dedicated Epsilon Chess newsletter Kit tag, with no automation, sequence or broadcast attached. |
| `CHESS_NEWSLETTER_KIT_API_KEY` | yes | Kit V4 key with subscriber read/create, tag read/add/remove, form 10360724 read and subscriber unsubscribe access. |
| `CHESS_NEWSLETTER_RESEND_API_KEY` | yes | Resend sending key that can send from `madebyepsilon.com`. Separate from any book key. |
| `CHESS_NEWSLETTER_REPLY_TO` | no | Optional valid reply-to mailbox. Defaults to `nate@epsilonchess.org`. An invalid value fails closed. |
| `CHESS_NEWSLETTER_TEST_ADDRESS` | no | Required for `controlled` mode only. One lowercase approved test inbox. |

`NEWSLETTER_KIT_API_KEY` and `NEWSLETTER_RESEND_API_KEY`, without the `CHESS_` prefix, belong to the book despite their names. See [which settings belong to the book](book-email.md#which-settings-belong-to-the-book). The book variables (`BOOK_*`, `NEWSLETTER_KIT_API_KEY`, `NEWSLETTER_RESEND_API_KEY`, `BOOK_SIGNUP_SECRET`, `BOOK_DELIVERY_MODE`, `BOOK_POLL_START`, `BOOK_DELIVERY_URL`) are not read by this newsletter code and must be left unchanged. The newsletter uses Netlify Blobs store `chess-newsletter` with strong consistency, separate from the book `book-delivery` store.

## Exact provider operations

Kit V4 base `https://api.kit.com/v4`, header `X-Kit-Api-Key: $CHESS_NEWSLETTER_KIT_API_KEY`, no redirects. Form 10360724 is **read-only** here: adding through the form API would make Kit send its own confirmation and can trigger the legacy book poller. The dedicated tag is the newsletter audience marker.

| Operation | Purpose |
| - | - |
| `GET /subscribers?status=all&email_address=…` | Look up the address in every state before confirmation and again after consent. |
| `GET /subscribers/{id}` | Re-check a subscriber during a stop if needed. |
| `GET /subscribers/{id}/tags?per_page=1000` | Detect an existing dedicated-tag subscriber. Paginated up to four extra pages. |
| `GET /forms/10360724/subscribers?status=all&per_page=1000&created_after=…&created_before=…` | Detect an existing member of form 10360724 around the subscriber's creation date. Never writes to the form. |
| `POST /subscribers` with `{email_address, state:"active"}` | Create a missing subscriber only after explicit confirmation. |
| `POST /tags/{CHESS_NEWSLETTER_TAG_ID}/subscribers/{id}` | Add the dedicated newsletter tag after confirmation. |
| `DELETE /tags/{CHESS_NEWSLETTER_TAG_ID}/subscribers/{id}` | Stop an existing subscriber while keeping other Kit lists. |
| `POST /subscribers/{id}/unsubscribe` | Stop a subscriber created by this flow. |

Resend uses `POST https://api.resend.com/emails` with `from`, `reply_to`, `to`, `subject`, `html`, `text`, `headers` and an `Idempotency-Key`. No open pixel, click wrapper or analytics field is sent.

The five-minute `newsletter-retries` scheduled function runs only on the published production deploy. It retries outstanding confirmation/welcome work with backoff, retries pending Kit stops in every mode, and clears expired jobs. Log event names: `newsletter_confirmation_accepted`, `newsletter_confirmation_rejected`, `newsletter_confirmation_expired_unsent`, `newsletter_welcome_accepted`, `newsletter_welcome_rejected`, `newsletter_welcome_expired`, `newsletter_retry_queued`, `newsletter_suppressed`, `newsletter_inactive_review`, `newsletter_signup_existing`, `newsletter_stopped`, `newsletter_stop_review`, `newsletter_stop_retry`, `newsletter_not_allowed`, `newsletter_unavailable`, `newsletter_retry_unavailable`.

## Offline verification

From the repository root:

```sh
node scripts/check-site.mjs
cd netlify && npm ci --ignore-scripts --no-audit --no-fund && npm test
```

The mocked-provider tests in `netlify/test/newsletter.test.mjs` cover off-by-default and incomplete configuration, preview/unpublished isolation, one confirmation/one welcome, deliberate same-origin confirmation, GET/HEAD/OPTIONS no-ops, duplicate/concurrent/replay signups, confirmation replay, expiry, pending index, existing form/tag subscribers, suppression before and after consent, rate limits, retries with identical idempotency keys, lost provider replies, opt-out blocking/tag removal/unsubscribe, one-click stop, drain/off, and controlled single-inbox mode. No live Kit, Resend or Netlify calls are made and no real email is sent.

## Cutover (each step needs owner approval)

1. Approve the confirmation and welcome copy in `netlify/i18n/` for each language, the form/status copy in the `public/` pages, and the hidden mode-dependent privacy paragraph in `public/privacy/index.html`.
2. In Kit, create the dedicated tag and confirm no automation, sequence, incentive or broadcast starts from it, from new subscribers, or from form 10360724. Reserve the numeric tag ID. Confirm the Kit key has the operations above; reading form members alone is not enough.
3. In Resend, confirm `madebyepsilon.com` is verified, open/click tracking is off, and the key can send from that domain.
4. Deploy the code with `CHESS_NEWSLETTER_MODE` unset and the other newsletter variables unset. Verify the homepage, book signup, privacy page and `/api/v1/book-signup` behave exactly as before; `/api/v1/newsletter-status` returns `{"open":false}`.
5. Add the Production Functions variables `CHESS_NEWSLETTER_SIGNUP_SECRET`, `CHESS_NEWSLETTER_TAG_ID`, `CHESS_NEWSLETTER_KIT_API_KEY`, `CHESS_NEWSLETTER_RESEND_API_KEY` and optionally `CHESS_NEWSLETTER_REPLY_TO`. Leave `CHESS_NEWSLETTER_MODE` unset. Redeploy.
6. **Controlled rehearsal:** set `CHESS_NEWSLETTER_MODE=controlled` and `CHESS_NEWSLETTER_TEST_ADDRESS` to one spare approved inbox, then redeploy. The public site stays unchanged. From the browser console on `https://epsilonchess.org` (same origin), submit that address:

   ```js
   await fetch('/api/v1/newsletter-signup', {
     method: 'POST',
     headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
     body: new URLSearchParams({ email_address: 'SPARE ADDRESS' })
   })
   ```

   Only that address receives a confirmation, and only that address can complete confirmation. Check the confirmation email, open the link (nothing changes), press Confirm, verify one dedicated tag in Kit and one welcome email, then press Unsubscribe and verify the tag is removed and the address is blocked through this flow.
7. Add the dedicated tag to the Kit newsletter audience next to form 10360724, so subscribers tagged by this flow receive the newsletter without sending the newsletter to every subscriber in the shared Kit account. **Leave Kit's own confirmation on for form 10360724 and do not change the book redirects.**
8. Set `CHESS_NEWSLETTER_MODE=public`, remove `CHESS_NEWSLETTER_TEST_ADDRESS`, redeploy and verify `/api/v1/newsletter-status` returns `{"open":true}` and the homepage reveals the newsletter form. Send one fresh consenting test only after approval. Never switch off Kit's own confirmation as part of this work.

Kit lists can lag by up to five minutes; someone who joined the legacy form immediately before cutover and signs up again could receive one email from each path.

## Rollback and retirement

- **Pause new signups but finish outstanding work:** set `CHESS_NEWSLETTER_MODE=drain` and redeploy. The form hides, `/api/v1/newsletter-signup` refuses new addresses, queued confirmations/welcome finish, and stop links keep working (legacy unversioned routes remain aliases).
- **Restore the default-off site and pause mail:** unset `CHESS_NEWSLETTER_MODE` (or set `off`) and redeploy. The site looks and behaves as before, queued mail/enrolment pauses, expiry clocks continue, and stop links/retries continue. Restore `public` with the same secret, tag, store and keys to resume outstanding work.
- **Retire the path:** keep the newsletter functions, variables, `chess-newsletter` store, stop route and secret for at least 36 hours after the last branded request and until no `signup/`, `stop/` or `pending/` records remain. Delivered emails may contain unsubscribe links, so keep the stop route and secret until those links no longer need to work. Never delete the ledger to replay stale work, and never switch off or reset anything for the book flow or Kit's own confirmation.
- **After an ambiguous provider error:** check Resend and Kit for prior acceptance before any manual action. A Resend `409 invalid_idempotent_request` is treated as already accepted for the same key; a permanent `400`/`422` rejection is logged and not retried indefinitely.
