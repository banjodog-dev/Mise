# Cobalt — self-hosted media fetcher for Mise import

[Cobalt](https://github.com/imputnet/cobalt) downloads the audio/video for an
Instagram Reel or TikTok URL. Mise's import backend calls it to get the **spoken
audio** of narrated recipes, which then goes to Whisper → Claude.

It runs on the **always-on Mac mini** on purpose: its outbound requests to
Instagram/TikTok originate from a **residential IP**, which those platforms
don't rate-limit the way they block Vercel's datacenter IPs.

```
iOS app ──▶ Vercel /api/import ──▶ Cobalt (Mac mini, residential IP) ──▶ TikTok/Instagram
                     │
                     └──▶ caption: TikTok oEmbed / Instagram via ScrapeCreators API
```

Cobalt returns **media only** — not the post caption. Captions come from TikTok
oEmbed and, for Instagram, the ScrapeCreators managed API (a direct scrape is
blocked from Vercel's datacenter IP — see `backend/lib/instagram.js`).

## Run it (on the Mac mini)

```bash
# one-time: install a container runtime
brew install orbstack          # or download Docker Desktop

mkdir -p ~/cobalt && cd ~/cobalt
# copy this folder's docker-compose.yml here, then:
docker compose up -d
docker compose logs -f         # watch startup
```

Test on the LAN (replace with a real Reel/TikTok URL):

```bash
curl -s -H 'Accept: application/json' -H 'Content-Type: application/json' \
  -d '{"url":"https://www.tiktok.com/@user/video/123","downloadMode":"audio"}' \
  http://localhost:9000/ | jq
```

A healthy response is `{"status":"tunnel"|"redirect", "url":"…", "filename":"…"}`.

## Public exposure (Phase 2)

Vercel must reach this box over the internet. Recommended: **Tailscale Funnel**
(stable HTTPS URL, no domain needed) or **Cloudflare Tunnel** (if you have a
domain on Cloudflare). Then set `API_URL` to that public URL and enable API-key
auth (`API_AUTH_REQUIRED=1` + `keys.json`). See docker-compose.yml comments.

## API key file (`keys.json`, Phase 2)

```json
{
  "<uuid-v4>": { "name": "mise-backend", "limit": "unlimited" }
}
```

Generate a key: `node -e "console.log(crypto.randomUUID())"`.
Clients authenticate with header `Authorization: Api-Key <uuid>`.

## Backend wiring (Phase 3)

Vercel env vars: `COBALT_API_URL` (the public URL) and `COBALT_API_KEY` (the
uuid). `backend/lib/cobalt.js` calls Cobalt with `downloadMode: audio` +
`alwaysProxy: true` so the audio streams back through the residential IP. If
Cobalt is unreachable, import falls back to the native scrapers.
