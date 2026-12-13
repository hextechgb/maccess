# Deskport website

Plain static site: `index.html`, `styles.css`, `img/`. No build step, no JavaScript, no web fonts, no analytics.

## Deploy on Vercel (same repo as the apps)

1. Vercel → Add New → Project → import `mickeycap/deskport`.
2. **Root Directory:** `site`. **Framework Preset:** Other. Leave Build and Output settings empty.
3. Deploy. In Project Settings → Git, keep "Skip deployments when there are no changes to the root directory" on, so app-only commits don't redeploy the site.

Production deploys follow the Production Branch (default `main`). Other branches get preview URLs.

## Download links

`/download/mac` and `/download/windows` are redirects in `vercel.json`. They point at the latest release of a **public**
`mickeycap/deskport-releases` repo (GitHub release assets on a private repo aren't downloadable by visitors). To change
where downloads come from, edit those two lines only.

Release files: `Deskport-Mac.dmg` (from `scripts/package-mac.sh`) and `Deskport-Windows-x64.zip` (from `windows/package.sh`).

## Images

`img/*.webp` are rendered from the mockups in `docs/preview` (not real screenshots yet). Replace them with real
screenshots once the apps run.

## Preview locally

```bash
cd site && python3 -m http.server 4173
```
