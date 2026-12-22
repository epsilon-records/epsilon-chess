# Free book email

`POST https://epsilonchess.org/api/kit-webhook` receives signed Kit events and sends “Your free copy of Chess Made Simple” through Resend. The function is `netlify/functions/kit-webhook.mjs`. Edit the email copy in `netlify/lib/book-email.mjs`.

## Netlify environment variables

Set all three for the Production context with the Functions scope, and mark them secret. The function returns 503 and sends nothing until they are all valid. Redeploy after a change.

| Name | Value |
| - | - |
| `KIT_WEBHOOK_SECRET` | The endpoint’s whole signing secret, including `whsec_`. Kit shows it once. |
| `RESEND_API_KEY` | A key with sending access, limited to `mail.epsilonchess.org`. |
| `BOOK_DELIVERY_URL` | The complete private link, `https://epsilonchess.org/book/#…`. See [book delivery](book-delivery.md). |

## Register the Kit webhook

Create a webhook endpoint at app.kit.com/webhooks, or with `POST /v4/webhook_endpoints`. Subscribe it to **both** events:

- `subscriber.activated`
- `subscriber.subscribed_to_form`

Do not use the legacy `subscriber.subscriber_activate` webhook. Kit does not sign or retry legacy webhooks, so the function rejects them with 401. [Kit’s documentation](https://developers.kit.com/webhooks/errors) says webhook endpoints need a plan with API access and return 401 on a free plan.

Both events are needed because every form in the Kit account triggers `subscriber.activated`, and that event does not name the form. The function sends the book only to readers who joined form 10360724 and are confirmed. The events can arrive in either order. A reader who joined the form before the webhook existed is not recognised unless they submit it again.

## One email per reader

Netlify Blobs store `book-delivery` holds `joined/<id>`, `activated/<id>` and `delivery/<id>` for each Kit subscriber id. It never holds addresses. An atomic claim on `delivery/<id>` stops parallel sends. A Resend idempotency key covers a crash between sending and recording, for 24 hours. Deploy previews use their own store.

Kit does not document a way to replay an event. If a reader loses the email or a send fails for good, look up the subscriber id in Kit and check Resend for acceptance before sending anything manually.

## Failures

The function tries Resend up to three times within Kit’s 10-second limit. If that fails it returns 503, and Kit retries 7 more times over about 41 hours. Search the function log for these events. Each one includes `subscriberId`.

| Event | Meaning |
| - | - |
| `book_email_sent` | Resend accepted the email. |
| `book_email_retrying` | A temporary failure. Trying again in the same request. |
| `book_email_failed_will_retry` | This request gave up and Kit will retry. If `reason` is `blocked`, fix the Resend key, domain or quota. |
| `book_email_failed_permanently` | Resend refused the message or the address is invalid. Nobody will retry it. |
| `book_email_duplicate` | Resend had already accepted this reader’s email with different content. |
| `book_email_needs_review` | Automatic sends stopped to avoid duplicates after the 24-hour idempotency window. |

If Kit marks a delivery permanently failed or the function logs `book_email_needs_review`, check Resend and the function logs first. Resend may have accepted the email before the function failed to record it. Send manually only after confirming the original was never accepted. Logs never contain email addresses, keys or the private link.

`Epsilon Chess <chess@mail.epsilonchess.org>` cannot receive mail. The `Reply-To` header directs replies to `nate@epsilonchess.org`.
