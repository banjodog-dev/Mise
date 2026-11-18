/** Website import layers: JSON-LD → microdata/RDFa → SPA adapter → visible text AI.
 * Structured recipes never require an AI API key. Rendered DOM uses the same parser. */
const cheerio = require('cheerio');
const { claudeExtractRecipe } = require('./claude');
const { parseStructuredPage, visibleText, bestImage, usableRecipe } = require('./recipe-parser');
const { adapters } = require('./site-adapters');

async function fetchPage(url, fetchImpl = fetch) {
  const res = await fetchImpl(url, {
    headers: { 'User-Agent': 'Mozilla/5.0 (compatible; MiseBot/1.0; +https://mise.app)', Accept: 'text/html' },
    signal: AbortSignal.timeout(15000), redirect: 'follow',
  });
  if (!res.ok) throw new Error(`Scrape HTTP ${res.status} for ${url}`);
  return res.text();
}
function pageImage(html, url) {
  const $ = cheerio.load(html);
  return bestImage($('meta[property="og:image"],meta[name="twitter:image"]').map((_, el) => $(el).attr('content')).get(), url);
}

async function parseRenderedPage({ url, jsonld = [], html = '', text = '' }, { extract = claudeExtractRecipe } = {}) {
  const structured = parseStructuredPage({ url, jsonld, html });
  if (structured) return structured;
  const body = text ? visibleText(`<body>${text.replace(/&/g, '&amp;').replace(/</g, '&lt;')}</body>`) : visibleText(html);
  if (body.length < 30) throw new Error('Page contains no usable recipe text');
  const recipe = await extract(body);
  if (!usableRecipe(recipe)) throw new Error('No usable recipe found in page text');
  const imageURL = recipe.imageURL || pageImage(html, url);
  return { recipe: { ...recipe, sourceURL: url, imageURL }, method: 'claude-body', imageURL };
}

async function scrapeRecipeFromURL(url, { fetchImpl = fetch, extract = claudeExtractRecipe, siteAdapters = adapters } = {}) {
  const parsed = new URL(url);
  if (!['http:', 'https:'].includes(parsed.protocol)) throw new Error('Expected an HTTP recipe URL');
  let html = '', pageError;
  try {
    html = await fetchPage(url, fetchImpl);
    const structured = parseStructuredPage({ url, html });
    if (structured) return structured;
  } catch (error) { pageError = error; }
  for (const adapter of siteAdapters) {
    if (!adapter.matches(parsed)) continue;
    try { return await adapter.extract(parsed, fetchImpl); }
    catch (error) { console.warn(`[scraper] ${adapter.name}:`, error.message); }
  }
  if (pageError) throw pageError;
  return parseRenderedPage({ url, html }, { extract });
}
async function scrapeImageFromURL(url) {
  const html = await fetchPage(url);
  return parseStructuredPage({ url, html })?.imageURL || pageImage(html, url);
}
module.exports = { scrapeRecipeFromURL, scrapeImageFromURL, parseRenderedPage };
