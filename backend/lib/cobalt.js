/**
 * cobalt.js — fetch a post's video via a self-hosted Cobalt instance.
 *
 * Cobalt runs on a residential IP (the home Mac mini), so it can pull Reel /
 * TikTok media that Instagram/TikTok block when the request comes from Vercel's
 * datacenter IPs. We hand the resulting publicly-fetchable URL to Whisper,
 * which transcribes the audio track of the video directly.
 *
 * Why video and not audio: Cobalt's `downloadMode: audio` needs a server-side
 * transcode (extract track → mp3) that the self-hosted instance doesn't
 * perform — it returns an empty stream. `downloadMode: auto` just proxies the
 * muxed mp4 (no transcode), which Whisper accepts as-is. Reels/TikToks are
 * short, so the file stays under Whisper's 25MB limit.
 *
 * Gated on COBALT_API_URL: if it's unset, fetchCobaltMedia() returns null and
 * the importer falls back to the native scrape path — so the backend keeps
 * working (minus reliable narrated-recipe audio) if the mini is ever down.
 */

const COBALT_TIMEOUT_MS = 20000;
const COBALT_ATTEMPTS = 2;

/**
 * @param {string} postUrl  the original Instagram/TikTok URL
 * @returns {{ url: string, filename: string }|null}
 *   A fetchable video URL + filename, or null when Cobalt isn't configured.
 *   Throws on a configured-but-failed request so the caller can log it.
 */
async function fetchCobaltMedia(postUrl) {
  const base = process.env.COBALT_API_URL;
  if (!base) return null; // not configured → caller falls back to native scrape

  const headers = {
    Accept: 'application/json',
    'Content-Type': 'application/json',
  };
  if (process.env.COBALT_API_KEY) {
    headers.Authorization = `Api-Key ${process.env.COBALT_API_KEY}`;
  }

  // alwaysProxy forces a 'tunnel' response — the video streams back through
  // the mini's residential IP. Without it Cobalt may return a 'redirect' to a
  // direct platform CDN link that's IP-locked to the mini, which then 403s
  // when Vercel tries to fetch it (and Whisper rejects the error page).
  const body = JSON.stringify({ url: postUrl, downloadMode: 'auto', alwaysProxy: true });

  // The mini is reached over a Tailscale Funnel, which can drop a connection
  // now and then — retry once on a network-level failure before giving up.
  let res, lastErr;
  for (let attempt = 1; attempt <= COBALT_ATTEMPTS; attempt++) {
    try {
      res = await fetch(base, {
        method: 'POST',
        headers,
        body,
        signal: AbortSignal.timeout(COBALT_TIMEOUT_MS),
      });
      break;
    } catch (err) {
      lastErr = err;
    }
  }
  if (!res) {
    // Surface the real reason ("fetch failed" alone is useless): the undici
    // cause carries the actual code (ECONNRESET, UND_ERR_CONNECT_TIMEOUT, …).
    const reason = lastErr?.cause?.code || lastErr?.cause?.message || lastErr?.message || 'unknown';
    throw new Error(`Cobalt request failed: ${reason}`);
  }

  const data = await res.json().catch(() => null);
  // Cobalt signals failures with an error body (often on a non-2xx status), so
  // check the body's error code first for a useful message, then the status.
  if (data?.status === 'error') {
    throw new Error(`Cobalt error: ${data.error?.code || 'unknown'}`);
  }
  if (!res.ok || !data) {
    throw new Error(`Cobalt HTTP ${res.status}`);
  }
  // A single post's media comes back as a 'tunnel' (proxied) or 'redirect'.
  if ((data.status === 'tunnel' || data.status === 'redirect') && data.url) {
    return { url: data.url, filename: data.filename || 'video.mp4' };
  }
  throw new Error(`Cobalt returned status '${data.status}' with no media URL`);
}

module.exports = { fetchCobaltMedia };
