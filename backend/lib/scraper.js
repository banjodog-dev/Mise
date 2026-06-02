/**
 * scraper.js — fetch a URL, find a schema.org/Recipe, and extract structured
 * recipe data via Claude. Falls back to running Claude over the page body.
 *
 * JSON-LD recipes are rendered to text and parsed by Claude (not a regex) so
 * ingredient/step formatting matches the caption and audio import paths.
 */

const { claudeExtractRecipe } = require('./claude');

/**
 * @param {string} url
 * @returns {{ recipe: object, method: 'jsonld' | 'claude-body' }}
 */
async function scrapeRecipeFromURL(url) {
  const res = await fetch(url, {
    headers: {
      'User-Agent': 'Mozilla/5.0 (compatible; MiseBot/1.0; +https://mise.app)',
      Accept: 'text/html',
    },
    signal: AbortSignal.timeout(15000),
    redirect: 'follow',
  });
  if (!res.ok) throw new Error(`Scrape HTTP ${res.status} for ${url}`);
  const html = await res.text();

  // Prefer schema.org/Recipe JSON-LD, but hand it to Claude rather than
  // regex-parsing the ingredient strings.
  const jsonldRecipe = extractJSONLD(html);
  if (jsonldRecipe) {
    console.log('[scraper] Found schema.org/Recipe JSON-LD at', url);
    const recipe = await claudeExtractRecipe(jsonldToText(jsonldRecipe));
    return { recipe, method: 'jsonld' };
  }

  // No JSON-LD: run Claude over the stripped page body.
  console.log('[scraper] No JSON-LD; sending body to Claude:', url);
  const recipe = await claudeExtractRecipe(stripHTML(html));
  return { recipe, method: 'claude-body' };
}

function extractJSONLD(html) {
  const scriptRe = /<script[^>]+type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi;
  let match;
  while ((match = scriptRe.exec(html)) !== null) {
    try {
      const json = JSON.parse(match[1]);
      const items = Array.isArray(json) ? json : (json['@graph'] || [json]);
      for (const item of items) {
        const type = item['@type'];
        if (type === 'Recipe' || (Array.isArray(type) && type.includes('Recipe'))) {
          return item;
        }
      }
    } catch (_) {
      // malformed JSON, skip
    }
  }
  return null;
}

/** Render a schema.org/Recipe object as plain text for Claude to parse. */
function jsonldToText(item) {
  const lines = [];
  if (item.name) lines.push(`Title: ${item.name}`);
  if (item.description) lines.push(`Description: ${item.description}`);
  if (item.recipeYield) {
    const y = Array.isArray(item.recipeYield) ? item.recipeYield[0] : item.recipeYield;
    lines.push(`Servings: ${y}`);
  }

  const ingredients = item.recipeIngredient || [];
  if (ingredients.length) {
    lines.push('', 'Ingredients:');
    for (const ing of ingredients) lines.push(`- ${ing}`);
  }

  const steps = flattenInstructions(item.recipeInstructions);
  if (steps.length) {
    lines.push('', 'Instructions:');
    steps.forEach((step, i) => lines.push(`${i + 1}. ${step}`));
  }

  return lines.join('\n');
}

/** Flatten schema.org recipeInstructions — strings, HowToStep, HowToSection. */
function flattenInstructions(node, out = []) {
  if (!node) return out;
  if (typeof node === 'string') { out.push(node); return out; }
  if (Array.isArray(node)) {
    node.forEach((n) => flattenInstructions(n, out));
    return out;
  }
  if (node.itemListElement) {
    if (node.name) out.push(node.name);
    flattenInstructions(node.itemListElement, out);
    return out;
  }
  if (node.text) out.push(node.text);
  return out;
}

function stripHTML(html) {
  return html
    .replace(/<style[^>]*>[\s\S]*?<\/style>/gi, '')
    .replace(/<script[^>]*>[\s\S]*?<\/script>/gi, '')
    .replace(/<[^>]+>/g, ' ')
    .replace(/\s{2,}/g, ' ')
    .trim()
    .slice(0, 12000);
}

module.exports = { scrapeRecipeFromURL };
