# Free book email

## Chess signup

The homepage posts to `/api/v1/book-signup` (the legacy `/api/book-signup` route remains a compatible alias). The form on `https://chessmadesimple.org` posts to the same address. The signup accepts exactly these two origins; confirmation accepts only `https://epsilonchess.org`. A page that posts from the book site must send its `Origin`, so it cannot use a `no-referrer` or `same-origin` referrer policy. Only the published production deploy can send. Leave `BOOK_DELIVERY_MODE=poll` and the existing `BOOK_POLL_START` unchanged. Provision `BOOK_SIGNUP_SECRET` as 32 random bytes encoded in unpadded base64url, marked secret in Netlify Production Functions only. Keep the same secret while requests are pending. It protects addresses and links separately from the Resend and Kit credentials. Never include a key, email, confirmation link or private book URL in logs or tickets.

The existing Kit V4 key needs [subscriber lookup](https://developers.kit.com/api-reference/subscribers/list-subscribers) and [subscriber creation](https://developers.kit.com/api-reference/subscribers/create-a-subscriber). Reading form members alone does not establish those permissions. No new Kit form, automation or webhook is needed. The signup checks all states before mailing and again after confirmation. Cancelled, bounced, complained and unknown states stop processing. Missing subscribers are created active only after consent. Existing active subscribers are left unchanged. Kit cannot promote an existing inactive record via this API. A reader who explicitly confirms through Resend receives the requested book, with a `review/<id>` marker for the owner to reconcile in Kit. Never automatically reactivate or delete a subscriber.

Resend sends a 12-hour link to `/book/confirm/` with the proof in the fragment. The page clears it and requires a button click to POST to `/api/v1/book-confirm` (legacy `/api/book-confirm` stays an alias). Keep link tracking disabled for these transactional messages so the provider does not rewrite the private fragments. The first valid POST atomically records consent in the job. A successful subscriber lookup or creation adds a permanent `consent/<id>` record with the request and consent times and notice version. Both paths use the existing `delivery/<id>` and Resend idempotency key. A repeat signup cannot send the book again after success. Edit the words of both messages in `netlify/i18n/` and the layout in `netlify/lib/book-email.mjs`. See [website languages](i18n.md#emails).

The `book-delivery` store holds encrypted pending jobs under `signup/`. The five-minute `book-retries` function recovers expired leases, retries outages with backoff and removes completed and expired jobs. Confirmed work expires after 24 hours. Investigate `signup_retry_queued`, `signup_sync_expired`, `confirmation_expired_unsent`, `confirmation_rejected`, `signup_queue_unavailable` and `book_email_needs_review`. Check Kit permissions and Resend acceptance before intervening. The rolling one-hour window allows 500 total, 10 per IP and three per address, at least ten minutes apart. Repeated and suppressed requests get the same inbox redirect. Production logs use event names only, plus the names of missing settings.

### Signup limit alerts

When 400 signups (80%) and when all 500 are reached within an hour, `book-retries` emails `nate@epsilonchess.org` through the book's Resend key. It runs every five minutes, so an alert can arrive about five minutes late, but it never delays a signup. Each kind is sent at most once an hour. A failed alert is logged as `signup_alert_failed` and tried again on the next run for up to an hour. The message has fixed text and no reader data. The logs also show `signup_alert_warning` and `signup_alert_limit`.

500 an hour is a limit, not a tested capacity. These come first in a sudden burst:

- **Simultaneous signups.** Every signup updates one shared record and gives up after four lost attempts. Readers who lose see the “Too many requests” message although the limit is not reached, and no alert is sent for this.
- **Kit.** An API key allows [120 requests in 60 seconds](https://developers.kit.com/api-reference/rate-limits). A signup uses one and a confirmation one or two. Requests over that are queued and retried, so the email arrives late.
- **Resend.** The team limit is 10 requests a second, shared with every other sender on the account. Sends over it are retried, then queued.

### Verification and rollback

Run `node scripts/check-site.mjs` and `npm test --prefix netlify`. Use mocked provider calls for browser testing. Never create a test Kit subscriber or send real private links to test mailboxes. Provider acceptance and inbox placement require separate evidence. A public GET to the confirmation page must not change anything.

For an emergency stop, set `BOOK_DELIVERY_MODE=check` and republish. This pauses both email paths and retries, while expiry clocks continue. Restore `poll` with the original cutoff and secret to resume. To roll back just the signup UI, restore the previous homepage and original Kit copy while keeping the confirmation routes, retry function, privacy disclosure and ledger for outstanding requests. Allow at least 36 hours after the last request and check for unresolved jobs before removing the new handlers. Never reset the legacy cutoff or backfill.

## Legacy Kit confirmations

Keep the poller for pending signups to form 10360724. Netlify runs `book-poll` every five minutes on the published production deploy. There is no public polling URL. Previews and unpublished production deploys cannot run either delivery path. No Kit webhook or upgrade is required by the code. A key alone does not establish that the account can read this form.

1. After approval, publish with `BOOK_DELIVERY_MODE` unset. Keep all variables in Netlify Production, Functions scope only. Mark keys and the private URL secret. Redeploy after each configuration change.
2. For a read-only probe set only `NEWSLETTER_KIT_API_KEY` and `BOOK_DELIVERY_MODE=check`. After publishing, use **Run now** on the production scheduled function or wait five minutes. This mode requests one active form subscriber, logs only success or failure, and never opens Blobs or calls Resend. Require `book_poll_access_ok`. A 401 or 403 requires checking credentials, permissions and plan eligibility with Kit. Check the form ID for 404. For 429 or 5xx wait for the next run. Do not copy responses into logs or expand key access.
3. Only with explicit send approval, configure `NEWSLETTER_RESEND_API_KEY` and `BOOK_DELIVERY_URL` as below. Set `BOOK_POLL_START` to a **future** activation instant in UTC with milliseconds (`YYYY-MM-DDTHH:mm:ss.sssZ`) and `BOOK_DELIVERY_MODE=poll`. Publish before that instant. Verify with a new consenting signup after activation. To stop, unset the mode and republish. Keep the original start when resuming. Never delete the ledger. A changed start fails closed.
4. Monitor function errors and `book_email_needs_review`. A timeout or API error leaves unfinished work for a later run. A rejected cursor (400/422) restarts scanning. A permanent Resend rejection is retained. Before manual recovery check Resend for prior acceptance.

The [Kit V4 form endpoint](https://developers.kit.com/api-reference/forms/list-subscribers-for-a-form) filters active members of form 10360724. Kit filters by whole dates, so the function also compares each form membership’s `added_at` to the exact start. Earlier joins are excluded even if confirmed later. Each scan restarts from that fixed date after the last page to pick up late confirmations and retry failures. The strong Blobs checkpoint `poll/v1` stores only the start and opaque cursor. Each invocation processes up to 20 two-reader pages within a 20-second work budget. Large lists and outages can delay delivery beyond five minutes. Monitor scan duration as the list grows. See [Netlify schedules](https://docs.netlify.com/build/functions/scheduled-functions/).

## Which settings belong to the book

The names are easy to confuse. **`NEWSLETTER_…` keys belong to the book. `CHESS_NEWSLETTER_…` keys belong to the newsletter.** The book code never reads a `CHESS_NEWSLETTER_…` setting, and the newsletter code never reads the book settings.

| Used by | Kit key | Resend key | Other settings |
| - | - | - | - |
| Book | `NEWSLETTER_KIT_API_KEY` | `NEWSLETTER_RESEND_API_KEY` | `BOOK_DELIVERY_MODE`, `BOOK_DELIVERY_URL`, `BOOK_POLL_START`, `BOOK_SIGNUP_SECRET`, and `KIT_WEBHOOK_SECRET` in webhook mode only |
| [Newsletter](newsletter-email.md) | `CHESS_NEWSLETTER_KIT_API_KEY` | `CHESS_NEWSLETTER_RESEND_API_KEY` | every other `CHESS_NEWSLETTER_…` setting |

The old names `KIT_API_KEY` and `RESEND_API_KEY` are no longer read. If a setting is missing or malformed, the function log shows `signup_misconfigured`, `book_poll_misconfigured` or `book_delivery_misconfigured` with the names of the settings, never their values. While one is missing, the signup form answers 503.

## Delivery settings

Polling requires the Resend key and private link below. Only the optional webhook mode uses the signing secret.



| Name | Value |
| - | - |
| `NEWSLETTER_KIT_API_KEY` | The Kit V4 key for subscriber lookup, subscriber creation and reading form 10360724. |
| `KIT_WEBHOOK_SECRET` | The endpoint’s whole signing secret, including `whsec_`. Kit shows it once. |
| `NEWSLETTER_RESEND_API_KEY` | A key with sending access that can send from `madebyepsilon.com`. |
| `BOOK_DELIVERY_URL` | The complete private link, `https://epsilonchess.org/book/#…`. See [book delivery](book-delivery.md). |

## Optional signed webhook alternative (only with BOOK_DELIVERY_MODE=webhook)

Create a webhook endpoint at app.kit.com/webhooks, or with `POST /v4/webhook_endpoints`. Subscribe it to **both** events:

- `subscriber.activated`
- `subscriber.subscribed_to_form`

Do not use the legacy `subscriber.subscriber_activate` webhook. Kit does not sign or retry legacy webhooks, so the function rejects them with 401. [Kit’s documentation](https://developers.kit.com/webhooks/errors) says webhook endpoints need a plan with API access and return 401 on a free plan.

Both events are needed because every form in the Kit account triggers `subscriber.activated`, and that event does not name the form. The function sends the book only to readers who joined form 10360724 and are confirmed. The events can arrive in either order. A reader who joined the form before the webhook existed is not recognised unless they submit it again.

## One email per reader

Netlify Blobs store `book-delivery` holds `joined/<id>`, `activated/<id>` and `delivery/<id>` for each Kit subscriber id. These legacy records never hold addresses. An atomic claim on `delivery/<id>` stops parallel sends. A Resend idempotency key covers a crash between sending and recording, for 24 hours. Deploy previews are disabled.

Kit does not document a way to replay an event. If a reader loses the email or a send fails for good, look up the subscriber id in Kit and check Resend for acceptance before sending anything manually.

## Webhook retries and shared delivery logs

The function tries Resend up to three times within Kit’s 10-second limit. If that fails it returns 503, and Kit retries 7 more times over about 41 hours. Search the function log for these events. The production poller records only event names.

| Event | Meaning |
| - | - |
| `book_email_sent` | Resend accepted the email. |
| `book_email_retrying` | A temporary failure. Trying again in the same request. |
| `book_email_failed_will_retry` | The next scan or webhook retry can try again. If `reason` is `blocked`, fix the Resend key, domain or quota. |
| `book_email_failed_permanently` | Resend refused the message or the address is invalid. Nobody will retry it. |
| `book_email_duplicate` | Resend had already accepted this reader’s email with different content. |
| `book_email_needs_review` | Automatic sends stopped to avoid duplicates after the 24-hour idempotency window. |

If Kit marks a delivery permanently failed or the function logs `book_email_needs_review`, check Resend and the function logs first. Resend may have accepted the email before the function failed to record it. Send manually only after confirming the original was never accepted. Logs never contain email addresses, keys or the private link.

The sender is `Epsilon Chess <chess@madebyepsilon.com>`. The `Reply-To` header directs replies to `nate@epsilonchess.org`.

## Changing the sender

The Resend idempotency key does not include the sender, but Resend compares the whole message. If Resend accepted an email just before a release that changes the sender and the reply was lost, the retry gets `409 invalid_idempotent_request`. The code records it as sent (`book_email_duplicate`), so the reader gets one email, from the old sender. This needs the old and new keys to be in the same Resend account. Resend does not document whether a failed attempt also reserves its key. If it does, the retry would be recorded as sent although nothing arrived, so check Resend for each `book_email_duplicate` in the 24 hours after such a release. Confirmation emails treat a 409 the same way but log only `confirmation_accepted`; an affected reader can sign up again.

Make sure `NEWSLETTER_RESEND_API_KEY` can send from the new domain before releasing. A 401 or 403 from Resend is retried only until the request expires: 12 hours for a confirmation, 24 hours for the book. Links in emails already sent do not depend on the sender and keep working.
