/**
 * api/extract.js — extract a recipe from caption text alone.
 *
 * POST { caption: string, sourceURL?: string } → { recipe, source: 'caption' }
 *
 * Unlike api/import.js, this does no Instagram scraping. The caller (the batch
 * importer) already has the caption from the user's Instagram data export, so
 * the text goes straight to Claude. No image is produced — the recipe editor's
 * "Fetch Image" action backfills one on demand.
 */

const { claudeExtractRecipe } = require('../lib/claude');

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { caption, sourceURL } = req.body || {};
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
