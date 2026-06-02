/**
 * api/pick-image.js — choose the best recipe photo from candidate video frames.
 *
 * POST { images: [base64Jpeg, ...] } → { index }
 *
 * Uses Claude's vision + tool_use to pick the frame that best shows the
 * finished dish. Falls back to the last frame if the model returns nothing
 * usable (cooking reels usually end on the plated dish).
 */

const CLAUDE_API_URL = 'https://api.anthropic.com/v1/messages';
const MODEL = 'claude-haiku-4-5';

const SYSTEM_PROMPT = `You are choosing the best photo for a recipe from frames of a cooking video.

Submit your answer by calling the submit_choice tool.

Pick the frame that best shows the FINISHED, plated dish: appetising, in focus,
well-lit, with the food front and centre. Strongly avoid frames showing a
person or hands mid-action, raw or unprepared ingredients, title cards or text
overlays, or a messy in-progress pan. If no frame shows a finished dish, choose
the most appetising, clearest food shot available.`;

const CHOICE_TOOL = {
  name: 'submit_choice',
  description: 'Submit the index of the best recipe photo.',
  input_schema: {
    type: 'object',
    properties: {
      index: { type: 'integer', description: 'zero-based index of the chosen frame' },
    },
    required: ['index'],
  },
};

export default async function handler(req, res) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  if (!process.env.ANTHROPIC_API_KEY) {
    return res.status(500).json({ error: 'ANTHROPIC_API_KEY not configured' });
  }

  const { images } = req.body || {};
  if (!Array.isArray(images) || images.length === 0) {
    return res.status(400).json({ error: 'Missing required field: images' });
  }

  // Interleave a label before each image so the model can refer to frames by index.
  const content = [];
  images.forEach((data, i) => {
    content.push({ type: 'text', text: `Frame ${i}:` });
    content.push({
      type: 'image',
      source: { type: 'base64', media_type: 'image/jpeg', data },
    });
  });
  content.push({ type: 'text', text: 'Call submit_choice with the index of the best photo.' });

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
        max_tokens: 256,
        system: SYSTEM_PROMPT,
        tools: [CHOICE_TOOL],
        tool_choice: { type: 'tool', name: 'submit_choice' },
        messages: [{ role: 'user', content }],
      }),
      signal: AbortSignal.timeout(30000),
    });

    if (!claudeRes.ok) {
      const body = await claudeRes.text();
      return res.status(502).json({ error: `Claude API error ${claudeRes.status}: ${body}` });
    }

    const data = await claudeRes.json();
    const toolUse = data.content?.find(c => c.type === 'tool_use' && c.name === 'submit_choice');
    let index = toolUse?.input?.index;
    if (typeof index !== 'number' || index < 0 || index >= images.length) {
      index = images.length - 1; // fallback: last frame
    }

    return res.status(200).json({ index });
  } catch (err) {
    return res.status(500).json({ error: err.message });
  }
}
