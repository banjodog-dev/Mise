/**
 * api/extract.js — extract from a caption or a main-app rendered page.
 *
 * POST { caption: string, sourceURL?: string } → { recipe, source: 'caption' }
 * POST { url: string, jsonld?: string[], html?: string, text?: string }
 *   → { recipe, source: 'website', method }
 *
 * Unlike api/import.js, this does no Instagram scraping. The caller (the batch
 * importer) already has the caption from the user's Instagram data export, so
 * the text goes straight to Claude. No image is produced — the recipe editor's
 * "Fetch Image" action backfills one on demand.
 */

const { claudeExtractRecipe } = require('../lib/claude');
const { parseRenderedPage } = require('../lib/scraper');

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { caption, sourceURL, url, jsonld, html, text } = req.body || {};
  // Main-app WKWebView fallback. No URLs from this payload are fetched here.
  if (url !== undefined) {
    let parsed;
    try {
      if (typeof url !== 'string') throw new Error('Invalid URL');
      parsed = new URL(url);
    } catch { return res.status(400).json({ error: 'Invalid page URL' }); }
    if (!['http:', 'https:'].includes(parsed.protocol) ||
        (jsonld !== undefined && (!Array.isArray(jsonld) || jsonld.some(v => typeof v !== 'string'))) ||
        (html !== undefined && typeof html !== 'string') || (text !== undefined && typeof text !== 'string')) {
      return res.status(400).json({ error: 'Invalid rendered page payload' });
    }
    if (JSON.stringify(req.body).length > 1500000) return res.status(413).json({ error: 'Rendered page is too large' });
    try {
      const result = await parseRenderedPage({ url: parsed.href, jsonld, html, text });
      return res.status(200).json({ recipe: result.recipe, source: 'website', method: result.method });
    } catch (err) {
      return res.status(422).json({ error: "Couldn't find a recipe in the rendered page.", details: [err.message] });
    }
  }
  if (typeof caption !== 'string' || !caption) {
    return res.status(400).json({ error: 'Missing or invalid "caption" field' });
  }
  if (caption.trim().length < 30) {
    return res.status(422).json({
      error: 'Caption too short to contain a recipe',
      details: [],
    });
  }

  try {
    const recipe = await claudeExtractRecipe(caption);
    recipe.sourceURL = (typeof sourceURL === 'string' && sourceURL) ? sourceURL : null;
    console.log('[extract] success:', recipe.title);
    return res.status(200).json({ recipe, source: 'caption' });
  } catch (err) {
    console.warn('[extract] failed:', err.message);
    return res.status(422).json({
      error: 'Could not extract a recipe from this caption',
      details: [err.message],
    });
  }
}
