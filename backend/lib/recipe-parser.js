/** Deterministic schema.org parsing shared by fetched and rendered pages. */
const cheerio = require('cheerio');
const { decodeHTML } = require('entities');

function cleanText(value) {
  if (value == null) return '';
  const $ = cheerio.load(String(value), null, false);
  $('script,style,noscript,template,[hidden],[aria-hidden="true"]').remove();
  $('br').replaceWith('\n');
  $('p,li,div,h1,h2,h3,h4').append('\n');
  return decodeHTML($.root().text()).replace(/[^\S\n]+/g, ' ').replace(/ *\n */g, '\n').replace(/\n{3,}/g, '\n\n').trim();
}
const list = value => value == null ? [] : Array.isArray(value) ? value : [value];
const schemaType = (node, type) => list(node?.['@type']).some(t => String(t).split(/[/:#]/).pop() === type);

function findRecipes(jsonld) {
  const out = [], nodes = [], ids = new Map();
  function visit(node) {
    if (!node || typeof node !== 'object') return;
    if (Array.isArray(node)) return node.forEach(visit);
    nodes.push(node);
    if (node['@id'] && Object.keys(node).length > 1) ids.set(node['@id'], node);
    Object.values(node).forEach(visit);
  }
  for (let value of list(jsonld)) {
    if (typeof value === 'string') {
      try { value = JSON.parse(value.trim()); }
      catch { try { value = JSON.parse(decodeHTML(value.trim())); } catch { continue; } }
    }
    visit(value);
  }
  function resolve(node, seen = new Set()) {
    if (!node || typeof node !== 'object') return node;
    if (Array.isArray(node)) return node.map(n => resolve(n, seen));
    if (node['@id'] && ids.has(node['@id']) && !seen.has(node['@id'])) {
      seen = new Set(seen).add(node['@id']);
      node = { ...ids.get(node['@id']), ...node };
    }
    return Object.fromEntries(Object.entries(node).map(([k, v]) => [k, k === '@id' ? v : resolve(v, seen)]));
  }
  for (const node of nodes) if (schemaType(node, 'Recipe')) out.push(resolve(node));
  return out;
}

function flattenInstructions(node, section = null, out = []) {
  for (const item of list(node)) {
    if (typeof item === 'string') {
      // HTML lists/paragraphs and newline-separated instructions remain individual steps.
      cleanText(item).split(/\n+/).filter(Boolean).forEach(text => out.push({ text, section }));
    } else if (item && typeof item === 'object') {
      if (item.itemListElement || item.steps) {
        flattenInstructions(item.itemListElement || item.steps, cleanText(item.name) || section, out);
      } else if (item.item) {
        flattenInstructions(item.item, section, out);
      } else {
        const text = cleanText(item.text || item.name);
        if (text) out.push({ text, section });
      }
    }
  }
  return out;
}

function durationMinutes(raw) {
  if (typeof raw === 'number') return raw;
  const match = String(raw || '').match(/^P(?:(\d+(?:\.\d+)?)W)?(?:(\d+(?:\.\d+)?)D)?(?:T(?:(\d+(?:\.\d+)?)H)?(?:(\d+(?:\.\d+)?)M)?(?:(\d+(?:\.\d+)?)S)?)?$/i);
  return match ? Math.ceil((+match[1] || 0) * 10080 + (+match[2] || 0) * 1440 + (+match[3] || 0) * 60 + (+match[4] || 0) + (+match[5] || 0) / 60) : null;
}

function servings(raw) {
  for (const value of list(raw)) {
    const n = parseFloat(String(value).match(/\d+(?:\.\d+)?/)?.[0]);
    if (n > 0) return Math.max(1, Math.round(n));
  }
  return 2;
}

function imageCandidates(raw) {
  return list(raw).flatMap(item => {
    if (typeof item === 'string') return [{ url: item, size: imageSizeHint(item) }];
    if (!item || typeof item !== 'object') return [];
    return list(item.contentUrl || item.url || item.image).filter(u => typeof u === 'string').map(url => ({
      url, size: (+item.width?.value || +item.width || 0) * (+item.height?.value || +item.height || +item.width?.value || +item.width || 1) || imageSizeHint(url),
    }));
  });
}
function imageSizeHint(url) {
  const sizes = [...url.matchAll(/(?:[-_/]x?|[?&](?:w|width)=)(\d{3,5})(?=[x./&_-]|$)/gi)].map(m => +m[1]);
  return Math.max(0, ...sizes) ** 2;
}
function bestImage(raw, baseURL) {
  for (const { url } of imageCandidates(raw).sort((a, b) => b.size - a.size)) {
    try {
      const parsed = new URL(decodeHTML(url), baseURL);
      if (['http:', 'https:'].includes(parsed.protocol)) return parsed.href;
    } catch { /* try the next image */ }
  }
  return null;
}

const fractions = { '¼': ' 1/4', '½': ' 1/2', '¾': ' 3/4', '⅓': ' 1/3', '⅔': ' 2/3', '⅛': ' 1/8', '⅜': ' 3/8', '⅝': ' 5/8', '⅞': ' 7/8' };
function ingredient(raw, section = null) {
  const original = cleanText(typeof raw === 'string' ? raw : raw?.text || raw?.name);
  // Keep unfamiliar quantity wording in the name rather than losing it.
  let text = original.replace(/[¼½¾⅓⅔⅛⅜⅝⅞]/g, c => fractions[c]).trim();
  const match = text.match(/^(\d+\s+\d+\/\d+|\d+\/\d+|\d+(?:\.\d+)?)(?:\s*[-–]\s*\d+(?:\.\d+)?)?\s*/);
  let quantity = 0, unit = '', name = original;
  if (match) {
    quantity = match[1].split(/\s+/).reduce((sum, n) => sum + (n.includes('/') ? n.split('/').reduce((a, b) => a / b) : +n), 0);
    text = text.slice(match[0].length);
    const u = text.match(/^(kg|mg|g|ml|l|tsp|tbsp|teaspoons?|tablespoons?|cups?|ounces?|oz|pounds?|lbs?|cloves?|pinch(?:es)?|cans?|tins?|bunch(?:es)?|slices?)\b\.?\s*/i);
    if (u) { unit = u[1]; text = text.slice(u[0].length); }
    name = text || original;
    // Preserve ranges, which the app's numeric quantity cannot express.
    if (/[-–]/.test(match[0])) return { name: original, quantity: 0, unit: '', section };
  }
  return { name, quantity, unit, section };
}

function usableRecipe(recipe) {
  return !!(recipe && typeof recipe.title === 'string' && recipe.title.trim() &&
    Array.isArray(recipe.ingredients) && recipe.ingredients.some(i => i.name?.trim()) &&
    Array.isArray(recipe.steps) && recipe.steps.some(s => (typeof s === 'string' ? s : s.text)?.trim()));
}

function schemaToRecipe(item, url) {
  const prepTimeMinutes = durationMinutes(item.prepTime), cookTimeMinutes = durationMinutes(item.cookTime);
  const totalTimeMinutes = durationMinutes(item.totalTime) || ((prepTimeMinutes || cookTimeMinutes) ? (prepTimeMinutes || 0) + (cookTimeMinutes || 0) : null);
  const times = [[prepTimeMinutes, 'Prep'], [cookTimeMinutes, 'Cook'], [totalTimeMinutes, 'Total']].filter(([n]) => n > 0).map(([n, label]) => `${label}: ${n} min`);
  return {
    title: cleanText(item.name || item.headline), description: cleanText(item.description) || null,
    servings: servings(item.recipeYield), ingredients: list(item.recipeIngredient || item.ingredients).map(i => ingredient(i)).filter(i => i.name),
    steps: flattenInstructions(item.recipeInstructions),
    tags: list(item.recipeCategory).concat(list(item.recipeCuisine)).flatMap(t => cleanText(t).split(',')).map(t => t.trim().toLowerCase()).filter(Boolean).slice(0, 5),
    imageURL: bestImage(item.image, url), sourceURL: url, videoURL: null,
    prepTimeMinutes, cookTimeMinutes, totalTimeMinutes,
    // Recipe has no persisted time fields yet; retain these in the editable notes too.
    sourceNotes: times.join(' · ') || null, macrosPerServing: null,
  };
}

function domRecipes($, attribute, scopeAttribute) {
  const recipes = [];
  $(`[${scopeAttribute}]`).filter((_, el) => /(?:^|[\s/:#])Recipe(?:\s|$)/i.test($(el).attr(scopeAttribute))).each((_, root) => {
    const readScope = el => {
      const obj = { '@type': ($(el).attr(scopeAttribute) || '').split(/[/:#]/).pop() };
      $(el).find(`[${attribute}]`).each((_, child) => {
        // A nested scope owns its own properties, not the enclosing Recipe's.
        const owner = $(child).parent().closest(`[${scopeAttribute}]`)[0];
        if (owner !== el) return;
        const nested = $(child).attr(scopeAttribute);
        const value = nested ? readScope(child) : $(child).attr('content') ?? $(child).attr('resource') ?? $(child).attr('datetime') ??
          ($(child).is('img,source') ? $(child).attr('src') : $(child).is('a,link') ? $(child).attr('href') : null) ?? $(child).html();
        for (const prop of ($(child).attr(attribute) || '').split(/\s+/).filter(Boolean)) {
          const key = prop.split(/[/:#]/).pop();
          const propertyValue = key === 'image' && $(child).is('img')
            ? { url: value, width: $(child).attr('width'), height: $(child).attr('height') } : value;
          obj[key] = obj[key] == null ? propertyValue : list(obj[key]).concat([propertyValue]);
        }
      });
      return obj;
    };
    recipes.push(readScope(root));
  });
  return recipes;
}

function parseStructuredPage({ url, html = '', jsonld = [] }) {
  const $ = cheerio.load(html);
  const scripts = $('script').filter((_, el) => ($(el).attr('type') || '').toLowerCase().split(';')[0].trim() === 'application/ld+json').map((_, el) => $(el).text()).get();
  const candidates = [
    ...findRecipes([...list(jsonld), ...scripts]).map(item => ({ item, method: 'jsonld' })),
    ...domRecipes($, 'itemprop', 'itemtype').map(item => ({ item, method: 'microdata' })),
    ...domRecipes($, 'property', 'typeof').map(item => ({ item, method: 'rdfa' })),
  ];
  const og = $('meta[property="og:image"],meta[name="twitter:image"]').map((_, el) => $(el).attr('content')).get();
  for (const { item, method } of candidates) {
    const recipe = schemaToRecipe(item, url);
    if (usableRecipe(recipe)) {
      recipe.imageURL ||= bestImage(og, url);
      return { recipe, method, imageURL: recipe.imageURL };
    }
  }
  return null;
}

function visibleText(html) {
  const $ = cheerio.load(html);
  $('script,style,noscript,template,svg,nav,header,footer,aside,form,[hidden],[aria-hidden="true"],[style*="display:none"],[style*="display: none"]').remove();
  const main = $('main,article,[role="main"]').first();
  return cleanText(main.length ? main.html() : $('body').html()).slice(0, 24000);
}

module.exports = { cleanText, list, findRecipes, flattenInstructions, durationMinutes, servings, bestImage, ingredient, usableRecipe, schemaToRecipe, parseStructuredPage, visibleText };
