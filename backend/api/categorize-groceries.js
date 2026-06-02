/**
 * api/categorize-groceries.js — sort grocery items into supermarket sections.
 *
 * POST { items: ["milk", "flour", ...] }
 *      → { items: [{ name, section }, ...] }
 *
 * Uses Claude's tool_use with a forced tool_choice so the response is
 * guaranteed to match the schema — no JSON parsing of free-form text.
 */

const CLAUDE_API_URL = 'https://api.anthropic.com/v1/messages';
const MODEL = 'claude-sonnet-4-6';

const SECTIONS = [
  'Produce',
  'Dairy & Eggs',
  'Meat & Seafood',
  'Bakery',
  'Pantry',
  'Frozen',
  'Beverages',
  'Household',
  'Other',
];

const SYSTEM_PROMPT = `You sort grocery items into supermarket sections.

Submit your answer by calling the submit_categories tool.

Rules:
- Assign every item exactly one section from the allowed list.
- Echo each item's name back exactly as it was given.
- Use "Other" only when no other section reasonably fits.`;

const CATEGORIZE_TOOL = {
  name: 'submit_categories',
  description: 'Submit a supermarket section for each grocery item.',
  input_schema: {
    type: 'object',
    properties: {
      items: {
        type: 'array',
        description: 'One entry per input item, in any order.',
        items: {
          type: 'object',
          properties: {
            name: { type: 'string', description: 'the grocery item, exactly as given' },
            section: { type: 'string', enum: SECTIONS, description: 'the supermarket section' },
          },
          required: ['name', 'section'],
        },
      },
    },
    required: ['items'],
  },
};

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  if (!process.env.ANTHROPIC_API_KEY) {
    return res.status(500).json({ error: 'ANTHROPIC_API_KEY not configured' });
  }

  const { items } = req.body || {};
  if (!Array.isArray(items) || items.length === 0) {
    return res.status(400).json({ error: 'Missing required field: items' });
  }

  const userPrompt = `Sort these grocery items into supermarket sections:\n${items
    .map(i => `- ${i}`)
    .join('\n')}`;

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
        max_tokens: 2048,
        system: SYSTEM_PROMPT,
        tools: [CATEGORIZE_TOOL],
        tool_choice: { type: 'tool', name: 'submit_categories' },
        messages: [{ role: 'user', content: userPrompt }],
      }),
      signal: AbortSignal.timeout(30000),
    });

    if (!claudeRes.ok) {
      const body = await claudeRes.text();
      return res.status(502).json({ error: `Claude API error ${claudeRes.status}: ${body}` });
    }

    const data = await claudeRes.json();
    const toolUse = data.content?.find(c => c.type === 'tool_use' && c.name === 'submit_categories');
    if (!Array.isArray(toolUse?.input?.items)) {
      console.error('[categorize-groceries] No tool_use in response:', JSON.stringify(data));
      return res.status(502).json({ error: 'Claude did not return categories.' });
    }

    return res.status(200).json({ items: toolUse.input.items });
  } catch (err) {
    return res.status(500).json({ error: err.message });
  }
}
