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
  const remote = { answers: {}, answersV: 0, live: null, liveV: 0, online: false, storage: "", lastOk: 0 };
  // Remember the last answers we got, so a reload with no internet still has them.
  const lastKey = `madlibs:remote:${room}`;
  try { Object.assign(remote, JSON.parse(localStorage.getItem(lastKey) || "{}"), { online: false }); } catch {}
  const listeners = [];
  const pollListeners = []; // called after every poll, even if nothing changed
  let pollMs = 1000;

  if ("serviceWorker" in navigator && location.protocol === "https:") {
    navigator.serviceWorker.register("/sw.js").catch(() => {});
  }

  async function poll() {
    try {
      const r = await fetch(api, { cache: "no-store" });
      if (!r.ok) throw new Error(r.status);
      const s = await r.json();
      const changed = s.answersV !== remote.answersV || s.liveV !== remote.liveV || !remote.online;
      Object.assign(remote, s, { online: true, lastOk: Date.now() });
      if ((s.songsV || 0) !== songsV) syncSongs();
      pollListeners.forEach((f) => f(remote));
      if (changed) {
        localStorage.setItem(lastKey, JSON.stringify({ answers: remote.answers, answersV: remote.answersV }));
        listeners.forEach((f) => f(remote));
      }
    } catch {
      const was = remote.online;
      remote.online = false;
      if (was) listeners.forEach((f) => f(remote));
      pollListeners.forEach((f) => f(remote));
    }
    setTimeout(poll, pollMs);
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
  async function post(body, canAsk) {
    try {
      const r = await fetch(api, {
        method: "POST",
        headers: { "Content-Type": "application/json", "x-leader-pin": pin },
        body: JSON.stringify(body),
      });
      if (r.status === 401 && canAsk) {
        pin = (await askPin("PIN:")) || "";
        localStorage.setItem("madlibs:pin", pin);
        return post(body, false);
      }
      return r.ok;
    } catch {
      return false;
    }
  }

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
  function onExternal(next) { local = next; localListeners.forEach((f) => f(local)); }
  chan && (chan.onmessage = (e) => onExternal(e.data));
  addEventListener("storage", (e) => { if (e.key === localKey) onExternal(readLocal()); });

  // The answer shown on screen: a manual entry wins, otherwise the worship leader's.
  function answersFor(songId) {
    const fromWL = remote.answers[songId] || [];
    const manual = local.manual[songId] || [];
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
  setInterval(checkUpdate, 20000);
  document.addEventListener("visibilitychange", () => { if (!document.hidden) checkUpdate(); });
  setTimeout(checkUpdate, 3000);

  window.Sync = {
    room, q, remote, post, go, step, bindKeys, answersFor, saveSongs, askPin,
    get fileSongs() { return JSON.parse(fileSongs); },
    get local() { return local; },
    setLocal,
    onRemote: (f) => listeners.push(f),
    onPoll: (f) => pollListeners.push(f),
    onLocal: (f) => localListeners.push(f),
    start(ms) { pollMs = ms || 1000; poll(); },
  };
})();
