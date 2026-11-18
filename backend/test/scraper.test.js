const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { createRequire } = require('node:module');
const { parseStructuredPage, durationMinutes, bestImage, ingredient, flattenInstructions } = require('../lib/recipe-parser');
const { parseGousto, adapters } = require('../lib/site-adapters');
const { scrapeRecipeFromURL, parseRenderedPage } = require('../lib/scraper');
const fixture = file => fs.readFileSync(path.join(__dirname, 'fixtures', file), 'utf8');
const url = 'https://example.com/recipe';
const good = { title: 'Soup', servings: 2, ingredients: [{ name: 'tomato', quantity: 1, unit: '' }], steps: [{ text: 'Cook.' }] };
const ld = { '@type': 'Recipe', name: 'Soup', recipeIngredient: ['1 tomato'], recipeInstructions: 'Cook.' };
const noAI = async () => { throw new Error('AI must not run'); };

test('Gousto captured API joins two-portion SKUs, pack sizes and basics', () => {
  const result = parseGousto(JSON.parse(fixture('gousto.json')), url);
  assert.match(result.recipe.title, /Salt.*Pepper Chicken/i);
  assert.equal(result.recipe.servings, 2); assert.equal(result.recipe.ingredients.length, 17);
  assert.equal(result.recipe.steps.length, 8); assert.equal(result.recipe.totalTimeMinutes, 30); assert.match(result.imageURL, /x1500/);
  for (const [name, quantity, unit] of [['white long grain rice', 130, 'g'], ['diced chicken breast', 250, 'g'], ['spring onion', 3, ''], ['soy sauce', 15, 'ml'], ['cornflour', 4, 'tbsp']]) {
    const item = result.recipe.ingredients.find(i => i.name === name);
    assert.equal(item.quantity, quantity); assert.equal(item.unit, unit);
  }
  assert.ok(result.recipe.ingredients.some(i => i.name === 'Water' && i.quantity === 0));
  assert.ok(result.recipe.steps.every(s => !s.text.includes('<')));
  assert.ok(!result.recipe.steps[0].text.includes('[450ml]'));
});
test('Gousto default portion and pack multiplication', () => {
  const data = JSON.parse(fixture('gousto.json'));
  data.data.entry.portion_sizes = data.data.entry.portion_sizes.filter(p => p.portions === 4);
  const { recipe } = parseGousto(data, url);
  assert.equal(recipe.servings, 4); assert.equal(recipe.ingredients.find(i => i.name === 'diced chicken breast').quantity, 500);
  assert.equal(recipe.totalTimeMinutes, 35);
});
test('BBC-shaped fixture returns quantities, ISO durations and largest image without AI', async () => {
  const result = await parseRenderedPage({ url, html: fixture('bbc-easy-lasagne.html') }, { extract: noAI });
  assert.equal(result.recipe.title, 'Easy lasagne'); assert.equal(result.recipe.ingredients.length, 12);
  assert.equal(result.recipe.steps.length, 7); assert.equal(result.recipe.servings, 6); assert.equal(result.recipe.totalTimeMinutes, 90);
  assert.equal(result.imageURL, 'https://example.com/lasagne-large.jpg'); assert.equal(result.recipe.description, 'A simple & comforting family lasagne.');
});
test('Yoast graph, type array, linked ImageObject, nested sections and entities', () => {
  const { recipe } = parseStructuredPage({ url, html: fixture('yoast-graph.html') });
  assert.equal(recipe.title, 'Lemon & herb chicken'); assert.equal(recipe.steps.length, 4);
  assert.deepEqual(recipe.steps[0], { text: 'Mix oil & herbs.', section: 'Chicken & marinade' });
  assert.equal(recipe.steps[1].section, 'Roast'); assert.equal(recipe.steps[3].text, 'Slice & serve.');
  assert.match(recipe.imageURL, /photo-1800/); assert.equal(recipe.ingredients[0].quantity, 1.5); assert.equal(recipe.totalTimeMinutes, 80);
});
test('microdata skips incomplete Recipe and respects nested scopes', () => {
  const { recipe, method } = parseStructuredPage({ url, html: fixture('microdata.html') });
  assert.equal(method, 'microdata'); assert.equal(recipe.title, 'Tomato & basil soup'); assert.equal(recipe.servings, 4);
  assert.equal(recipe.ingredients.length, 3); assert.deepEqual(recipe.steps, [{ text: 'Heat oil & add tomatoes.', section: 'Soup' }, { text: 'Simmer, add basil and blend.', section: 'Soup' }]);
  assert.equal(recipe.prepTimeMinutes, 10); assert.equal(recipe.imageURL, 'https://example.com/soup.jpg');
});
test('basic RDFa with schema prefixes', () => {
  const result = parseStructuredPage({ url, html: '<article vocab="https://schema.org/" typeof="schema:Recipe"><h1 property="schema:name">Toast</h1><span property="recipeIngredient">1 slice bread</span><p property="recipeInstructions">Toast it.</p></article>' });
  assert.equal(result.method, 'rdfa'); assert.equal(result.recipe.title, 'Toast');
});
test('top-level array, malformed script, numeric yield and string instructions', () => {
  const result = parseStructuredPage({ url, jsonld: ['oops', JSON.stringify([{ '@type': 'WebSite' }, { ...ld, recipeYield: 3, image: '//example.com/image.jpg' }])] });
  assert.equal(result.recipe.servings, 3); assert.equal(result.recipe.steps.length, 1); assert.equal(result.imageURL, 'https://example.com/image.jpg');
});
test('duration, fraction, range, image and instruction edge cases', () => {
  assert.equal(durationMinutes('P1DT1H2M30S'), 1503); assert.equal(durationMinutes('PT45S'), 1); assert.equal(durationMinutes('invalid'), null);
  assert.equal(ingredient('1 1/2 cups flour').quantity, 1.5); assert.equal(ingredient('½ tsp salt').quantity, 0.5); assert.equal(ingredient('1–2 eggs').name, '1–2 eggs');
  assert.equal(bestImage([{ url: 'javascript:bad', width: 9999 }, { url: '/ok.jpg', width: 500 }], url), 'https://example.com/ok.jpg');
  assert.equal(bestImage(['/dish-300.jpg', '/dish-1200.jpg'], url), 'https://example.com/dish-1200.jpg');
  assert.deepEqual(flattenInstructions([{ itemListElement: [{ item: { text: 'Chop.' } }] }, 'Mix.\nCook.']).map(s => s.text), ['Chop.', 'Mix.', 'Cook.']);
});
test('fetched JSON-LD takes priority over adapters and AI', async () => {
  const result = await scrapeRecipeFromURL(url, { fetchImpl: async () => ({ ok: true, text: async () => `<script type="application/ld+json">${JSON.stringify(ld)}</script>` }), extract: noAI, siteAdapters: [{ matches: () => true, extract: noAI }] });
  assert.equal(result.method, 'jsonld');
});
test('SPA adapter handles blocked page; adapter failure falls through to text', async () => {
  const goustoURL = 'https://www.gousto.co.uk/cookbook/recipes/salt-pepper-chicken-breast-with-egg-fried-rice';
  const result = await scrapeRecipeFromURL(goustoURL, { fetchImpl: async u => u.includes('production-api') ? { ok: true, json: async () => JSON.parse(fixture('gousto.json')) } : { ok: false, status: 403 }, extract: noAI });
  assert.equal(result.method, 'gousto-api'); assert.ok(!adapters[0].matches(new URL('https://gousto.co.uk.attacker.com/cookbook/recipes/a')));
  const fallback = await scrapeRecipeFromURL(url, { fetchImpl: async () => ({ ok: true, text: async () => '<main>Ingredients and recipe instructions with enough text for extraction.</main>' }), siteAdapters: [{ name: 'broken', matches: () => true, extract: async () => { throw Error('offline'); } }], extract: async () => good });
  assert.equal(fallback.method, 'claude-body');
});
test('AI receives cleaned main text; empty or incomplete recipes fail', async () => {
  let received;
  const html = '<nav>MENU</nav><main><script>SECRET SCRIPT</script><style>CSS</style><div hidden>HIDDEN</div><h1>Soup &amp; bread</h1><p>Chop tomatoes and simmer for twenty minutes.</p></main><footer>FOOTER</footer>';
  await parseRenderedPage({ url, html }, { extract: async t => { received = t; return good; } });
  assert.match(received, /Soup & bread/); assert.doesNotMatch(received, /SECRET|CSS|HIDDEN|MENU|FOOTER|<p>/);
  await assert.rejects(parseRenderedPage({ url, html }, { extract: async () => ({ title: 'Soup', ingredients: [], steps: [] }) }), /No usable recipe/);
  await assert.rejects(parseRenderedPage({ url, html: '<div id="root"></div>' }, { extract: noAI }), /no usable recipe text/);
});
// Load Vercel's mixed-export handlers without starting a server or using its CLI.
function handler(file, overrides = {}) {
  const absolute = path.join(__dirname, '../api', file), localRequire = createRequire(absolute);
  const context = { require: name => overrides[name] || localRequire(name), console, URL, exports: {} };
  vm.runInNewContext(fs.readFileSync(absolute, 'utf8').replace('export default async function handler', 'exports.handler = async function handler'), context);
  return context.exports.handler;
}
async function invoke(fn, body) {
  let status, result;
  await fn({ method: 'POST', body }, { status(s) { status = s; return this; }, json(r) { result = r; return this; } });
  return { status, result };
}
test('/extract rendered payload needs no AI; batch caption contract remains compatible', async () => {
  let caption;
  const api = handler('extract.js', { '../lib/claude': { claudeExtractRecipe: async t => { caption = t; return { ...good }; } } });
  const rendered = await invoke(api, { url, jsonld: [JSON.stringify(ld)] });
  assert.equal(rendered.status, 200); assert.equal(rendered.result.source, 'website'); assert.equal(caption, undefined);
  const batch = await invoke(api, { caption: 'A sufficiently long caption with ingredients and method.', sourceURL: url });
  assert.equal(batch.status, 200); assert.equal(batch.result.source, 'caption'); assert.equal(batch.result.recipe.sourceURL, url); assert.match(caption, /sufficiently/);
  assert.equal((await invoke(api, { url: 'file:///private', jsonld: [] })).status, 400);
  assert.equal((await invoke(api, { url, jsonld: [{}] })).status, 400);
  assert.equal((await invoke(api, { url, text: 'a'.repeat(1500001) })).status, 413);
});
test('Instagram and TikTok caption/audio/linked website ordering stays intact', async () => {
  for (const host of ['instagram.com', 'tiktok.com']) for (const tier of ['caption', 'audio', 'website']) {
    const calls = [];
    const api = handler('import.js', {
      '../lib/platforms': { platformFor: () => ({ name: host, fetchData: async () => ({ caption: tier === 'caption' ? 'long caption that contains the full recipe contents' : 'short', videoUrl: tier === 'audio' ? 'https://video.example/a.mp4' : null, thumbnailUrl: 'https://example.com/photo.jpg' }) }) },
      '../lib/claude': { claudeExtractRecipe: async () => { calls.push('claude'); return { ...good }; } },
      '../lib/whisper': { transcribeMedia: async () => { calls.push('audio'); return 'a sufficiently long transcript of recipe instructions'; } },
      '../lib/cobalt': { fetchCobaltMedia: async () => null },
      '../lib/http': { extractURLsFromCaption: () => tier === 'website' ? [url] : [] },
      '../lib/scraper': { scrapeRecipeFromURL: async () => { calls.push('website'); return { recipe: { ...good }, method: 'jsonld' }; } },
      '../lib/unsplash': { searchFoodPhoto: async () => null },
    });
    const response = await invoke(api, { url: `https://${host}/post` });
    assert.equal(response.status, 200); assert.equal(response.result.source, tier);
    assert.deepEqual(calls, tier === 'caption' ? ['claude'] : tier === 'audio' ? ['audio', 'claude'] : ['website']);
  }
});

test('microdata image arrays choose the largest regardless of markup order', () => {
  const html = fixture('microdata.html').replace('<p itemprop="description">', '<img itemprop="image" src="/tiny.jpg" width="120" height="80"><p itemprop="description">');
  assert.equal(parseStructuredPage({ url, html }).imageURL, 'https://example.com/soup.jpg');
  assert.equal(bestImage([{ url: '/small.jpg', width: 300, height: 300 }, '/photo-1600.jpg'], url), 'https://example.com/photo-1600.jpg');
});

test('private host guard does not reject public domains starting with fc or fd', async () => {
  let fetched = 0;
  const api = handler('import.js', {
    '../lib/platforms': { platformFor: () => null },
    '../lib/scraper': { scrapeRecipeFromURL: async () => { fetched++; return { recipe: { ...good }, imageURL: 'https://example.com/p.jpg' }; } },
  });
  for (const host of ['fcooking.example', 'fdfood.example']) assert.equal((await invoke(api, { url: `https://${host}/recipe` })).status, 200);
  for (const host of ['localhost', '127.0.0.1', '[fc00::1]', '[::1]', '192.168.1.1']) assert.equal((await invoke(api, { url: `https://${host}/recipe` })).status, 400);
  assert.equal(fetched, 2);
});
