/**
 * scraper.js — fetch a URL, find a schema.org/Recipe, and extract structured
 * recipe data via Claude. Falls back to running Claude over the page body.
 *
 * Backs two import paths: Tier 3 of api/import.js (a URL found inside a social
 * caption) and direct website imports (a recipe-site link pasted straight in,
 * e.g. NYT Cooking). JSON-LD recipes are rendered to text and parsed by Claude
 * (not a regex) so ingredient/step formatting matches the caption and audio
 * import paths. A representative image (JSON-LD image or og:image) is returned
 * alongside, since a website import has no social thumbnail to fall back on.
 */

const { claudeExtractRecipe } = require('./claude');
const { htmlDecode } = require('./http');

const SCRAPE_HEADERS = {
  'User-Agent': 'Mozilla/5.0 (compatible; MiseBot/1.0; +https://mise.app)',
  Accept: 'text/html',
};

/** Fetch a page's HTML, throwing on a non-2xx response. */
async function fetchPage(url) {
  const res = await fetch(url, {
    headers: SCRAPE_HEADERS,
    signal: AbortSignal.timeout(15000),
    redirect: 'follow',
  });
  if (!res.ok) throw new Error(`Scrape HTTP ${res.status} for ${url}`);
  return res.text();
}

/**
 * @param {string} url
 * @returns {{ recipe: object, method: 'jsonld' | 'claude-body', imageURL: string|null }}
 */
async function scrapeRecipeFromURL(url) {
  const html = await fetchPage(url);

  // Prefer schema.org/Recipe JSON-LD, but hand it to Claude rather than
  // regex-parsing the ingredient strings.
  const jsonldRecipe = extractJSONLD(html);
  const imageURL = extractImageURL(html, jsonldRecipe, url);
  if (jsonldRecipe) {
    console.log('[scraper] Found schema.org/Recipe JSON-LD at', url);
    const recipe = await claudeExtractRecipe(jsonldToText(jsonldRecipe));
    return { recipe, method: 'jsonld', imageURL };
  }

  // No JSON-LD: run Claude over the stripped page body.
  console.log('[scraper] No JSON-LD; sending body to Claude:', url);
  const recipe = await claudeExtractRecipe(stripHTML(html));
  return { recipe, method: 'claude-body', imageURL };
}

/**
 * Fetch a page and return its best representative image URL (or null). Backs
 * the recipe editor's "Fetch Image" action for recipes imported from a website,
 * mirroring what api/thumbnail.js does for Instagram/TikTok posts.
 * @param {string} url
 * @returns {Promise<string|null>}
 */
async function scrapeImageFromURL(url) {
  const html = await fetchPage(url);
  return extractImageURL(html, extractJSONLD(html), url);
}

/**
 * Pick a representative image for a page: the JSON-LD recipe image if present,
 * otherwise the page's og:image / twitter:image. Returns an absolute URL (any
 * relative or protocol-relative link is resolved against the page URL) or null.
 */
function extractImageURL(html, jsonldRecipe, baseURL) {
  const raw = (jsonldRecipe && normalizeSchemaImage(jsonldRecipe.image)) || ogImage(html);
  if (!raw) return null;
  try {
    return new URL(htmlDecode(raw), baseURL).href;
  } catch {
    return null;
  }
}

/** schema.org image is a string, an array, or an ImageObject ({ url }). */
function normalizeSchemaImage(image) {
  if (!image) return null;
  if (typeof image === 'string') return image;
  if (Array.isArray(image)) {
    for (const entry of image) {
      const url = normalizeSchemaImage(entry);
      if (url) return url;
    }
    return null;
  }
  if (typeof image === 'object') return typeof image.url === 'string' ? image.url : null;
  return null;
}

/** First og:image (or twitter:image) URL in the page head, with the content
 *  attribute on either side of the property/name attribute. */
function ogImage(html) {
  const patterns = [
    /<meta[^>]+(?:property|name)=["']og:image(?::url)?["'][^>]+content=["']([^"']+)["']/i,
    /<meta[^>]+content=["']([^"']+)["'][^>]+(?:property|name)=["']og:image(?::url)?["']/i,
    /<meta[^>]+name=["']twitter:image["'][^>]+content=["']([^"']+)["']/i,
  ];
  for (const re of patterns) {
    const match = html.match(re);
    if (match) return match[1];
  }
  return null;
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

module.exports = { scrapeRecipeFromURL, scrapeImageFromURL };
