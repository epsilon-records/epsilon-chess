# Free book email

`POST https://epsilonchess.org/api/kit-webhook` receives signed Kit events and sends “Your free copy of Chess Made Simple” through Resend. The function is `netlify/functions/kit-webhook.mjs`. Edit the email copy in `netlify/lib/book-email.mjs`.

## Scheduled delivery (preferred)

Both delivery paths are off unless explicitly enabled. Netlify runs `book-poll` every five minutes on the published production deploy. There is no public polling URL. Previews and unpublished production deploys cannot run either delivery path. No Kit webhook or upgrade is required by the code. A key alone does not establish that the account can read this form.

1. After approval, publish with `BOOK_DELIVERY_MODE` unset. Keep all variables in Netlify Production, Functions scope only. Mark keys and the private URL secret. Redeploy after each configuration change.
2. For a read-only probe set only `KIT_API_KEY` and `BOOK_DELIVERY_MODE=check`. After publishing, use **Run now** on the production scheduled function or wait five minutes. This mode requests one active form subscriber, logs only success or failure, and never opens Blobs or calls Resend. Require `book_poll_access_ok`. A 401 or 403 requires checking credentials, permissions and plan eligibility with Kit. Check the form ID for 404. For 429 or 5xx wait for the next run. Do not copy responses into logs or expand key access.
3. Only with explicit send approval, configure `RESEND_API_KEY` and `BOOK_DELIVERY_URL` as below. Set `BOOK_POLL_START` to a **future** activation instant in UTC with milliseconds (`YYYY-MM-DDTHH:mm:ss.sssZ`) and `BOOK_DELIVERY_MODE=poll`. Publish before that instant. Verify with a new consenting signup after activation. To stop, unset the mode and republish. Keep the original start when resuming. Never delete the ledger. A changed start fails closed.
4. Monitor function errors and `book_email_needs_review`. A timeout or API error leaves unfinished work for a later run. A rejected cursor (400/422) restarts scanning. A permanent Resend rejection is retained. Before manual recovery check Resend for prior acceptance.

The [Kit V4 form endpoint](https://developers.kit.com/api-reference/forms/list-subscribers-for-a-form) filters active members of form 10360724. Kit filters by whole dates, so the function also compares each form membership’s `added_at` to the exact start. Earlier joins are excluded even if confirmed later. Each scan restarts from that fixed date after the last page to pick up late confirmations and retry failures. The strong Blobs checkpoint `poll/v1` stores only the start and opaque cursor. Each invocation processes up to 20 two-reader pages within a 20-second work budget. Large lists and outages can delay delivery beyond five minutes. Monitor scan duration as the list grows. See [Netlify schedules](https://docs.netlify.com/build/functions/scheduled-functions/).

## Delivery settings

Polling requires the Resend key and private link below. Only the optional webhook mode uses the signing secret.



| Name | Value |
| - | - |
| `KIT_WEBHOOK_SECRET` | The endpoint’s whole signing secret, including `whsec_`. Kit shows it once. |
| `RESEND_API_KEY` | A key with sending access, limited to `mail.epsilonchess.org`. |
| `BOOK_DELIVERY_URL` | The complete private link, `https://epsilonchess.org/book/#…`. See [book delivery](book-delivery.md). |

## Optional signed webhook alternative (only with BOOK_DELIVERY_MODE=webhook)

Create a webhook endpoint at app.kit.com/webhooks, or with `POST /v4/webhook_endpoints`. Subscribe it to **both** events:

- `subscriber.activated`
- `subscriber.subscribed_to_form`

Do not use the legacy `subscriber.subscriber_activate` webhook. Kit does not sign or retry legacy webhooks, so the function rejects them with 401. [Kit’s documentation](https://developers.kit.com/webhooks/errors) says webhook endpoints need a plan with API access and return 401 on a free plan.

Both events are needed because every form in the Kit account triggers `subscriber.activated`, and that event does not name the form. The function sends the book only to readers who joined form 10360724 and are confirmed. The events can arrive in either order. A reader who joined the form before the webhook existed is not recognised unless they submit it again.

## One email per reader

Netlify Blobs store `book-delivery` holds `joined/<id>`, `activated/<id>` and `delivery/<id>` for each Kit subscriber id. It never holds addresses. An atomic claim on `delivery/<id>` stops parallel sends. A Resend idempotency key covers a crash between sending and recording, for 24 hours. Deploy previews are disabled.

Kit does not document a way to replay an event. If a reader loses the email or a send fails for good, look up the subscriber id in Kit and check Resend for acceptance before sending anything manually.

## Webhook retries and shared delivery logs

The function tries Resend up to three times within Kit’s 10-second limit. If that fails it returns 503, and Kit retries 7 more times over about 41 hours. Search the function log for these events. Each one includes `subscriberId`.

| Event | Meaning |
| - | - |
| `book_email_sent` | Resend accepted the email. |
| `book_email_retrying` | A temporary failure. Trying again in the same request. |
| `book_email_failed_will_retry` | The next scan or webhook retry can try again. If `reason` is `blocked`, fix the Resend key, domain or quota. |
| `book_email_failed_permanently` | Resend refused the message or the address is invalid. Nobody will retry it. |
| `book_email_duplicate` | Resend had already accepted this reader’s email with different content. |
| `book_email_needs_review` | Automatic sends stopped to avoid duplicates after the 24-hour idempotency window. |

If Kit marks a delivery permanently failed or the function logs `book_email_needs_review`, check Resend and the function logs first. Resend may have accepted the email before the function failed to record it. Send manually only after confirming the original was never accepted. Logs never contain email addresses, keys or the private link.

`Epsilon Chess <chess@mail.epsilonchess.org>` cannot receive mail. The `Reply-To` header directs replies to `nate@epsilonchess.org`.
