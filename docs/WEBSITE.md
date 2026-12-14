# Epsilon Chess website

The public website lives in `public/` and deploys as a static site from the repository root. No framework or build step is required.

## Local preview

```sh
python3 -m http.server 4173 --directory public
```

Open http://127.0.0.1:4173.

## Validate

```sh
node scripts/check-site.mjs
```

## Netlify setup

Connect `epsilon-records/epsilon-chess` to Netlify and deploy `main`. Leave the base directory blank, set the publish directory to `public`, and leave the build command empty. The root `netlify.toml` configures publishing, security headers, cache policy and the `www` to apex redirect. Add `epsilonchess.org` and `www.epsilonchess.org` as custom domains in Netlify, then apply the DNS records Netlify provides at the registrar and enable HTTPS. The apex `epsilonchess.org` is the canonical domain; `www.epsilonchess.org` redirects to it. Pull requests can use Netlify Deploy Previews.

The site intentionally has no third-party analytics or tracking scripts. Update the privacy page and Content Security Policy together if that changes.
