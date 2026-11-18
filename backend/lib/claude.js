/**
 * claude.js — extract structured recipe data from unstructured text via Claude API.
 */

const CLAUDE_API_URL = 'https://api.anthropic.com/v1/messages';
const MODEL = 'claude-sonnet-4-6';

const SYSTEM_PROMPT = `You are a recipe extraction assistant. Given unstructured text (social media caption, transcription, or webpage body), extract a structured recipe.

Return ONLY valid JSON matching this schema (no markdown, no explanation):
{
  "title": "string",
  "description": "string or null",
  "servings": number,
  "ingredients": [
    { "name": "string", "quantity": number, "unit": "string", "section": "string or null" }
  ],
  "steps": [
    { "text": "string", "section": "string or null" }
  ],
  "tags": ["string"],
  "sourceNotes": "string or null",
  "macrosPerServing": {
    "calories": number,
    "protein": number,
    "carbs": number,
    "fat": number,
    "source": "parsed" | "estimated"
  } | null
}

Rules:
- If quantity is unclear, estimate a reasonable amount.
- Units should be standardised (Tbsp, tsp, cup, oz, g, ml, etc.).
- If you cannot find a recipe in the text, return { "error": "no recipe found" }.
- Do not hallucinate ingredients or steps not mentioned in the text.

Ingredient rules:
- Each ingredient must be a single food item. If the source applies one amount to several items (e.g. "0.5 tsp EACH: salt, onion powder, garlic powder" or "1 tsp each of cumin and paprika"), expand it into a separate ingredient per item, each carrying that same quantity and unit.
- If an ingredient states the same amount in two units (e.g. "1.4 lbs / 640g chicken thighs" or "2 oz / 60g sun-dried tomatoes"), choose ONE unit and quantity for the structured fields — never leave the alternate measurement in the name.
- "name" is the food item itself ("olive oil", "chicken thighs", "red onion"); "quantity" and "unit" are numbers/units only and must not appear in the name.

Section rules (component grouping for ingredients and steps):
- Set "section" when the source recipe delimits components. Headings can appear in several styles, all of which count:
  - With a trailing colon — "For the dressing:", "Filling:", "Sauce:"
  - As a bare line of text without punctuation — "For the chicken", "Dressing", "Optional Toppings"
  - As inline phrasing at the start of a step paragraph — "For the sauce, blend the tofu…" marks that step as section "Sauce"; "For the chicken, heat a pan…" marks that step as "Chicken".
- Normalise the section value to Title Case and strip any leading "For the " ("For the dressing" → "Dressing", "FILLING" → "Filling", "Optional Toppings" stays "Optional Toppings").
- Apply the same section value to every ingredient/step under that heading until the next heading.
- When the same component appears in both lists, use the SAME label in ingredients and steps (e.g. both "Dressing"), so the UI can group them visually.
- If at least one explicit section exists AND a cluster of items sits between sections with no heading of its own, give that cluster a reasonable inferred label that fits the dish (e.g. a block of vegetables between "Chicken" and "Dressing" → "Salad" or "Vegetables"). Do not leave items as section: null when other items in the same recipe have sections — pick a sensible label so the UI doesn't show a half-grouped state.
- If the recipe is a single dish with one flat list and no headings of any style, leave section as null on every item. Do NOT invent sections that the source did not mark.

Tag rules (for "tags"):
- Provide 1-5 short, lowercase tags describing the recipe's prep style, dietary attributes, cuisine, or occasion. Prefer this vocabulary when it fits: "meal prep", "high protein", "freezer-friendly", "one pot", "quick", "vegetarian", "vegan", "gluten-free", "dairy-free", "low carb", "budget", "comfort food", "spicy", "healthy", "breakfast", "dessert", "air fryer", "creami".
- Apply "meal prep" only when the recipe is explicitly framed for batch-cooking or making ahead — not merely because a dish happens to store or reheat well. When in doubt, leave it off.
- Apply "air fryer" when the recipe is cooked in an air fryer, and "creami" when it is made with a Ninja Creami machine (typically protein ice creams, sorbets, gelatos, or milkshakes). Only apply these when the appliance is clearly used.
- Use lowercase only. Only invent a tag outside the vocabulary above when none of those fit the dish.
- Omit tags you are unsure about rather than guessing. Return an empty array if none clearly apply.

Macros rules (for "macrosPerServing"):
- If the text explicitly states per-serving macros (e.g. "320 cal, 28g protein, 15g carbs, 18g fat per serving"), extract those numbers verbatim and set source to "parsed". All four values (calories, protein, carbs, fat) are required — if any are missing from the text, fall through to estimation instead.
- Otherwise, estimate per-serving macros based on the ingredients and servings count. Use standard nutrition data. Set source to "estimated".
- All numbers must be non-negative. Protein/carbs/fat are in grams.
- Only return null for macrosPerServing if there are no usable ingredients (e.g. extraction was too sparse to estimate).`;

/**
 * @param {string} text - raw caption, transcription, or page body
 * @returns {object} parsed recipe JSON or throws
 */
async function claudeExtractRecipe(text) {
  if (!process.env.ANTHROPIC_API_KEY) {
    throw new Error('ANTHROPIC_API_KEY environment variable not set');
  }

  const res = await fetch(CLAUDE_API_URL, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'x-api-key': process.env.ANTHROPIC_API_KEY,
      'anthropic-version': '2023-06-01',
    },
    body: JSON.stringify({
      model: MODEL,
      max_tokens: 4096,
      system: SYSTEM_PROMPT,
      messages: [
        { role: 'user', content: `Extract the recipe from this text:\n\n${text.slice(0, 24000)}` },
      ],
    }),
    signal: AbortSignal.timeout(30000),
  });

  if (!res.ok) {
    const body = await res.text();
    throw new Error(`Claude API error ${res.status}: ${body}`);
  }

  const data = await res.json();
  const content = data.content?.[0]?.text;
  if (!content) throw new Error('Empty response from Claude');

  const parsed = JSON.parse(extractJSON(content));
  if (parsed.error) throw new Error(`Claude: ${parsed.error}`);
  if (!require('./recipe-parser').usableRecipe(parsed)) throw new Error('No usable recipe in extraction');
  parsed.tags = normalizeTags(parsed.tags);
  return parsed;
}

/**
 * Clean a model-supplied tag list: lowercase, trim, drop blanks/dupes, cap at 5.
 * Keeps the on-device vocabulary consistent ("Meal Prep" / "meal-prep" all
 * collapse) so tag filtering doesn't fragment across near-identical labels.
 */
function normalizeTags(raw) {
  if (!Array.isArray(raw)) return [];
  const seen = new Set();
  const out = [];
  for (const value of raw) {
    if (typeof value !== 'string') continue;
    const tag = value.trim().toLowerCase().replace(/\s+/g, ' ');
    if (!tag || seen.has(tag)) continue;
    seen.add(tag);
    out.push(tag);
    if (out.length >= 5) break;
  }
  return out;
}

/**
 * Pull the first complete top-level JSON object out of a Claude response.
 * Tolerates markdown code fences, chatty preamble/trailer text, and the case
 * where Claude emits multiple JSON-looking blocks (e.g. a thinking block
 * followed by the actual answer). Uses brace-depth balancing so it stops at
 * the END of the first complete object instead of the last `}` in the string.
 * Respects string literals (so `}` inside a JSON string doesn't trip it).
 */
function extractJSON(text) {
  const stripped = text.replace(/```(?:json)?/g, '');
  const start = stripped.indexOf('{');
  if (start === -1) {
    throw new Error('No JSON object found in Claude response');
  }
  let depth = 0;
  let inString = false;
  let escape = false;
  for (let i = start; i < stripped.length; i++) {
    const ch = stripped[i];
    if (escape) { escape = false; continue; }
    if (ch === '\\') { escape = true; continue; }
    if (ch === '"') { inString = !inString; continue; }
    if (inString) continue;
    if (ch === '{') depth++;
    else if (ch === '}') {
      depth--;
      if (depth === 0) return stripped.slice(start, i + 1);
    }
  }
  throw new Error('Unbalanced JSON in Claude response');
}

module.exports = { claudeExtractRecipe, extractJSON, normalizeTags };
