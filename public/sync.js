// Talking to the server, plus the singing computer's own local state.
(function () {
  const room = new URLSearchParams(location.search).get("room") || "main";
  const api = `/api/state?room=${encodeURIComponent(room)}`;
  const q = room === "main" ? "" : `?room=${encodeURIComponent(room)}`;

  // ---------- edited songs ----------
  // Songs edited on the operator page are saved on the server and kept here too,
  // so they load straight away (and with no internet). They replace songs.js.
  const fileSongs = JSON.stringify(window.SONGS || []);
  const songsKey = `madlibs:songs:${room}`;
  let songsV = 0;
  try {
    const saved = JSON.parse(localStorage.getItem(songsKey) || "null");
    if (saved && Array.isArray(saved.songs) && saved.songs.length) { window.SONGS = saved.songs; songsV = saved.v; }
  } catch {}
  let fetchingSongs = false;
  async function syncSongs(v) {
    if (fetchingSongs) return;
    fetchingSongs = true;
    try {
      const r = await fetch(api + "&songs=1", { cache: "no-store" });
      const s = await r.json();
      if (s.songsV && Array.isArray(s.songs)) localStorage.setItem(songsKey, JSON.stringify({ v: s.songsV, songs: s.songs }));
      else localStorage.removeItem(songsKey);
      songsV = s.songsV || 0;
      updateReady = true;
      reloadWhenFree();
    } catch {}
    fetchingSongs = false;
  }

  // ---------- server ----------
  const remote = { answers: {}, answersV: 0, manual: {}, manualV: null, live: null, liveV: 0, online: false, storage: "", lastOk: 0 };
  // Remember the last answers we got, so a reload with no internet still has them.
  const lastKey = `madlibs:remote:${room}`;
  try { Object.assign(remote, JSON.parse(localStorage.getItem(lastKey) || "{}"), { online: false }); } catch {}
  const listeners = [];
  const pollListeners = []; // called after every poll, even if nothing changed
  let pollMs = 1000;

  if ("serviceWorker" in navigator && location.protocol === "https:") {
    navigator.serviceWorker.register("/sw.js").catch(() => {});
  }

  // ---------- how often to ask the server ----------
  // live:   every second or so, while anything is going on (someone typing or
  //         pressing keys here, a phone connected, or a change in the last 2 minutes)
  // idle:   every 15 seconds once it's been quiet for 2 minutes
  // paused: not at all while the page is hidden (a locked phone, a tab in the
  //         background). Never in the Mac app: its output has to keep up.
  // Pages open in the same browser (like the Mac app's two pages, or the operator
  // page and the output window) share one connection: one asks, the others listen.
  const IDLE_MS = 15000, QUIET_MS = 120000, PHONE_FRESH = 30;
  const leadKey = `madlibs:lead:${room}`, actKey = `madlibs:active:${room}`, countKey = `madlibs:checks:${room}`;
  const pageId = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
  const share = "BroadcastChannel" in window ? new BroadcastChannel(`madlibs:share:${room}`) : null;
  let lastChange = Date.now(), mode = "live", leading = false, pollTimer = null, polling = false, started = false;
  const isHidden = () => document.hidden && !window.MADLIBS_APP;
  const lastActive = () => Math.max(Number(localStorage.getItem(actKey)) || 0, lastChange);
  function wantMode() {
    if (isHidden()) return "paused";
    const self = window.Sync && window.Sync.selfId;
    const phone = (remote.phones || []).some((p) => p.id !== self && p.ago < PHONE_FRESH);
    return phone || Date.now() - lastActive() < QUIET_MS ? "live" : "idle";
  }
  function otherLeader() {
    try {
      const l = JSON.parse(localStorage.getItem(leadKey) || "null");
      return l && l.id !== pageId && Date.now() - l.t < 3500 ? l : null;
    } catch { return null; }
  }
  // Checks made in the last hour by this browser, in one-minute buckets.
  function countCheck() {
    try {
      const m = Math.floor(Date.now() / 60000), c = JSON.parse(localStorage.getItem(countKey) || "{}");
      c[m] = (c[m] || 0) + 1;
      for (const k in c) if (Number(k) < m - 60) delete c[k];
      localStorage.setItem(countKey, JSON.stringify(c));
    } catch {}
  }
  function checksLastHour() {
    try {
      const m = Math.floor(Date.now() / 60000), c = JSON.parse(localStorage.getItem(countKey) || "{}");
      return Object.entries(c).reduce((n, [k, v]) => n + (Number(k) >= m - 59 ? v : 0), 0);
    } catch { return 0; }
  }

  async function cycle() {
    if (!started) return;
    clearTimeout(pollTimer);
    mode = wantMode();
    const other = otherLeader();
    leading = mode !== "paused" && !(other && other.id < pageId);
    if (leading) {
      localStorage.setItem(leadKey, JSON.stringify({ id: pageId, t: Date.now() }));
      await poll();
      mode = wantMode();
    }
    // A listening page just checks every second that someone is still asking.
    pollTimer = setTimeout(cycle, !leading ? 1000 : mode === "idle" ? IDLE_MS : pollMs);
  }
  // Keep the claim fresh between checks, so an idle page stays the one asking.
  setInterval(() => { if (leading && !isHidden()) localStorage.setItem(leadKey, JSON.stringify({ id: pageId, t: Date.now() })); }, 1000);
  // Something happened here: back to live straight away.
  let lastTouch = 0;
  function touch() {
    const now = Date.now();
    if (now - lastTouch < 2000) return;
    lastTouch = now;
    const wasQuiet = now - lastActive() >= QUIET_MS;
    localStorage.setItem(actKey, String(now));
    if (wasQuiet) { share && share.postMessage({ wake: true }); if (leading) cycle(); }
  }
  ["keydown", "pointerdown", "input"].forEach((ev) => addEventListener(ev, touch, true));
  document.addEventListener("visibilitychange", () => { if (!document.hidden) { touch(); cycle(); } });

  async function poll() {
    if (polling) return;
    polling = true;
    let s = null;
    try {
      const r = await fetch(api, { cache: "no-store" });
      if (r.ok) s = await r.json();
    } catch {}
    polling = false;
    countCheck();
    share && share.postMessage({ s });
    apply(s);
  }
  if (share) share.onmessage = (e) => {
    if (e.data.wake) { if (leading) cycle(); return; }
    if (!leading) apply(e.data.s);
  };

  function apply(s) {
    if (s) {
      const changed = s.answersV !== remote.answersV || s.liveV !== remote.liveV || s.manualV !== remote.manualV || !remote.online;
      const keep = remote.manual;
      Object.assign(remote, s, { online: true, lastOk: Date.now() });
      if (!s.manual) { remote.manual = {}; remote.manualV = null; }   // a server without manual entries yet
      else if (s.manualV < sentV) remote.manual = keep;                // an answer from before our last send
      if ((s.songsV || 0) !== songsV) syncSongs();
      pollListeners.forEach((f) => f(remote));
      if (changed) {
        lastChange = Date.now();
        localStorage.setItem(lastKey, JSON.stringify({ answers: remote.answers, answersV: remote.answersV, manual: remote.manual, manualV: remote.manualV }));
        listeners.forEach((f) => f(remote));
      }
    } else {
      const was = remote.online;
      remote.online = false;
      if (was) listeners.forEach((f) => f(remote));
      pollListeners.forEach((f) => f(remote));
    }
  }

  // The indicator (#syncInfo, if the page has one), kept up to date.
  setInterval(() => {
    const el = document.getElementById("syncInfo");
    if (!el || !started) return;
    const i = syncInfo();
    el.className = "sync " + i.mode;
    el.textContent = `${i.text} · ${i.checksLastHour} in the last hour`;
  }, 1000);

  // For the indicator: what this page is doing about the server.
  function syncInfo() {
    const every = mode === "idle" ? IDLE_MS : pollMs;
    return {
      mode: mode === "paused" ? "paused" : leading ? mode : "shared",
      every,
      checksLastHour: checksLastHour(),
      text: mode === "paused" ? "Paused while hidden"
        : !leading ? "Sharing another window's connection"
        : mode === "idle" ? `Idle: checking every ${every / 1000} s`
        : `Live: checking every ${(every / 1000).toFixed(every % 1000 ? 1 : 0)} s`,
    };
  }

  // A small box asking for a PIN, with the typing hidden (prompt() can't hide it).
  // Resolves to what was typed, or null if cancelled.
  function askPin(label) {
    return new Promise((resolve) => {
      const back = document.createElement("div");
      back.style.cssText = "position:fixed;inset:0;z-index:100;background:rgba(0,0,0,.6);display:flex;align-items:center;justify-content:center;padding:16px";
      const form = document.createElement("form");
      form.style.cssText = "background:#151842;color:#f3f3fb;border:1px solid #2c3170;border-radius:14px;padding:18px;width:100%;max-width:320px;font:16px system-ui,-apple-system,sans-serif";
      const title = document.createElement("div");
      title.textContent = label;
      title.style.cssText = "font-weight:600;margin-bottom:10px";
      const input = document.createElement("input");
      input.type = "password";
      input.autocomplete = "off";
      input.style.cssText = "width:100%;box-sizing:border-box;padding:10px 12px;border-radius:10px;border:1px solid #2c3170;background:#0a0c26;color:#f3f3fb;font:inherit";
      const row = document.createElement("div");
      row.style.cssText = "display:flex;gap:8px;justify-content:flex-end;margin-top:12px";
      const cancel = document.createElement("button");
      cancel.type = "button"; cancel.textContent = "Cancel";
      cancel.style.cssText = "background:none;border:1px solid #2c3170;color:#a3a7d0;border-radius:8px;padding:8px 14px;cursor:pointer;font:inherit";
      const ok = document.createElement("button");
      ok.type = "submit"; ok.textContent = "OK";
      ok.style.cssText = "background:#fd9a2d;border:0;color:#1a1000;border-radius:8px;padding:8px 18px;font-weight:700;cursor:pointer;font:inherit";
      row.append(cancel, ok);
      form.append(title, input, row);
      back.appendChild(form);
      const done = (value) => { back.remove(); resolve(value); };
      form.onsubmit = (e) => { e.preventDefault(); done(input.value); };
      cancel.onclick = () => done(null);
      form.addEventListener("keydown", (e) => { e.stopPropagation(); if (e.key === "Escape") done(null); });
      document.body.appendChild(back);
      input.focus();
    });
  }

  // Save edited songs (or null to go back to the originals). Asks for the edit PIN.
  let editPin = localStorage.getItem("madlibs:editpin") || "";
  async function saveSongs(songs) {
    for (let tries = 0; tries < 3; tries++) {
      let r;
      try {
        r = await fetch(api, {
          method: "POST",
          headers: { "Content-Type": "application/json", "x-leader-pin": pin, "x-edit-pin": editPin },
          body: JSON.stringify({ songs }),
        });
      } catch { return "Couldn't reach the server. Check the internet and try again."; }
      if (r.ok) {
        // Use the new songs here straight away.
        const { v } = await r.json().catch(() => ({}));
        if (songs) localStorage.setItem(songsKey, JSON.stringify({ v, songs }));
        else localStorage.removeItem(songsKey);
        return "";
      }
      const msg = (await r.json().catch(() => ({}))).error || `Error ${r.status}`;
      if (r.status !== 401) return msg;
      const askFor = /edit/i.test(msg) ? "Edit PIN:" : "PIN:";
      const entered = await askPin(askFor);
      if (entered == null) return "Not saved.";
      if (askFor === "Edit PIN:") { editPin = entered; localStorage.setItem("madlibs:editpin", editPin); }
      else { pin = entered; localStorage.setItem("madlibs:pin", pin); }
    }
    return "Wrong PIN.";
  }

  let pin = localStorage.getItem("madlibs:pin") || "";
  // Sends to the server. Returns the server's version number, or 0 if it failed.
  async function send(body, canAsk) {
    try {
      const r = await fetch(api, {
        method: "POST",
        headers: { "Content-Type": "application/json", "x-leader-pin": pin },
        body: JSON.stringify(body),
      });
      if (r.status === 401 && canAsk) {
        pin = (await askPin("PIN:")) || "";
        localStorage.setItem("madlibs:pin", pin);
        return send(body, false);
      }
      if (!r.ok) return 0;
      return (await r.json().catch(() => ({}))).v || 1;
    } catch {
      return 0;
    }
  }
  const post = async (body, canAsk) => !!(await send(body, canAsk));

  // ---------- the singing computer's own state ----------
  // Kept in this browser (localStorage) and shared between its windows,
  // so the output keeps working even if the internet drops.
  const localKey = `madlibs:local:${room}`;
  const chan = "BroadcastChannel" in window ? new BroadcastChannel(localKey) : null;
  const localListeners = [];
  function readLocal() {
    try {
      return Object.assign({ song: "deck", index: 0, blank: false, manual: {} }, JSON.parse(localStorage.getItem(localKey) || "{}"));
    } catch {
      return { song: "deck", index: 0, blank: false, manual: {} };
    }
  }
  let local = readLocal();
  function setLocal(patch) {
    local = Object.assign({}, local, patch);
    localStorage.setItem(localKey, JSON.stringify(local));
    chan && chan.postMessage(local);
    localListeners.forEach((f) => f(local));
  }
  // ---------- manual entries ----------
  // Typed by the operator. Kept here first (so they work with no internet), then
  // sent to the server so every screen, phone and ProP slide uses them too.
  // local.pending: typed here, not on the server yet. local.manual: this computer's
  // own copy, only used until the server has been reached.
  const isOperator = /^\/operator/.test(location.pathname);
  if (isOperator && !local.pending) {
    // From before manual entries went to the server: send the ones on this computer.
    const pending = {};
    for (const [song, list] of Object.entries(local.manual || {}))
      (list || []).forEach((v, i) => { if (String(v || "").trim()) pending[`${song}:${i}`] = v; });
    local.pending = pending;
    localStorage.setItem(localKey, JSON.stringify(local));
  }
  let sentV = 0;
  // The manual entries for a song: unsent ones here first, then the server's.
  function manualFor(songId) {
    const fromServer = remote.manualV != null && remote.manual ? remote.manual[songId] : null;
    const out = (fromServer || local.manual[songId] || []).slice();
    for (const [k, v] of Object.entries(local.pending || {})) {
      const [song, i] = k.split(":");
      if (song === songId) out[Number(i)] = v;
    }
    for (let i = 0; i < out.length; i++) out[i] = out[i] || "";
    return out;
  }
  function setManual(song, values) {   // values: { index: text }
    const list = (local.manual[song] || []).slice();
    const pending = Object.assign({}, local.pending);
    for (const [i, v] of Object.entries(values)) { list[Number(i)] = v; pending[`${song}:${i}`] = v; }
    setLocal({ manual: Object.assign({}, local.manual, { [song]: list }), pending });
    clearTimeout(flushTimer);
    flushTimer = setTimeout(flushManual, 300);
  }
  let flushTimer, flushing = false;
  async function flushManual() {
    clearTimeout(flushTimer);
    const batch = Object.assign({}, local.pending);
    if (flushing || !Object.keys(batch).length) return;
    flushing = true;
    const v = await send({ manual: batch }, true);
    flushing = false;
    if (!v) { flushTimer = setTimeout(flushManual, 3000); return; }
    sentV = Math.max(sentV, v);
    if (remote.manualV == null) remote.manualV = 0;
    const pending = Object.assign({}, local.pending);
    for (const [k, val] of Object.entries(batch)) {
      const [song, i] = k.split(":");
      (remote.manual[song] ||= [])[Number(i)] = val;
      if (pending[k] === val) delete pending[k];
    }
    setLocal({ pending });
    if (Object.keys(pending).length) flushTimer = setTimeout(flushManual, 300);
  }
  if (isOperator) setTimeout(flushManual, 1500);   // anything left from before a reload or with no internet

  function onExternal(next) { local = next; localListeners.forEach((f) => f(local)); }
  chan && (chan.onmessage = (e) => onExternal(e.data));
  addEventListener("storage", (e) => { if (e.key === localKey) onExternal(readLocal()); });

  // The answer shown on screen: a manual entry wins, otherwise the worship leader's.
  function answersFor(songId) {
    const fromWL = remote.answers[songId] || [];
    const manual = manualFor(songId);
    const n = Math.max(fromWL.length, manual.length);
    const out = [];
    for (let i = 0; i < n; i++) out.push(String(manual[i] || "").trim() || fromWL[i] || "");
    return out;
  }

  // Move the singing slides. Used by the operator page and the output window.
  function go(song, index, blank = false) {
    const s = SONGS.find((x) => x.id === song) || SONGS[0];
    const max = buildSlides(s).length - 1;
    setLocal({ song: s.id, index: Math.max(0, Math.min(max, index)), blank });
    post({ live: { song: s.id, index: local.index, blank } }, false); // best effort, lets the WL follow along
  }
  const step = (d) => (local.blank ? go(local.song, local.index) : go(local.song, local.index + d));

  // Clickers send PageDown/PageUp or arrows.
  function bindKeys() {
    document.addEventListener("keydown", (e) => {
      if (e.target.tagName === "INPUT" || e.target.tagName === "TEXTAREA" || e.metaKey || e.ctrlKey) return;
      if (window.Sync.keysOff && window.Sync.keysOff()) return;
      const k = e.key;
      if (["ArrowRight", "ArrowDown", "PageDown", " ", "Enter"].includes(k)) { e.preventDefault(); step(1); }
      else if (["ArrowLeft", "ArrowUp", "PageUp", "Backspace"].includes(k)) { e.preventDefault(); step(-1); }
      else if (k === "b" || k === "B" || k === ".") { e.preventDefault(); go(local.song, local.index, !local.blank); }
      else if (/^[1-9]$/.test(k) && SONGS[Number(k) - 1]) go(SONGS[Number(k) - 1].id, 0);
    });
  }

  // ---------- new deploy check ----------
  // If the songs change on the server (a new deploy), reload so every phone and
  // the operator ask the same prompts. A page can set Sync.busy to hold the
  // reload while someone is typing or a lyric is on screen.
  let updateReady = false;
  async function checkUpdate() {
    if (!updateReady) {
      try {
        const res = await fetch("/songs.js", { cache: "no-store" });
        if (!res.ok) return;
        const w = {};
        new Function("window", await res.text())(w);
        if (Array.isArray(w.SONGS) && JSON.stringify(w.SONGS) !== fileSongs) updateReady = true;
      } catch { return; }
    }
    reloadWhenFree();
  }
  function reloadWhenFree() {
    if (!updateReady) return;
    if (window.Sync.busy && window.Sync.busy()) return setTimeout(reloadWhenFree, 2000);
    location.reload();
  }
  setInterval(() => { if (!isHidden()) checkUpdate(); }, 60000);
  document.addEventListener("visibilitychange", () => { if (!document.hidden) checkUpdate(); });
  setTimeout(checkUpdate, 3000);

  window.Sync = {
    room, q, remote, post, go, step, bindKeys, answersFor, saveSongs, askPin, setManual, manualFor,
    get manualWaiting() { return Object.keys(local.pending || {}).length; },
    get fileSongs() { return JSON.parse(fileSongs); },
    get local() { return local; },
    setLocal,
    onRemote: (f) => listeners.push(f),
    onPoll: (f) => pollListeners.push(f),
    onLocal: (f) => localListeners.push(f),
    start(ms) { pollMs = ms || 1000; started = true; cycle(); },
    syncInfo,
    selfId: null,
  };
})();
