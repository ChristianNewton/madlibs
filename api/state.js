// Shared state between the leader page and the big screen.
// GET  /api/state?room=main  -> { answers, live, v }
// POST /api/state?room=main  body { answers, live }  (header x-leader-pin if LEADER_PIN is set)
//
// Storage: Upstash Redis (add it from the Vercel Marketplace; it sets
// KV_REST_API_URL / KV_REST_API_TOKEN or UPSTASH_REDIS_REST_URL / UPSTASH_REDIS_REST_TOKEN).
// Without it, state is kept in memory, which only works for local testing.

const URL_ = process.env.KV_REST_API_URL || process.env.UPSTASH_REDIS_REST_URL;
const TOKEN = process.env.KV_REST_API_TOKEN || process.env.UPSTASH_REDIS_REST_TOKEN;
const PIN = process.env.LEADER_PIN || "";
const memory = globalThis.__madlibs || (globalThis.__madlibs = {});

async function redis(cmd) {
  const r = await fetch(URL_, {
    method: "POST",
    headers: { Authorization: `Bearer ${TOKEN}`, "Content-Type": "application/json" },
    body: JSON.stringify(cmd),
  });
  if (!r.ok) throw new Error(`Redis ${r.status}`);
  return (await r.json()).result;
}

async function load(key) {
  if (!URL_) return memory[key] || null;
  const raw = await redis(["GET", key]);
  return raw ? JSON.parse(raw) : null;
}

async function save(key, value) {
  if (!URL_) { memory[key] = value; return; }
  // Keep a room's state for 2 days.
  await redis(["SET", key, JSON.stringify(value), "EX", 172800]);
}

module.exports = async (req, res) => {
  res.setHeader("Cache-Control", "no-store");
  const room = String(req.query.room || "main").replace(/[^a-z0-9-]/gi, "").slice(0, 40) || "main";
  const key = `madlibs:${room}`;
  try {
    if (req.method === "GET") {
      const state = (await load(key)) || { answers: {}, live: null, v: 0 };
      return res.status(200).json({ ...state, storage: URL_ ? "redis" : "memory", pinRequired: !!PIN });
    }
    if (req.method === "POST") {
      if (PIN && req.headers["x-leader-pin"] !== PIN) return res.status(401).json({ error: "Wrong PIN" });
      let body = req.body;
      if (typeof body === "string") body = JSON.parse(body || "{}");
      const state = {
        answers: body.answers && typeof body.answers === "object" ? body.answers : {},
        live: body.live || null,
        v: Date.now(),
      };
      if (JSON.stringify(state).length > 50000) return res.status(413).json({ error: "Too large" });
      await save(key, state);
      return res.status(200).json({ ok: true, v: state.v });
    }
    res.setHeader("Allow", "GET, POST");
    return res.status(405).end();
  } catch (e) {
    return res.status(500).json({ error: String(e.message || e) });
  }
};
