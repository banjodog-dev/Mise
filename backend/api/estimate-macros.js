/**
 * api/estimate-macros.js — estimate per-serving macros for a recipe via Claude.
 *
 * POST { title, description?, servings, ingredients: [{ name, quantity, unit }] }
 *      → { macrosPerServing: { calories, protein, carbs, fat, source } }
 *
 * Uses Claude's tool_use feature with a forced tool_choice so the response is
 * guaranteed to match the schema — no JSON parsing of free-form text.
 */

const CLAUDE_API_URL = 'https://api.anthropic.com/v1/messages';
const MODEL = 'claude-sonnet-4-6';

const SYSTEM_PROMPT = `You estimate per-serving macros for recipes.

Submit your answer by calling the submit_macros tool.

Rules:
- If the description explicitly states all four per-serving values (calories, protein, carbs, fat), set source="parsed" and use those numbers verbatim.
- Otherwise, estimate per-serving macros from the ingredients and servings using standard nutrition data. Set source="estimated".
- All values must be non-negative. Protein/carbs/fat are in grams.`;

const MACROS_TOOL = {
  name: 'submit_macros',
  description: 'Submit per-serving macros for the recipe.',
  input_schema: {
    type: 'object',
    properties: {
      calories: { type: 'number', description: 'kcal per serving' },
      protein: { type: 'number', description: 'grams of protein per serving' },
      carbs: { type: 'number', description: 'grams of carbohydrates per serving' },
      fat: { type: 'number', description: 'grams of fat per serving' },
      source: {
        type: 'string',
        enum: ['parsed', 'estimated'],
        description: '"parsed" if extracted verbatim from the description; "estimated" if calculated from ingredients.',
      },
    },
    required: ['calories', 'protein', 'carbs', 'fat', 'source'],
  },
};

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  if (!process.env.ANTHROPIC_API_KEY) {
    return res.status(500).json({ error: 'ANTHROPIC_API_KEY not configured' });
  }

  const { title, description, servings, ingredients } = req.body || {};
  if (!title || !servings || !Array.isArray(ingredients) || ingredients.length === 0) {
    return res.status(400).json({ error: 'Missing required fields: title, servings, ingredients' });
  }

  const userPrompt = `Recipe: ${title}
Servings: ${servings}
${description ? `Description: ${description}\n` : ''}Ingredients:
${ingredients.map(i => `- ${i.quantity} ${i.unit} ${i.name}`).join('\n')}`;

  try {
    const claudeRes = await fetch(CLAUDE_API_URL, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'x-api-key': process.env.ANTHROPIC_API_KEY,
        'anthropic-version': '2023-06-01',
      },
      body: JSON.stringify({
        model: MODEL,
        max_tokens: 1024,
        system: SYSTEM_PROMPT,
        tools: [MACROS_TOOL],
        tool_choice: { type: 'tool', name: 'submit_macros' },
        messages: [{ role: 'user', content: userPrompt }],
      }),
      signal: AbortSignal.timeout(30000),
    });

    if (!claudeRes.ok) {
      const body = await claudeRes.text();
      return res.status(502).json({ error: `Claude API error ${claudeRes.status}: ${body}` });
    }

    const data = await claudeRes.json();
    console.log('[estimate-macros] Claude raw content:', JSON.stringify(data.content));
    const toolUse = data.content?.find(c => c.type === 'tool_use' && c.name === 'submit_macros');
    if (!toolUse?.input) {
      console.error('[estimate-macros] No tool_use in response:', JSON.stringify(data));
      return res.status(502).json({ error: 'Claude did not return macros.' });
    }

    const payload = { macrosPerServing: toolUse.input };
    console.log('[estimate-macros] Sending to client:', JSON.stringify(payload));
    return res.status(200).json(payload);
  } catch (err) {
    return res.status(500).json({ error: err.message });
  }
}
