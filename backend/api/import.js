/**
 * api/import.js — 3-tier recipe import orchestrator (Instagram + TikTok).
 *
 * POST { url: string } → { recipe, source }
 *
 * Tier 1: caption → Claude extraction
 * Tier 2: reel/video audio → Whisper → Claude extraction
 * Tier 3: URLs in caption → scrape for schema.org/Recipe (or Claude on body)
 *
 * Image: uses the post thumbnail (photo or video cover); Unsplash fallback.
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
  console.log('[import] No Instagram thumbnail; searching Unsplash for:', recipeTitle);
  const unsplash = await searchFoodPhoto(recipeTitle);
  return unsplash || null;
}

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { url } = req.body || {};
  if (!url || typeof url !== 'string') {
    return res.status(400).json({ error: 'Missing or invalid "url" field' });
  }

  const platform = platformFor(url);
  if (!platform) {
    return res.status(400).json({ error: 'URL must be from instagram.com or tiktok.com' });
  }

  const errors = [];

  // ── Tier 1: Caption → Claude ─────────────────────────────────────────────
  try {
    console.log(`[import] Tier 1: fetching ${platform.name} data…`);
    const { caption, videoUrl, thumbnailUrl } = await platform.fetchData(url);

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
    } else {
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
          const { recipe, method } = await scrapeRecipeFromURL(externalURL);
          recipe.imageURL = await bestImage({ thumbnailUrl, recipeTitle: recipe.title });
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
  } catch (fetchErr) {
    errors.push(`${platform.name} fetch: ${fetchErr.message}`);
    console.error(`[import] ${platform.name} fetch failed:`, fetchErr.message);
    // A throttle / login-wall block is transient and not the user's fault, so
    // give them a clear, retry-able message instead of "no recipe found".
    // (Kept as HTTP 422 because the iOS client renders this body's `error`
    // string for 422 responses; see ImportService.swift.)
    if (fetchErr.blocked) {
      return res.status(422).json({
        error: `${platform.name} is temporarily blocking this import. Please wait a minute and try again.`,
        details: errors,
      });
    }
  }

  return res.status(422).json({
    error: 'Could not extract a recipe from this post',
    details: errors,
  });
}
