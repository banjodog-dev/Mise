/** Site-specific data sources for pages whose recipe only appears after JS runs.
 * Add adapters here; failures fall through to the generic page parser/AI. */
const { cleanText, bestImage, usableRecipe } = require('./recipe-parser');
const cheerio = require('cheerio');

function parseGousto(payload, url) {
  const entry = payload?.data?.entry;
  if (!entry) throw new Error('Gousto API returned no recipe');
  const sizes = entry.portion_sizes || [];
  const portion = sizes.find(p => +p.portions === 2) || sizes.find(p => p.is_offered) || sizes[0];
  if (!portion) throw new Error('Gousto recipe has no portion sizes');
  const ingredients = (portion.ingredients_skus || []).flatMap(sku => {
    const item = entry.ingredients?.find(i => i.gousto_uuid === sku.id);
    const count = Number(sku.quantities?.in_box);
    if (!item || !(count > 0)) return [];
    const pack = item.label?.match(/\((\d+(?:\.\d+)?)\s*(g|kg|ml|l|tsp|tbsp)\)/i);
    return [{ name: cleanText(item.name), quantity: pack ? +pack[1] * count : count, unit: pack ? pack[2] : '', section: null }];
  });
  // Basics are required pantry items. Their quantities appear only in instructions.
  ingredients.push(...(entry.basics || []).map(b => ({ name: cleanText(b.title), quantity: 0, unit: '', section: null })));
  const steps = [...(entry.cooking_instructions || [])].sort((a, b) => a.order - b.order).map(s => {
    const $ = cheerio.load(s.instruction || '', null, false);
    // Gousto's coloured spans are quantities for alternative portion sizes.
    // For two portions the uncoloured quantity is authoritative; keep all variants otherwise.
    if (+portion.portions === 2) $('.text-purple,.text-danger').remove();
    return { text: cleanText($.html()).replace(/\n+/g, ' '), section: null };
  }).filter(s => s.text);
  const minutes = Number(entry.prep_times?.[`for_${portion.portions}`] || entry.prep_times?.for_2) || null;
  const recipe = {
    title: cleanText(entry.title), description: cleanText(entry.description) || null,
    servings: +portion.portions, ingredients, steps, tags: [], sourceURL: url,
    imageURL: bestImage(entry.media?.images, url), videoURL: null, macrosPerServing: null,
    totalTimeMinutes: minutes, sourceNotes: minutes ? `Total: ${minutes} min` : null,
  };
  if (!usableRecipe(recipe)) throw new Error('Gousto recipe is incomplete');
  return { recipe, method: 'gousto-api', imageURL: recipe.imageURL };
}

const adapters = [{
  name: 'gousto',
  matches: url => /(^|\.)gousto\.co\.uk$/i.test(url.hostname) && /^\/cookbook\/recipes\/[^/]+\/?$/.test(url.pathname),
  async extract(url, fetchImpl) {
    const slug = url.pathname.split('/').filter(Boolean).pop();
    const response = await fetchImpl(`https://production-api.gousto.co.uk/cmsreadbroker/v1/recipe/${encodeURIComponent(decodeURIComponent(slug))}`, {
      headers: { Accept: 'application/json' }, signal: AbortSignal.timeout(10000),
    });
    if (!response.ok) throw new Error(`Gousto API HTTP ${response.status}`);
    return parseGousto(await response.json(), url.href);
  },
}];
module.exports = { adapters, parseGousto };
