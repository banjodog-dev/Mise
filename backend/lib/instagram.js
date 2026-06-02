/**
 * instagram.js — fetch caption / reel info for an Instagram URL.
 *
 * Strategy: scrape the public post HTML and read the Open Graph meta tags
 * (caption, reel video URL, thumbnail). The fetch is retried with exponential
 * backoff so transient Instagram throttling (HTTP 429) doesn't fail an import.
 *
 * NOTE: Instagram rate-limits unauthenticated requests from datacenter IPs.
 * Retries recover most *transient* 429s; a sustained block needs an
 * authenticated session or a managed scraping API (see README).
 *
 * The legacy api.instagram.com/oembed endpoint is no longer used — it returns
 * HTTP 429 on every call now, and the HTML scrape supersedes it (it also
 * supplies the reel video URL, which oEmbed never did).
 */

const { MOBILE_UA, BlockedError, fetchWithRetry, htmlDecode } = require('./http');

const SCRAPE_TIMEOUT_MS = 10000;
const SCRAPE_MAX_ATTEMPTS = 3;

/**
 * @param {string} instagramUrl
 * @returns {{ caption: string|null, videoUrl: string|null, thumbnailUrl: string|null }}
 */
async function fetchInstagramData(instagramUrl) {
  const scraped = await scrapeInstagramPage(instagramUrl);
  console.log('[instagram] HTML scrape succeeded');
  return {
    caption: scraped.caption,
    videoUrl: scraped.videoUrl,
    thumbnailUrl: scraped.thumbnailUrl,
  };
}

async function scrapeInstagramPage(url) {
  const res = await fetchWithRetry(url, {
    headers: { 'User-Agent': MOBILE_UA, Accept: 'text/html' },
    timeoutMs: SCRAPE_TIMEOUT_MS,
    attempts: SCRAPE_MAX_ATTEMPTS,
    label: 'Instagram HTML scrape',
  });

  if (res.status === 429) {
    throw new BlockedError('Instagram is rate-limiting requests (HTTP 429)');
  }
  if (!res.ok) throw new Error(`HTTP ${res.status}`);

  const html = await res.text();

  // Extract from Open Graph meta tags
  const captionMatch = html.match(/<meta property="og:description" content="([^"]*?)"\s*\/?>/i);
  const videoMatch   = html.match(/<meta property="og:video(?::url)?" content="([^"]*?)"\s*\/?>/i);
  const thumbMatch   = html.match(/<meta property="og:image" content="([^"]*?)"\s*\/?>/i);

  const result = {
    caption:      captionMatch ? htmlDecode(captionMatch[1]) : null,
    videoUrl:     videoMatch   ? htmlDecode(videoMatch[1]) : null,
    thumbnailUrl: thumbMatch   ? htmlDecode(thumbMatch[1]) : null,
  };

  // A login/consent wall returns HTTP 200 but carries none of the post's
  // Open Graph metadata. Treat that as a block, not as "no recipe".
  if (!result.caption && !result.videoUrl && !result.thumbnailUrl) {
    throw new BlockedError('Instagram returned no post metadata (likely a login wall or block)');
  }

  return result;
}

module.exports = { fetchInstagramData };
