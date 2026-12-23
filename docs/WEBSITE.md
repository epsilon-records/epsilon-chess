# Epsilon Chess website

## API route versioning

Site form endpoints use canonical `/api/v1/` paths: `/api/v1/newsletter-signup`, `/api/v1/newsletter-confirm`, `/api/v1/newsletter-status`, `/api/v1/newsletter-stop`, `/api/v1/book-signup`, `/api/v1/book-confirm` and `/api/v1/me/preferences`. Every unversioned `/api/` path remains a compatible alias for existing clients and links in already-sent email. `/api/kit-webhook` is a provider webhook configured as-is and stays unversioned. See [endpoint versioning](endpoint-versioning.md).

The public website lives in `public/` and deploys as static files. `netlify/` holds serverless functions for a service that [emails the free book](book-email.md) and an off-by-default branded [newsletter](newsletter-email.md) signup on Kit form 10360724. No framework or build step is required. Dutch and German pages are generated from the English pages and committed; see [website languages](i18n.md).

## Local preview

```sh
python3 -m http.server 4173 --directory public
```

Open http://127.0.0.1:4173.

## Validate

```sh
node scripts/check-site.mjs
npm ci --prefix netlify && npm test --prefix netlify
npm ci && npm run check
```

`npm run check` runs all formatting, lint, type and dependency checks described in
[linting](linting.md).

`scripts/check-site.mjs` also runs `scripts/check-seo.mjs`, which validates unique titles and descriptions, self-referencing canonicals, Open Graph and Twitter card metadata, JSON-LD parsing and CSP hashes, heading order, skip links, image dimensions and lazy-loading, `robots.txt`, the XML sitemap, web manifest and icons, `llms.txt` / `llms-full.txt`, `humans.txt`, early token capture on emailed-link pages, and the Netlify security and cache headers.

## Search, AI and sharing metadata

The apex `https://epsilonchess.org` is canonical on every public page. Open Graph and Twitter images use absolute URLs under `https://epsilonchess.org/images/`. Homepages list reciprocal `hreflang` alternates for `en`, `nl`, `de` and `x-default`, in the page and in the sitemap. Inline JSON-LD on the homepage and privacy page in each language is covered by hashes in the Content Security Policy; update the CSP hash in `netlify.toml` if that structured data changes.

`public/robots.txt` allows public search and AI crawlers to index and cite the site, points to `https://epsilonchess.org/sitemap.xml`, and keeps API routes out of crawls. Crawlers follow only their own group, so every named group repeats `Disallow: /api/`. Private book and newsletter confirmation, unsubscribe, gated and 404 pages are marked `noindex` and excluded from the sitemap. `public/llms.txt` and `public/llms-full.txt` give concise and detailed machine-readable guides to the site, downloads, documentation, license and attribution. `public/humans.txt` credits the team and site; every page links to it with `rel="author"`. Update its date when the site changes.

The branded `public/404.html` is served by Netlify automatically for missing paths, with `noindex`; no catch-all redirect is needed. Netlify also redirects all `www` and legacy `.com` hosts to the apex domain. DNS changes stay outside this repository.

## Netlify setup

Connect `epsilon-records/epsilon-chess` to Netlify and deploy `main`. Leave the base directory, publish directory and build command empty. The root `netlify.toml` configures them, the function, security headers, cache policy and the `www` to apex redirect. Add `epsilonchess.org` and `www.epsilonchess.org` as custom domains in Netlify, then apply the DNS records Netlify provides at the registrar and enable HTTPS. The apex `epsilonchess.org` is the canonical domain; `www.epsilonchess.org` redirects to it. Pull requests can use Netlify Deploy Previews.

The site intentionally has no third-party analytics or tracking scripts. Update the privacy page and Content Security Policy together if that changes.
