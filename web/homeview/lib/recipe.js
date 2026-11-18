import { createHash } from 'node:crypto';
import { inflateRawSync } from 'node:zlib';
import { hostedImage, imageType } from './image.js';

export const BASE_URL = 'https://mise-homeview.vercel.app';
export const MAX_BODY = 2300000;
export const MAX_RECIPE = 128 * 1024;
export const MAX_JSON = 2 * 1024 * 1024;
export const CACHE_SECONDS = 31536000;
export const validID = id => typeof id === 'string' && id.length === 16 && /^[A-Za-z0-9_-]{16}$/.test(id);
export const pageURL = id => `${BASE_URL}/r/${id}`;

export class InputError extends Error {
  constructor(status = 400) { super('Invalid recipe'); this.status = status; }
}
const object = value => value && typeof value === 'object' && !Array.isArray(value);
function string(value, max) {
  if (typeof value !== 'string' || !value.trim() || value.length > max) throw new InputError();
  return value;
}

// Normalize to known keys in a fixed order before hashing/storing. Array order is significant.
export function validatePayload(value) {
  if (!object(value) || value.v !== 1 || !Number.isSafeInteger(value.s) || value.s < 1 || value.s > 1000000) throw new InputError();
  const payload = { v: 1, t: string(value.t, 1024), s: value.s };
  for (const [key, max] of [['d', 65536], ['i', 24576], ['u', 8192], ['pt', 64], ['ct', 64], ['tt', 64]]) {
    if (value[key] !== undefined) payload[key] = string(value[key], max);
  }
  for (const key of ['g', 'm']) {
    if (!Array.isArray(value[key]) || !value[key].length || value[key].length > 256) throw new InputError();
    let lines = 0;
    payload[key] = value[key].map(group => {
      if (!object(group) || !Array.isArray(group.x) || !group.x.length || (lines += group.x.length) > 2048) throw new InputError();
      const result = {};
      if (group.h !== undefined) result.h = string(group.h, 1024);
      result.x = group.x.map(line => string(line, 32768));
      return result;
    });
  }
  if (Buffer.byteLength(JSON.stringify(payload)) > MAX_JSON) throw new InputError(413);
  return payload;
}

export function decodePayload(encoded) {
  if (typeof encoded !== 'string' || !/^[A-Za-z0-9_-]+$/.test(encoded) || encoded.length > MAX_RECIPE || encoded.length % 4 === 1) throw new InputError();
  try {
    const compressed = Buffer.from(encoded, 'base64url');
    if (compressed.toString('base64url') !== encoded) throw new InputError();
    const bytes = inflateRawSync(compressed, { maxOutputLength: MAX_JSON });
    return validatePayload(JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)));
  } catch (error) {
    if (error instanceof InputError) throw error;
    throw new InputError();
  }
}
export function canonicalJSON(payload) { return JSON.stringify(validatePayload(payload)); }
export function recipeID(payload) { return createHash('sha256').update(canonicalJSON(payload)).digest('base64url').slice(0, 16); }

export function remoteURL(value, httpsOnly = false) {
  try {
    const url = new URL(value);
    return (httpsOnly ? url.protocol === 'https:' : ['http:', 'https:'].includes(url.protocol)) && !url.username && !url.password ? url.href : null;
  } catch { return null; }
}
const visibleImage = value => remoteURL(value, true) || (typeof value === 'string' && value.length <= 24576 && /^data:image\/jpeg;base64,[A-Za-z0-9+/]+={0,2}$/.test(value) ? value : null);
export const escapeHTML = value => String(value).replace(/[&<>"']/g, char => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[char]));

// Port of app.js/HomeViewLink.jsonLD: keep instructions flat, headings visible only.
export function jsonLD(payload, id, image) {
  const recipe = {
    '@context': 'https://schema.org', '@type': 'Recipe', name: payload.t,
    recipeYield: `${payload.s} servings`, recipeIngredient: payload.g.flatMap(group => group.x),
    recipeInstructions: payload.m.flatMap(group => group.x).map(text => ({ '@type': 'HowToStep', text })),
    url: pageURL(id)
  };
  for (const [key, target] of [['d', 'description'], ['pt', 'prepTime'], ['ct', 'cookTime'], ['tt', 'totalTime']]) {
    if (payload[key]) recipe[target] = payload[key];
  }
  if (image) recipe.image = [`${BASE_URL}/${hostedImage(image).path}`];
  else if (remoteURL(payload.i, true)) recipe.image = [remoteURL(payload.i, true)];
  if (remoteURL(payload.u)) recipe.isBasedOn = remoteURL(payload.u);
  return recipe;
}
function document(title, head, body) {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${escapeHTML(title)}</title><link rel="stylesheet" href="/style.css">${head}</head><body><main id="recipe">${body}</main></body></html>`;
}
function duration(value) {
  const match = /^P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$/.exec(value);
  return match ? match.slice(1).map((number, index) => number ? `${number} ${['days', 'hr', 'min', 'sec'][index]}` : '').filter(Boolean).join(' ') : value;
}
export function renderRecipe(value, id, hosted) {
  if (!validID(id)) throw new InputError();
  const p = validatePayload(value);
  if (hosted) hosted = hostedImage(hosted);
  const image = hosted ? `${BASE_URL}/${hosted.path}` : visibleImage(p.i);
  const source = remoteURL(p.u);
  const description = p.d || `Ingredients and method for ${p.t}. Serves ${p.s}.`;
  const data = JSON.stringify(jsonLD(p, id, hosted)).replace(/</g, '\\u003c');
  const metadataImage = hosted ? image : remoteURL(p.i, true);
  const head = `<meta name="description" content="${escapeHTML(description)}"><meta property="og:title" content="${escapeHTML(p.t)}">`
    + (metadataImage ? `<meta property="og:image" content="${escapeHTML(metadataImage)}"><meta name="twitter:card" content="summary_large_image">` : '')
    + (hosted ? `<meta property="og:image:width" content="${hosted.width}"><meta property="og:image:height" content="${hosted.height}"><meta property="og:image:type" content="${imageType(hosted.path)}">` : '')
    + `<link rel="canonical" href="${pageURL(id)}"><script type="application/ld+json" id="recipe-data">${data}</script>`;
  const times = [['pt', 'Prep'], ['ct', 'Cook'], ['tt', 'Total']].filter(([key]) => p[key]).map(([key, label]) => `${label}: ${duration(p[key])}`);
  const sections = [['g', 'Ingredients', 'ul'], ['m', 'Method', 'ol']].map(([key, title, tag]) =>
    `<section><h2>${title}</h2>${p[key].map(group => (group.h ? `<h3>${escapeHTML(group.h)}</h3>` : '')
      + `<${tag}>${group.x.map(line => `<li>${escapeHTML(line)}</li>`).join('')}</${tag}>`).join('')}</section>`).join('');
  const body = `<article>${image ? `<figure><img class="hero" src="${escapeHTML(image)}" alt="${escapeHTML(p.t)}" referrerpolicy="no-referrer"></figure>` : ''}`
    + `<h1>${escapeHTML(p.t)}</h1>${p.d ? `<p>${escapeHTML(p.d)}</p>` : ''}<p class="meta">Serves ${p.s}</p>`
    + (times.length ? `<p class="meta">${escapeHTML(times.join(' · '))}</p>` : '') + sections
    + (source ? `<footer><a href="${escapeHTML(source)}" rel="noreferrer">Source</a></footer>` : '') + '</article>';
  return document(p.t, head, body);
}
export const notFound = () => document('Recipe not found', '', '<h1>Recipe not found</h1><p>Send the recipe again from Mise.</p>');
