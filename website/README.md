# quotabar.app

The landing page. Plain HTML and CSS — no framework, no build step, no
dependencies, and deliberately **no third-party requests of any kind**. The page
claims that about itself in the footer, so it has to stay true: no analytics, no
web fonts, no CDN.

```
index.html        the page
styles.css        the app's own palette and the 16-segment gauge
copy.js           one function: copy the install command
mark-64.png       wordmark and favicon
social-512.png    Open Graph image
_headers          security headers for Cloudflare Pages
```

## Preview locally

```bash
cd website && python3 -m http.server 8787
```

## Deploying

Hosted on **Cloudflare Pages**, where the domain is already registered — so DNS
and the certificate are handled without touching a nameserver.

1. Cloudflare dashboard → **Workers & Pages** → **Create** → **Pages** →
   **Connect to Git** → the `bbastia/quotabar` repository
2. Build settings:
   - Framework preset: **None**
   - Build command: *(leave empty)*
   - Build output directory: `website`
3. Deploy, then **Custom domains** → **Set up a custom domain** → `quotabar.app`
   and `www.quotabar.app`

Every push to `main` redeploys. Pull requests get their own preview URL.

`.app` is on the HSTS preload list, so HTTPS is not optional — Cloudflare issues
the certificate automatically, and `_headers` sets HSTS with `preload`.

## Content that must stay true

The page makes verifiable claims. If any of these change in the app, change them
here too:

- one outbound host (`api.anthropic.com`), and only for Claude
- the token is never stored, logged or exported
- diagnostics are redacted by inclusion
- the app is signed and notarised

`docs/trust.md` in the repository root is the long version and the source of
truth for all of them.
