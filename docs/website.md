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
menu-bar.png      hero shot: the dropdown
handoff.png       Continuity Mode shot
subscriptions.png Subscriptions dashboard shot
_headers          security headers for Cloudflare Pages
```

The page itself lives in `website/`. This file is deliberately *not* in that
directory — everything there is served publicly, so maintainer notes would be
too.

## Preview locally

```bash
cd website && python3 -m http.server 8787
```

## Deploying

A static-assets Worker on Cloudflare, configured by `wrangler.jsonc` at the
repository root. There is no Worker script and no build step — `assets` serves
the directory directly.

```bash
npx wrangler deploy
```

Live at <https://quotabar.biswajitbastia2.workers.dev> and, once the custom
domain is attached, <https://quotabar.app>.

`.app` is on the HSTS preload list, so HTTPS is not optional — Cloudflare issues
the certificate automatically, and `_headers` sets HSTS with `preload`.

## Content that must stay true

The page makes verifiable claims. If any of these change in the app, change them
here too:

- provider usage traffic goes to Anthropic for Claude and OpenDesign Cloud via Vela
- the token is never stored, logged or exported
- diagnostics are redacted by inclusion
- the app is signed and notarised

`docs/trust.md` in the repository root is the long version and the source of
truth for all of them.
