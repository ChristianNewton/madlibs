// Talking to the server, plus the singing computer's own local state.
(function () {
  const room = new URLSearchParams(location.search).get("room") || "main";
  const api = `/api/state?room=${encodeURIComponent(room)}`;
  const q = room === "main" ? "" : `?room=${encodeURIComponent(room)}`;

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

  let pin = localStorage.getItem("madlibs:pin") || "";
  async function post(body, askPin) {
    try {
      const r = await fetch(api, {
        method: "POST",
        headers: { "Content-Type": "application/json", "x-leader-pin": pin },
        body: JSON.stringify(body),
      });
      if (r.status === 401 && askPin) {
        pin = prompt("PIN:") || "";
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
  const loadedSongs = JSON.stringify(window.SONGS || []);
  let updateReady = false;
  async function checkUpdate() {
    if (!updateReady) {
      try {
        const res = await fetch("/songs.js", { cache: "no-store" });
        if (!res.ok) return;
        const w = {};
        new Function("window", await res.text())(w);
        if (Array.isArray(w.SONGS) && JSON.stringify(w.SONGS) !== loadedSongs) updateReady = true;
      } catch { return; }
    }
    if (updateReady && !(window.Sync.busy && window.Sync.busy())) location.reload();
  }
  setInterval(checkUpdate, 20000);
  document.addEventListener("visibilitychange", () => { if (!document.hidden) checkUpdate(); });
  setTimeout(checkUpdate, 3000);

  window.Sync = {
    room, q, remote, post, go, step, bindKeys, answersFor,
    get local() { return local; },
    setLocal,
    onRemote: (f) => listeners.push(f),
    onPoll: (f) => pollListeners.push(f),
    onLocal: (f) => localListeners.push(f),
    start(ms) { pollMs = ms || 1000; poll(); },
  };
})();
