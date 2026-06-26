/**
 * instagram.js — fetch caption / reel info for an Instagram URL.
 *
 * Primary path: the ScrapeCreators managed API. Instagram serves a login wall
 * (HTTP 200 with no Open Graph tags) or HTTP 429 to logged-out requests from
 * datacenter IPs — which is exactly where this backend runs (Vercel) — so a
 * direct HTML scrape from here reliably fails. ScrapeCreators fetches the post
 * through rotating residential proxies and returns Instagram's own GraphQL media
 * object, from which we read the caption, cover image and reel video URL. The
 * GraphQL caption is the full, clean post text (better than the truncated,
 * "N likes, M comments…"-prefixed og:description the HTML scrape produced).
 * Gated on SCRAPECREATORS_API_KEY.
 *
 * Fallback (no API key — e.g. local dev on a residential machine): the legacy
 * direct HTML scrape of the post's Open Graph tags. This works from a
 * residential IP but is blocked from Vercel, which is why the managed API is the
 * production path.
 *
 * Both paths return the same { caption, videoUrl, thumbnailUrl } shape and throw
 * BlockedError on a transient block/throttle so api/import.js can surface a
 * clear, retry-able message and fall through to the audio tier.
 */

const { MOBILE_UA, BlockedError, fetchWithRetry, htmlDecode } = require('./http');

const SCRAPECREATORS_ENDPOINT = 'https://api.scrapecreators.com/v1/instagram/post';
const SC_TIMEOUT_MS = 15000;
const SC_MAX_ATTEMPTS = 3;

const SCRAPE_TIMEOUT_MS = 10000;
const SCRAPE_MAX_ATTEMPTS = 3;

/**
 * @param {string} instagramUrl
 * @returns {{ caption: string|null, videoUrl: string|null, thumbnailUrl: string|null }}
 */
async function fetchInstagramData(instagramUrl) {
  const apiKey = process.env.SCRAPECREATORS_API_KEY;
  if (apiKey) {
    return fetchViaScrapeCreators(instagramUrl, apiKey);
  }
  // No managed key configured → fall back to the direct (residential-only) scrape.
  console.warn('[instagram] SCRAPECREATORS_API_KEY unset; falling back to direct HTML scrape');
  const scraped = await scrapeInstagramPage(instagramUrl);
  console.log('[instagram] HTML scrape succeeded');
  return scraped;
}

/**
 * Fetch a post via the ScrapeCreators managed API (GET /v1/instagram/post?url=…,
 * authenticated with the x-api-key header). Maps Instagram's xdt_shortcode_media
 * GraphQL object to our common shape. Throws BlockedError on a transient upstream
 * failure (429 / 5xx) so the caller can retry/fall through, and a plain Error on
 * a misconfiguration (bad key) or an unavailable post.
 */
async function fetchViaScrapeCreators(instagramUrl, apiKey) {
  const endpoint = `${SCRAPECREATORS_ENDPOINT}?url=${encodeURIComponent(instagramUrl)}`;
  const res = await fetchWithRetry(endpoint, {
    headers: { 'x-api-key': apiKey, Accept: 'application/json' },
    timeoutMs: SC_TIMEOUT_MS,
    attempts: SC_MAX_ATTEMPTS,
    label: 'ScrapeCreators Instagram',
  });

  if (res.status === 429) {
    throw new BlockedError('ScrapeCreators is rate-limiting requests (HTTP 429)');
  }
  if (res.status === 401 || res.status === 403) {
    // A bad/missing key is an operator problem, not a transient block — don't
    // tell the user to "try again in a minute".
    throw new Error(`ScrapeCreators auth failed (HTTP ${res.status}) — check SCRAPECREATORS_API_KEY`);
  }
  if (res.status >= 500) {
    throw new BlockedError(`ScrapeCreators upstream error (HTTP ${res.status})`);
  }
  if (!res.ok) {
    throw new Error(`ScrapeCreators HTTP ${res.status}`);
  }

  const body = await res.json().catch(() => null);
  const media = body?.data?.xdt_shortcode_media;
  if (!media) {
    // 200 but no media object → typically a private, removed, or age-gated post
    // (or an error payload). Surface any vendor-provided reason for the logs.
    const reason = body?.error || body?.message || 'private, removed, or unsupported post';
    throw new Error(`ScrapeCreators returned no post data (${reason})`);
  }

  const caption = media.edge_media_to_caption?.edges?.[0]?.node?.text ?? null;
  // display_url is the full-res image / video cover; thumbnail_src is a smaller
  // crop. Prefer the larger one, since the app caches whatever we return.
  const thumbnailUrl = media.display_url || media.thumbnail_src || null;
  const videoUrl = media.is_video ? (media.video_url || null) : null;

  console.log('[instagram] ScrapeCreators fetch succeeded', {
    hasCaption: !!caption,
    hasVideo: !!videoUrl,
    hasThumbnail: !!thumbnailUrl,
  });

  return { caption, videoUrl, thumbnailUrl };
}

/**
 * Legacy fallback: scrape the public post HTML and read the Open Graph meta
 * tags. Only reached when SCRAPECREATORS_API_KEY is unset (local dev on a
 * residential IP); blocked from Vercel's datacenter IP.
 */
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
