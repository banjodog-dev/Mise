/**
 * tiktok.js — fetch caption / cover / video for a TikTok URL.
 *
 * Mirrors instagram.js's interface (fetchTikTokData → { caption, videoUrl,
 * thumbnailUrl }) so the import orchestrator can treat both platforms the same.
 *
 * Strategy:
 *  - Caption + cover image come from TikTok's public oEmbed endpoint
 *    (https://www.tiktok.com/oembed). It needs no auth, returns stable JSON,
 *    and resolves short share links (vm./vt.tiktok.com, /t/<id>) on its own.
 *  - The reel video URL — used by the audio-transcription tier and the app's
 *    auto dish-frame grab — is best-effort: it's parsed out of the page's
 *    rehydration JSON. TikTok signs those playback URLs and ties them to the
 *    requesting IP/session, so a later server-side fetch (Whisper) or an
 *    in-app AVFoundation load often 403s. Callers treat a null videoUrl as
 *    "no audio tier", exactly like a caption-only post — so a block here
 *    degrades gracefully to the caption + cover import.
 */

const { MOBILE_UA, BlockedError, fetchWithRetry, htmlDecode } = require('./http');

const OEMBED_TIMEOUT_MS = 8000;
const SCRAPE_TIMEOUT_MS = 10000;
const MAX_ATTEMPTS = 3;

/**
 * @param {string} tiktokUrl
 * @returns {{ caption: string|null, videoUrl: string|null, thumbnailUrl: string|null }}
 */
async function fetchTikTokData(tiktokUrl) {
  // Primary: oEmbed for caption + cover. Reliable, and resolves short links.
  let caption = null;
  let thumbnailUrl = null;
  try {
    const oembed = await fetchOEmbed(tiktokUrl);
    caption = oembed.caption;
    thumbnailUrl = oembed.thumbnailUrl;
  } catch (err) {
    if (err.blocked) throw err;
    console.warn('[tiktok] oEmbed failed:', err.message);
  }

  // Best-effort: scrape the page for the video URL (audio tier + frame grab),
  // and backfill caption/cover if oEmbed came up empty.
  let videoUrl = null;
  try {
    const scraped = await scrapeTikTokPage(tiktokUrl);
    videoUrl = scraped.videoUrl;
    caption = caption || scraped.caption;
    thumbnailUrl = thumbnailUrl || scraped.thumbnailUrl;
  } catch (err) {
    if (err.blocked && !caption && !thumbnailUrl) throw err;
    console.warn('[tiktok] HTML scrape failed:', err.message);
  }

  if (!caption && !videoUrl && !thumbnailUrl) {
    throw new BlockedError('TikTok returned no post data (likely a block, or a private/removed video)');
  }

  console.log('[tiktok] fetch succeeded', {
    hasCaption: !!caption,
    hasVideo: !!videoUrl,
    hasThumbnail: !!thumbnailUrl,
  });
  return { caption, videoUrl, thumbnailUrl };
}

/** Caption + cover via the public oEmbed endpoint. */
async function fetchOEmbed(url) {
  const endpoint = `https://www.tiktok.com/oembed?url=${encodeURIComponent(url)}`;
  const res = await fetchWithRetry(endpoint, {
    headers: { 'User-Agent': MOBILE_UA, Accept: 'application/json' },
    timeoutMs: OEMBED_TIMEOUT_MS,
    attempts: MAX_ATTEMPTS,
    label: 'TikTok oEmbed',
  });

  if (res.status === 429) {
    throw new BlockedError('TikTok is rate-limiting requests (HTTP 429)');
  }
  if (!res.ok) throw new Error(`oEmbed HTTP ${res.status}`);

  const data = await res.json();
  return {
    // oEmbed `title` is the video's caption/description.
    caption: data.title ? htmlDecode(data.title) : null,
    thumbnailUrl: data.thumbnail_url ? htmlDecode(data.thumbnail_url) : null,
  };
}

/** Best-effort scrape of the post HTML for the playable video URL. */
async function scrapeTikTokPage(url) {
  const res = await fetchWithRetry(url, {
    headers: { 'User-Agent': MOBILE_UA, Accept: 'text/html' },
    timeoutMs: SCRAPE_TIMEOUT_MS,
    attempts: MAX_ATTEMPTS,
    label: 'TikTok HTML scrape',
  });

  if (res.status === 429) {
    throw new BlockedError('TikTok is rate-limiting requests (HTTP 429)');
  }
  if (!res.ok) throw new Error(`HTTP ${res.status}`);

  return parseTikTokHTML(await res.text());
}

/**
 * Pull caption / video / cover out of the page. TikTok ships the post data in
 * a JSON <script> blob; the key/shape has changed over time, so try the modern
 * rehydration blob first, then the legacy SIGI_STATE, then Open Graph tags.
 */
function parseTikTokHTML(html) {
  // 1. Modern: __UNIVERSAL_DATA_FOR_REHYDRATION__
  const universal = extractScriptJSON(html, '__UNIVERSAL_DATA_FOR_REHYDRATION__');
  const itemStruct = universal?.__DEFAULT_SCOPE__?.['webapp.video-detail']?.itemInfo?.itemStruct;
  if (itemStruct) return itemStructToData(itemStruct);

  // 2. Legacy: SIGI_STATE → ItemModule keyed by video id
  const sigi = extractScriptJSON(html, 'SIGI_STATE');
  const firstItem = sigi?.ItemModule && Object.values(sigi.ItemModule)[0];
  if (firstItem) return itemStructToData(firstItem);

  // 3. Fallback: Open Graph tags. og:image is the cover; og:video on TikTok is
  //    an embed-player page rather than a media file, so there's no usable
  //    video URL at this tier.
  return {
    caption: ogTag(html, 'og:description'),
    videoUrl: null,
    thumbnailUrl: ogTag(html, 'og:image'),
  };
}

/** Map a TikTok itemStruct (rehydration / SIGI) to our common shape. */
function itemStructToData(item) {
  const video = item.video || {};
  return {
    caption: item.desc || null,
    // playAddr is the streamed mp4; downloadAddr is the watermarked download.
    // Either works for Whisper / frame extraction when TikTok doesn't 403 it.
    videoUrl: video.playAddr || video.downloadAddr || null,
    thumbnailUrl: video.cover || video.originCover || video.dynamicCover || null,
  };
}

/** Parse the JSON out of <script id="ID" type="application/json">…</script>. */
function extractScriptJSON(html, id) {
  const re = new RegExp(`<script[^>]*\\bid="${id}"[^>]*>([\\s\\S]*?)</script>`, 'i');
  const match = html.match(re);
  if (!match) return null;
  try {
    return JSON.parse(match[1]);
  } catch {
    return null;
  }
}

function ogTag(html, property) {
  const re = new RegExp(`<meta property="${property}" content="([^"]*?)"\\s*/?>`, 'i');
  const match = html.match(re);
  return match ? htmlDecode(match[1]) : null;
}

module.exports = { fetchTikTokData };
