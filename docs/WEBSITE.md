# Epsilon Chess website

The public website lives in `public/` and deploys as static files. `netlify/` holds serverless functions for a service that [emails the free book](book-email.md) and an off-by-default branded [newsletter](newsletter-email.md) signup on Kit form 10360724. No framework or build step is required.

## Local preview

```sh
python3 -m http.server 4173 --directory public
```

Open http://127.0.0.1:4173.

## Validate

```sh
node scripts/check-site.mjs
npm ci --prefix netlify && npm test --prefix netlify
```

## Netlify setup

Connect `epsilon-records/epsilon-chess` to Netlify and deploy `main`. Leave the base directory, publish directory and build command empty. The root `netlify.toml` configures them, the function, security headers, cache policy and the `www` to apex redirect. Add `epsilonchess.org` and `www.epsilonchess.org` as custom domains in Netlify, then apply the DNS records Netlify provides at the registrar and enable HTTPS. The apex `epsilonchess.org` is the canonical domain; `www.epsilonchess.org` redirects to it. Pull requests can use Netlify Deploy Previews.

The site intentionally has no third-party analytics or tracking scripts. Update the privacy page and Content Security Policy together if that changes.
