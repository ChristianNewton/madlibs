// Shared state between the worship leader page and the singing computer.
// GET  /api/state?room=main  -> { answers, answersV, live, liveV }
// POST /api/state?room=main  body { answers } and/or { live }
//      (send header x-leader-pin if LEADER_PIN is set)
//
// answers: what the worship leader typed, by song: { deck: ["beach ball", ...], ... }
// live:    which slide the singing computer is showing, so the leader can follow along.
//
// Storage: Upstash Redis (add it from the Vercel Marketplace; it sets
// KV_REST_API_URL / KV_REST_API_TOKEN or UPSTASH_REDIS_REST_URL / UPSTASH_REDIS_REST_TOKEN).
// Without it, state is kept in memory, which only works for local testing.

const URL_ = process.env.KV_REST_API_URL || process.env.UPSTASH_REDIS_REST_URL;
const TOKEN = process.env.KV_REST_API_TOKEN || process.env.UPSTASH_REDIS_REST_TOKEN;
const PIN = process.env.LEADER_PIN || "";
const TTL = 172800; // keep a room for 2 days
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

async function save(key, value) {
  if (!URL_) { memory[key] = value; return; }
  await redis(["SET", key, JSON.stringify(value), "EX", TTL]);
}

module.exports = async (req, res) => {
  res.setHeader("Cache-Control", "no-store");
  const room = String(req.query.room || "main").replace(/[^a-z0-9-]/gi, "").slice(0, 40) || "main";
  const aKey = `madlibs:${room}:answers`;
  const lKey = `madlibs:${room}:live`;
  try {
    if (req.method === "GET") {
      // One MGET instead of two GETs: the pages poll about once a second.
      const [a, l] = URL_
        ? (await redis(["MGET", aKey, lKey])).map((raw) => (raw ? JSON.parse(raw) : null))
        : [memory[aKey] || null, memory[lKey] || null];
      return res.status(200).json({
        answers: (a && a.answers) || {},
        answersV: (a && a.v) || 0,
        live: (l && l.live) || null,
        liveV: (l && l.v) || 0,
        storage: URL_ ? "redis" : "memory",
        pinRequired: !!PIN,
      });
    }
    if (req.method === "POST") {
      if (PIN && req.headers["x-leader-pin"] !== PIN) return res.status(401).json({ error: "Wrong PIN" });
      let body = req.body;
      if (typeof body === "string") body = JSON.parse(body || "{}");
      if (JSON.stringify(body || {}).length > 50000) return res.status(413).json({ error: "Too large" });
      const v = Date.now();
      const jobs = [];
      if (body && body.answers && typeof body.answers === "object") jobs.push(save(aKey, { answers: body.answers, v }));
      if (body && "live" in body) jobs.push(save(lKey, { live: body.live || null, v }));
      await Promise.all(jobs);
      return res.status(200).json({ ok: true, v });
    }
    res.setHeader("Allow", "GET, POST");
    return res.status(405).end();
  } catch (e) {
    return res.status(500).json({ error: String(e.message || e) });
  }
};
