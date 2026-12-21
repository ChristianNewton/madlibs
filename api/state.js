// Shared state between the worship leader phones and the singing computer.
// GET  /api/state?room=main  -> { answers, answersV, live, liveV }
// POST /api/state?room=main  body { set: { "deck:0": "beach ball", ... } } and/or { live }
//      (send header x-leader-pin if LEADER_PIN is set)
//
// Each answer is saved on its own ("song:prompt number"), so two phones typing
// at once can't overwrite each other: a phone only ever sends the boxes it changed.
// live: which slide the singing computer is showing, so the leaders can follow along.
// manual: { "deck:0": "beach ball" } typed by the operator under Manual entry. Used
//   instead of the worship leader's answer, on every screen. "" clears one. GET returns
//   manual: { deck: [...] } and manualV.
// presence: { id, name, song, filled } sent by each phone every few seconds, so the
//   operator can see which phones are connected. Returned as phones: [{ ..., ago }].
//
// songs: edited songs from the operator page, or null to go back to songs.js.
//   Needs header x-edit-pin matching EDIT_PIN; with no EDIT_PIN set, editing is off.
//   Kept in its own key with no expiry. GET returns songsV, and the songs too with &songs=1.
//
// Storage: one Redis hash per room in Upstash Redis (Vercel Marketplace sets
// KV_REST_API_URL / KV_REST_API_TOKEN or UPSTASH_REDIS_REST_URL / UPSTASH_REDIS_REST_TOKEN).
// Without it, state is kept in memory, which only works for local testing.

const URL_ = process.env.KV_REST_API_URL || process.env.UPSTASH_REDIS_REST_URL;
const TOKEN = process.env.KV_REST_API_TOKEN || process.env.UPSTASH_REDIS_REST_TOKEN;
const PIN = process.env.LEADER_PIN || "";
const EDIT_PIN = process.env.EDIT_PIN || "";
const TTL = 172800; // keep a room for 2 days
const memory = globalThis.__madlibs || (globalThis.__madlibs = {});

async function redis(path, body) {
  const r = await fetch(URL_ + path, {
    method: "POST",
    headers: { Authorization: `Bearer ${TOKEN}`, "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  if (!r.ok) throw new Error(`Redis ${r.status}`);
  return r.json();
}

// All fields of the room's hash as an object.
async function readRoom(key) {
  if (!URL_) return { ...(memory[key] || {}) };
  const flat = (await redis("", ["HGETALL", key])).result || [];
  if (!Array.isArray(flat)) return flat || {};
  const out = {};
  for (let i = 0; i < flat.length; i += 2) out[flat[i]] = flat[i + 1];
  return out;
}

// Set some fields of the room's hash, leaving every other field alone.
// keepAlive: also push back the room's expiry (not needed for a phone check-in,
// which saves a command on the most frequent write).
async function writeRoom(key, fields, keepAlive = true) {
  if (!URL_) { memory[key] = Object.assign(memory[key] || {}, fields); return; }
  const pairs = Object.entries(fields).flat();
  if (!keepAlive) { await redis("", ["HSET", key, ...pairs]); return; }
  await redis("/pipeline", [["HSET", key, ...pairs], ["EXPIRE", key, TTL]]);
}

const validField = (k) => /^[a-z0-9-]{1,20}:\d{1,3}$/.test(k);

// Edited songs: { v, songs } as JSON in madlibs:{room}:songs.
async function readSongs(key) {
  if (!URL_) return memory[key] || null;
  const raw = (await redis("", ["GET", key])).result;
  try { return raw ? JSON.parse(raw) : null; } catch { return null; }
}
async function writeSongs(key, value) {
  if (!URL_) { memory[key] = value; return; }
  await redis("", value ? ["SET", key, JSON.stringify(value)] : ["DEL", key]);
}

// Check edited songs and keep only the expected shape. Returns null if anything is off.
function cleanSongs(list) {
  if (!Array.isArray(list) || !list.length || list.length > 12) return null;
  const ids = new Set();
  const str = (x, n) => (typeof x === "string" ? x.slice(0, n) : null);
  const out = [];
  for (const song of list) {
    if (!song || typeof song !== "object") return null;
    const id = str(song.id, 20), title = str(song.title, 80);
    if (!id || !/^[a-z0-9-]{1,20}$/.test(id) || ids.has(id) || !title) return null;
    ids.add(id);
    if (!Array.isArray(song.prompts) || !Array.isArray(song.lyrics)) return null;
    if (song.prompts.length > 40 || !song.lyrics.length || song.lyrics.length > 80) return null;
    const prompts = song.prompts.map((p) => str(p, 200));
    const lyrics = song.lyrics.map((l) => str(l, 400));
    if (prompts.includes(null) || lyrics.includes(null)) return null;
    out.push({ id, title, prompts, lyrics });
  }
  return out;
}

module.exports = async (req, res) => {
  res.setHeader("Cache-Control", "no-store");
  const room = String(req.query.room || "main").replace(/[^a-z0-9-]/gi, "").slice(0, 40) || "main";
  const key = `madlibs:${room}`;
  const songsKey = `${key}:songs`;
  try {
    if (req.method === "GET") {
      // One read for everything: the edited songs' version is kept in the room too
      // (_sv), so the songs themselves are only read when asked for (&songs=1).
      const h = await readRoom(key);
      let songsV = h._sv != null ? Number(h._sv) || 0 : null;
      let edited = null;
      if (req.query.songs || songsV == null) {
        edited = await readSongs(songsKey);
        if (songsV == null) {   // a room from before _sv: note it once
          songsV = edited ? edited.v : 0;
          await writeRoom(key, { _sv: String(songsV) });
        }
      }
      const answers = {};
      for (const [k, v] of Object.entries(h)) {
        if (!validField(k)) continue;
        const [song, i] = k.split(":");
        (answers[song] ||= [])[Number(i)] = v;
      }
      const manual = {};
      for (const [k, v] of Object.entries(h)) {
        if (!k.startsWith("_m:") || !validField(k.slice(3))) continue;
        const [song, i] = k.slice(3).split(":");
        (manual[song] ||= [])[Number(i)] = v;
      }
      // Fill gaps so the lists are plain arrays of strings.
      for (const list of [...Object.values(answers), ...Object.values(manual)]) for (let i = 0; i < list.length; i++) if (list[i] == null) list[i] = "";
      // Phones that checked in during the last 10 minutes, newest first.
      const now = Date.now();
      const phones = [];
      for (const [k, v] of Object.entries(h)) {
        if (!k.startsWith("_p:")) continue;
        try {
          const p = JSON.parse(v);
          const ago = Math.max(0, Math.round((now - p.t) / 1000));
          if (ago < 600) phones.push({ id: k.slice(3), name: p.name || "", song: p.song || "", filled: p.filled || 0, ago });
        } catch {}
      }
      phones.sort((a, b) => a.ago - b.ago);
      let live = null;
      try { live = h._live ? JSON.parse(h._live) : null; } catch {}
      return res.status(200).json({
        answers,
        answersV: Number(h._v || 0),
        manual,
        manualV: Number(h._mv || 0),
        live,
        liveV: Number(h._lv || 0),
        phones,
        serverTime: now,
        storage: URL_ ? "redis" : "memory",
        pinRequired: !!PIN,
        songsV,
        songs: req.query.songs ? (edited ? edited.songs : null) : undefined,
        editing: !!EDIT_PIN,
      });
    }

    if (req.method === "POST") {
      if (PIN && req.headers["x-leader-pin"] !== PIN) return res.status(401).json({ error: "Wrong PIN" });
      let body = req.body;
      if (typeof body === "string") body = JSON.parse(body || "{}");
      body = body || {};
      if (JSON.stringify(body).length > 100000) return res.status(413).json({ error: "Too large" });

      const v = Date.now();
      if ("songs" in body) {
        if (!EDIT_PIN) return res.status(403).json({ error: "Song editing is off. Set EDIT_PIN in Vercel to turn it on." });
        if (req.headers["x-edit-pin"] !== EDIT_PIN) return res.status(401).json({ error: "Wrong edit PIN" });
        if (body.songs === null) { await writeSongs(songsKey, null); await writeRoom(key, { _sv: "0" }); }
        else {
          const songs = cleanSongs(body.songs);
          if (!songs) return res.status(400).json({ error: "Those songs don't look right" });
          await writeSongs(songsKey, { v, songs });
          await writeRoom(key, { _sv: String(v) });
        }
      }
      const fields = {};
      if (body.set && typeof body.set === "object") {
        for (const [k, val] of Object.entries(body.set)) {
          if (validField(k)) fields[k] = String(val ?? "").slice(0, 200);
        }
      }
      // Older pages sent every answer at once. Only take the filled-in ones, so a
      // phone with an old or empty copy can never wipe out someone else's answers.
      if (body.answers && typeof body.answers === "object") {
        for (const [song, list] of Object.entries(body.answers)) {
          if (!Array.isArray(list)) continue;
          list.forEach((val, i) => {
            const k = `${song}:${i}`;
            if (validField(k) && String(val || "").trim()) fields[k] = String(val).slice(0, 200);
          });
        }
      }
      if (Object.keys(fields).length) fields._v = String(v);
      if (body.manual && typeof body.manual === "object") {
        let any = false;
        for (const [k, val] of Object.entries(body.manual)) {
          if (validField(k)) { fields[`_m:${k}`] = String(val ?? "").slice(0, 200); any = true; }
        }
        if (any) fields._mv = String(v);
      }
      const p = body.presence;
      if (p && typeof p === "object" && /^[a-z0-9]{4,16}$/.test(String(p.id || ""))) {
        fields[`_p:${p.id}`] = JSON.stringify({
          name: String(p.name || "").slice(0, 30),
          song: String(p.song || "").slice(0, 20),
          filled: Math.max(0, Math.min(99, Number(p.filled) || 0)),
          t: v,
        });
      }
      if ("live" in body) { fields._live = JSON.stringify(body.live || null); fields._lv = String(v); }
      // A phone's check-in alone doesn't need to push back the room's expiry.
      const onlyPresence = Object.keys(fields).every((k) => k.startsWith("_p:"));
      if (Object.keys(fields).length) await writeRoom(key, fields, !onlyPresence);
      return res.status(200).json({ ok: true, v });
    }

    res.setHeader("Allow", "GET, POST");
    return res.status(405).end();
  } catch (e) {
    return res.status(500).json({ error: String(e.message || e) });
  }
};
