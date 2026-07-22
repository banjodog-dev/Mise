/**
 * api/suggest-tags.js — label existing recipes with short tags.
 *
 * POST { recipes: [{ id, title, description?, ingredients?: [string] }] }
 *      → { results: [{ id, tags: [string] }] }
 *
 * Backfills tags for recipes that were imported before tagging existed, working
 * from their stored title/description/ingredients rather than the original
 * caption. Uses Claude tool_use with a forced tool so the response matches the
 * schema, and retries transient throttling the same way the import path does.
 */

const { normalizeTags } = require('../lib/claude');

const CLAUDE_API_URL = 'https://api.anthropic.com/v1/messages';
const MODEL = 'claude-sonnet-4-6';
const MAX_RECIPES = 25;
const MAX_ATTEMPTS = 3;
const BACKOFF_BASE_MS = 600;
const BACKOFF_MAX_MS = 5000;

const SYSTEM_PROMPT = `You label recipes with short tags. You are given a list of recipes (each with an id, title, optional description, and key ingredients). Return tags for every recipe by calling the submit_tags tool.

Tag rules:
- Give each recipe 1-5 short, lowercase tags describing its prep style, dietary attributes, cuisine, or occasion. Prefer this vocabulary when it fits: "meal prep", "high protein", "freezer-friendly", "one pot", "quick", "vegetarian", "vegan", "gluten-free", "dairy-free", "low carb", "budget", "comfort food", "spicy", "healthy", "breakfast", "dessert", "air fryer", "creami".
- Apply "meal prep" only when the recipe is explicitly framed for batch-cooking or making ahead — not merely because a dish happens to store or reheat well. When in doubt, leave it off.
- Apply "air fryer" when the recipe is cooked in an air fryer, and "creami" when it is made with a Ninja Creami machine (typically protein ice creams, sorbets, gelatos, or milkshakes). Only apply these when the appliance is clearly used.
- Use lowercase only. Only invent a tag outside the vocabulary above when none of those fit.
- Return an empty array for a recipe if no tag clearly applies. Include every recipe id exactly once.`;

const TAGS_TOOL = {
  name: 'submit_tags',
  description: 'Submit a list of tags for each recipe.',
  input_schema: {
    type: 'object',
    properties: {
      results: {
        type: 'array',
        description: 'One entry per input recipe, in any order.',
        items: {
          type: 'object',
          properties: {
            id: { type: 'string', description: "the recipe's id, exactly as given" },
            tags: {
              type: 'array',
              items: { type: 'string' },
              description: '1-5 lowercase tags, or empty if none apply',
            },
          },
          required: ['id', 'tags'],
        },
      },
    },
    required: ['results'],
  },
};

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function backoffDelay(attempt) {
  const base = Math.min(BACKOFF_BASE_MS * 2 ** (attempt - 1), BACKOFF_MAX_MS);
  return Math.round(base / 2 + Math.random() * (base / 2));
}

async function callClaudeWithRetry(body) {
  let lastErr;
  for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt++) {
    const isLast = attempt === MAX_ATTEMPTS;
    try {
      const res = await fetch(CLAUDE_API_URL, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'x-api-key': process.env.ANTHROPIC_API_KEY,
          'anthropic-version': '2023-06-01',
        },
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(30000),
      });
      if ((res.status === 429 || res.status >= 500) && !isLast) {
        const delay = backoffDelay(attempt);
        console.warn(`[suggest-tags] HTTP ${res.status}; retrying in ${delay}ms (attempt ${attempt}/${MAX_ATTEMPTS})`);
        await sleep(delay);
        continue;
      }
      return res;
    } catch (err) {
      lastErr = err;
      if (isLast) throw err;
      const delay = backoffDelay(attempt);
      console.warn(`[suggest-tags] ${err.message}; retrying in ${delay}ms (attempt ${attempt}/${MAX_ATTEMPTS})`);
      await sleep(delay);
    }
  }
  throw lastErr;
}

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  if (!process.env.ANTHROPIC_API_KEY) {
    return res.status(500).json({ error: 'ANTHROPIC_API_KEY not configured' });
  }

  const { recipes } = req.body || {};
  if (!Array.isArray(recipes) || recipes.length === 0) {
    return res.status(400).json({ error: 'Missing required field: recipes' });
  }
  if (recipes.length > MAX_RECIPES) {
    return res.status(400).json({ error: `Too many recipes; send at most ${MAX_RECIPES} per request` });
  }

  // Only the fields the model needs, and only recipes with a usable id+title.
  const safe = recipes
    .filter((r) => r && typeof r.id === 'string' && typeof r.title === 'string')
    .map((r) => ({
      id: r.id,
      title: r.title,
      description: typeof r.description === 'string' ? r.description : null,
      ingredients: Array.isArray(r.ingredients)
        ? r.ingredients.filter((i) => typeof i === 'string').slice(0, 30)
        : [],
    }));

  if (safe.length === 0) {
    return res.status(400).json({ error: 'No recipes with a valid id and title' });
  }

  const userPrompt = `Tag these recipes:\n\n${safe
    .map((r) => {
      const parts = [`id: ${r.id}`, `title: ${r.title}`];
      if (r.description) parts.push(`description: ${r.description}`);
      if (r.ingredients.length) parts.push(`ingredients: ${r.ingredients.join(', ')}`);
      return parts.join('\n');
    })
    .join('\n\n')}`;

  try {
    const claudeRes = await callClaudeWithRetry({
      model: MODEL,
      max_tokens: 2048,
      system: SYSTEM_PROMPT,
      tools: [TAGS_TOOL],
      tool_choice: { type: 'tool', name: 'submit_tags' },
      messages: [{ role: 'user', content: userPrompt }],
    });

    if (!claudeRes.ok) {
      const body = await claudeRes.text();
      return res.status(502).json({ error: `Claude API error ${claudeRes.status}: ${body}` });
    }

    const data = await claudeRes.json();
    const toolUse = data.content?.find((c) => c.type === 'tool_use' && c.name === 'submit_tags');
    if (!Array.isArray(toolUse?.input?.results)) {
      console.error('[suggest-tags] No tool_use in response:', JSON.stringify(data));
      return res.status(502).json({ error: 'Claude did not return tags.' });
    }

    // Map model output back onto the requested ids, normalising each tag list
    // and silently dropping any id the model invented.
    const validIDs = new Set(safe.map((r) => r.id));
    const byID = new Map();
    for (const entry of toolUse.input.results) {
      if (entry && validIDs.has(entry.id)) {
        byID.set(entry.id, normalizeTags(entry.tags));
      }
    }
    const results = safe.map((r) => ({ id: r.id, tags: byID.get(r.id) ?? [] }));

    return res.status(200).json({ results });
  } catch (err) {
    return res.status(500).json({ error: err.message });
  }
}
