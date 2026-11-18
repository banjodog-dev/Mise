/**
 * api/import.js — recipe import orchestrator.
 *
 * POST { url: string } → { recipe, source }
 *
 * Instagram / TikTok posts go through a 3-tier flow:
 *   Tier 1: caption → Claude extraction
 *   Tier 2: reel/video audio → Whisper → Claude extraction
 *   Tier 3: URLs in caption → scrape for schema.org/Recipe (or Claude on body)
 *
 * Any other URL (a recipe site pasted straight in, e.g. NYT Cooking) is treated
 * as a direct website import: the same scraper that powers Tier 3 runs against
 * the pasted URL. → { source: 'website' }
 *
 * Image: uses the post thumbnail (photo or video cover) for social posts, or
 * the page's JSON-LD/og:image for website imports; Unsplash is the last resort.
 */

const { platformFor } = require('../lib/platforms');
const { extractURLsFromCaption } = require('../lib/http');
const { claudeExtractRecipe } = require('../lib/claude');
const { transcribeMedia } = require('../lib/whisper');
const { fetchCobaltMedia } = require('../lib/cobalt');
const { scrapeRecipeFromURL } = require('../lib/scraper');
const { searchFoodPhoto } = require('../lib/unsplash');

const decodeEntities = (str) => str
  ? str.replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
  : str;

/** Pick the best image: prefer the post thumbnail — for a photo post it's the
 *  photo, for a reel/video it's the cover frame. Unsplash is only a fallback
 *  for the rare post that exposes no thumbnail at all. */
async function bestImage({ thumbnailUrl, recipeTitle }) {
  if (thumbnailUrl) {
    return decodeEntities(thumbnailUrl);
  }
  console.log('[import] No thumbnail; searching Unsplash for:', recipeTitle);
  const unsplash = await searchFoodPhoto(recipeTitle);
  return unsplash || null;
}

/** Block obvious SSRF targets. Since a website import fetches a URL the user
 *  supplies directly, refuse localhost and private/link-local hosts so the
 *  scraper can't be pointed at internal services. Not a full guard (no DNS
 *  resolution), just the cheap, high-value literal cases. */
function isBlockedHost(hostname) {
  const host = hostname.toLowerCase().replace(/^\[|\]$/g, ''); // strip IPv6 brackets
  if (host === 'localhost' || host.endsWith('.localhost') || host.endsWith('.local')) return true;
  if (host === '::1' || host.startsWith('fe80:') || (host.includes(':') && (host.startsWith('fc') || host.startsWith('fd')))) return true;
  const v4 = host.match(/^(\d+)\.(\d+)\.(\d+)\.(\d+)$/);
  if (v4) {
    const [a, b] = v4.slice(1).map(Number);
    if (a === 127 || a === 10 || a === 0) return true;            // loopback / private / this-host
    if (a === 169 && b === 254) return true;                       // link-local (cloud metadata)
    if (a === 192 && b === 168) return true;                       // private
    if (a === 172 && b >= 16 && b <= 31) return true;              // private
  }
  return false;
}

/** Direct import from a recipe website (NYT Cooking, AllRecipes, a food blog,
 *  …) — any URL that isn't a supported social platform. Runs the same scraper
 *  used by Tier 3 (schema.org/Recipe JSON-LD, with a Claude-on-body fallback)
 *  straight against the pasted URL, and uses the page's own image. */
async function importFromWebsite(url, res) {
  let parsed;
  try {
    parsed = new URL(url);
  } catch {
    return res.status(400).json({ error: 'Enter a valid recipe link.' });
  }
  if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') {
    return res.status(400).json({ error: 'Recipe links must start with http:// or https://.' });
  }
  if (isBlockedHost(parsed.hostname)) {
    return res.status(400).json({ error: 'That link points to a private address and can\'t be imported.' });
  }

  try {
    console.log('[import] Website import:', url);
    const { recipe, method, imageURL } = await scrapeRecipeFromURL(url);
    recipe.imageURL = await bestImage({ thumbnailUrl: imageURL, recipeTitle: recipe.title });
    recipe.sourceURL = url;
    recipe.videoURL = null;
    console.log('[import] Website import success via', method);
    return res.status(200).json({ recipe, source: 'website' });
  } catch (err) {
    console.warn('[import] Website import failed:', err.message);
    return res.status(422).json({
      error: "Couldn't find a recipe at that link.",
      details: [err.message],
    });
  }
}

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { url } = req.body || {};
  if (!url || typeof url !== 'string') {
    return res.status(400).json({ error: 'Missing or invalid "url" field' });
  }

  // Anything that isn't a recognised social platform is treated as a direct
  // recipe-site link and handed straight to the scraper.
  const platform = platformFor(url);
  if (!platform) {
    return importFromWebsite(url, res);
  }

  const errors = [];
  let caption = null;
  let videoUrl = null;
  let thumbnailUrl = null;
  let blocked = false;

  // ── Tier 1: Caption → Claude ─────────────────────────────────────────────
  // A fetch failure here must NOT abort the import: the audio tier fetches media
  // from a residential IP (Cobalt) using the original post URL, so it can still
  // recover a narrated reel even when the caption fetch is blocked. So we record
  // the failure and fall through to Tier 2 rather than bailing out.
  try {
    console.log(`[import] Tier 1: fetching ${platform.name} data…`);
    ({ caption, videoUrl, thumbnailUrl } = await platform.fetchData(url));
  } catch (fetchErr) {
    errors.push(`${platform.name} fetch: ${fetchErr.message}`);
    console.error(`[import] ${platform.name} fetch failed:`, fetchErr.message);
    if (fetchErr.blocked) blocked = true;
  }

  if (caption && caption.length > 30) {
    try {
      const recipe = await claudeExtractRecipe(caption);
      recipe.imageURL = await bestImage({ thumbnailUrl, recipeTitle: recipe.title });
      recipe.sourceURL = url;
      recipe.videoURL = videoUrl;
      console.log('[import] Tier 1 success');
      return res.status(200).json({ recipe, source: 'caption' });
    } catch (claudeErr) {
      errors.push(`Tier 1 Claude: ${claudeErr.message}`);
      console.warn('[import] Tier 1 Claude failed:', claudeErr.message);
    }
  } else if (!blocked) {
    // A block already recorded its own error above; only note a genuinely
    // short/missing caption when the fetch itself succeeded.
    errors.push('Tier 1: caption too short or missing');
  }

  // ── Tier 2: Audio → Whisper → Claude ─────────────────────────────────────
  // Prefer Cobalt for the audio: it fetches from a residential IP, so it
  // reliably gets narrated Reels/TikToks that the datacenter-IP scrape can't
  // (the scraped `videoUrl` is often missing or IP-locked). Fall back to that
  // scraped video URL when Cobalt isn't configured or can't handle the post.
  let media = null;
  try {
    const cobalt = await fetchCobaltMedia(url);
    if (cobalt) media = { url: cobalt.url, filename: cobalt.filename };
  } catch (cobaltErr) {
    errors.push(`Tier 2 Cobalt: ${cobaltErr.message}`);
    console.warn('[import] Tier 2 Cobalt failed:', cobaltErr.message);
  }
  if (!media && videoUrl) media = { url: videoUrl, filename: 'reel.mp4' };

  if (media) {
    try {
      console.log('[import] Tier 2: transcribing audio via', media.filename);
      const transcript = await transcribeMedia(media.url, media.filename);
      if (transcript && transcript.length > 30) {
        const recipe = await claudeExtractRecipe(transcript);
        recipe.imageURL = await bestImage({ thumbnailUrl, recipeTitle: recipe.title });
        recipe.sourceURL = url;
        recipe.videoURL = videoUrl;
        console.log('[import] Tier 2 success');
        return res.status(200).json({ recipe, source: 'audio' });
      }
      errors.push('Tier 2: transcript too short');
    } catch (audioErr) {
      errors.push(`Tier 2: ${audioErr.message}`);
      console.warn('[import] Tier 2 failed:', audioErr.message);
    }
  } else {
    errors.push('Tier 2: no audio available');
  }

  // ── Tier 3: URLs in caption → scrape ─────────────────────────────────────
  const urls = extractURLsFromCaption(caption);
  if (urls.length > 0) {
    for (const externalURL of urls.slice(0, 3)) {
      try {
        console.log('[import] Tier 3: scraping', externalURL);
        const { recipe, method, imageURL: scrapedImage } = await scrapeRecipeFromURL(externalURL);
        // Prefer the post's own thumbnail; fall back to the linked site's image.
        recipe.imageURL = await bestImage({ thumbnailUrl: thumbnailUrl || scrapedImage, recipeTitle: recipe.title });
        recipe.sourceURL = externalURL;
        recipe.videoURL = videoUrl;
        console.log('[import] Tier 3 success via', method);
        return res.status(200).json({ recipe, source: 'website' });
      } catch (scrapeErr) {
        errors.push(`Tier 3 (${externalURL}): ${scrapeErr.message}`);
        console.warn('[import] Tier 3 failed for', externalURL, scrapeErr.message);
      }
    }
  } else {
    errors.push('Tier 3: no URLs in caption');
  }

  // All tiers exhausted. If a platform block was the root cause and nothing
  // recovered it, surface the clear, retry-able message; otherwise the generic
  // "no recipe" one. (Kept as HTTP 422 because the iOS client renders this
  // body's `error` string for 422 responses; see ImportService.swift.)
  if (blocked) {
    return res.status(422).json({
      error: `${platform.name} is temporarily blocking this import. Please wait a minute and try again.`,
      details: errors,
    });
  }

  return res.status(422).json({
    error: 'Could not extract a recipe from this post',
    details: errors,
  });
}
