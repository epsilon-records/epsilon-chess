# Website endpoint versioning

The Netlify Functions behind the site forms expose canonical versioned routes under `/api/v1/`:

| Canonical route | Method | Purpose |
| - | - | - |
| `/api/v1/newsletter-signup` | POST | Start newsletter confirmation |
| `/api/v1/newsletter-confirm` | POST | Confirm newsletter consent |
| `/api/v1/newsletter-status` | GET | Report whether newsletter signup is open |
| `/api/v1/newsletter-stop` | POST | Stop a newsletter subscription, including one-click unsubscribe |
| `/api/v1/book-signup` | POST | Request the free book email |
| `/api/v1/book-confirm` | POST | Confirm the free book request |
| `/api/v1/me/preferences` | GET, PUT | Same-origin proxy for account language preference |

The preference proxy calls the versioned EpsilonKit ID API at
`https://epsilonkit.id/api/v1/me/preferences`. EpsilonKit ID serves only `/api/v1/`
routes and returns `X-API-Version: 1`, so no unversioned `/api/` call leaves this site.

Our own unversioned `/api/newsletter-signup`, `/api/newsletter-confirm`,
`/api/newsletter-status`, `/api/newsletter-stop`, `/api/book-signup`,
`/api/book-confirm` and `/api/me/preferences` routes are permanent compatible aliases.
They call the same handlers with identical methods, status codes, redirects and email
behavior, so links in already-sent emails and existing clients keep working.

`/api/kit-webhook` is configured in Kit as a third-party webhook endpoint and is intentionally
unversioned. Client JavaScript, forms and newly sent email links use the canonical `/api/v1/`
paths. `public/robots.txt` excludes `/api/`, which covers both canonical and alias routes.

Canonical paths are wired in `netlify/functions/*.mjs` and matched in
`netlify/lib/newsletter.mjs` and `netlify/lib/signup.mjs`. A later breaking contract change
should introduce `/api/v2/` and keep `/api/v1/` alongside it; these form endpoints are
separate from the stateless local REST API described in [api.md](api.md).
