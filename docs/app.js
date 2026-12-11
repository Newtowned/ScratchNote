/* ScratchNote site: hero sequence, copy buttons, and the page's own ScratchNote (⌥N). */
(() => {
  "use strict";
  const reduced = matchMedia("(prefers-reduced-motion: reduce)").matches;
  const $ = (s, r = document) => r.querySelector(s);
  const $$ = (s, r = document) => [...r.querySelectorAll(s)];

  /* ---------- Toast ---------- */
  const toastEl = $("#toast");
  let toastTimer;
  function toast(msg) {
    toastEl.textContent = msg;
    toastEl.classList.add("show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.remove("show"), 1600);
  }

  /* ---------- Copy buttons ---------- */
  $$(".cmd").forEach((box) => {
    const btn = $(".copy", box);
    btn.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(box.dataset.copy);
        btn.textContent = "Copied";
        btn.classList.add("done");
        setTimeout(() => { btn.textContent = "Copy"; btn.classList.remove("done"); }, 1400);
      } catch {
        toast("Select the command and copy it with ⌘C");
      }
    });
  });

  /* ---------- Hero video pause ---------- */
  const video = $("#demo");
  const vbtn = $(".vid-toggle");
  if (reduced) { video.removeAttribute("autoplay"); video.pause(); vbtn.textContent = "Play"; vbtn.setAttribute("aria-pressed", "true"); }
  vbtn.addEventListener("click", () => {
    if (video.paused) { video.play(); vbtn.textContent = "Pause"; vbtn.setAttribute("aria-pressed", "false"); }
    else { video.pause(); vbtn.textContent = "Play"; vbtn.setAttribute("aria-pressed", "true"); }
  });

  /* ---------- Hero: the one orchestrated moment ----------
     The first ⌥N presses, "Write it down." types itself, the second ⌥N presses. */
  const keyGroups = $$(".headline .keys");
  function press(el, ms = 160) {
    el.classList.add("down");
    setTimeout(() => el.classList.remove("down"), ms);
  }
  if (!reduced) {
    const typed = $(".typed");
    const full = typed.dataset.text;
    typed.textContent = "​";
    typed.classList.add("typing");
    setTimeout(() => press(keyGroups[0]), 450);
    let i = 0;
    const step = () => {
      i++;
      typed.textContent = full.slice(0, i);
      if (i < full.length) setTimeout(step, 45 + Math.random() * 70);
      else setTimeout(() => { typed.classList.remove("typing"); press(keyGroups[1]); }, 380);
    };
    setTimeout(step, 900);
  }

  /* ======================================================================
     The page's own ScratchNote
     ====================================================================== */
  const STORE = "scratchnote-demo-notes";
  const LEGACY_STORE = "scratchnote-demo-note";
  const WELCOME = [
    "# Try it here",
    "",
    "- [ ] type anything, then press **Esc** or `kj`",
    "- [ ] move with `h j k l`, `w b`, `gg G`",
    "- [ ] `dd` deletes a line, `u` brings it back",
    "- [ ] `:w` saves, `:new` adds a note, `:ls` lists them",
    "- [x] find the [real app](https://github.com/Newtowned/ScratchNote)",
    "",
    "> it saves as you type, in this browser",
    "",
  ].join("\n");

  const root = $("#sn");
  const panel = $(".sn-panel", root);
  const body = $("#sn-body");
  const sink = $("#sn-sink");
  const modeEl = $("#sn-mode");
  const hintEl = $(".sn-hint", root);
  const HINT = hintEl.textContent;

  // Several notes, like the app's folder of .md files. Kept in localStorage; when storage is
  // unavailable (private windows, sandboxed previews) they live for this visit only.
  const lib = (() => {
    let data = null, legacy = null;
    try { data = JSON.parse(localStorage.getItem(STORE)); legacy = localStorage.getItem(LEGACY_STORE); } catch { /* none */ }
    if (data && Array.isArray(data.notes) && data.notes.length) return data;
    const id = Date.now();
    return { current: id, notes: [{ id, text: legacy ?? WELCOME, modified: id }] };
  })();
  function persist() { try { localStorage.setItem(STORE, JSON.stringify(lib)); } catch { /* not persisted */ } }
  const currentNote = () => lib.notes.find((x) => x.id === lib.current) ?? lib.notes[0];
  /** Writes the open note's text into the library and stores it. */
  function commit() {
    const c = currentNote();
    if (c.text !== text) { c.text = text; c.modified = Date.now(); }
    persist();
  }

  let text = currentNote().text;
  let pos = text.length;        // cursor offset
  let anchor = 0;               // visual mode anchor
  let mode = "insert";          // insert | normal | visual | v-line
  let want = -1;                // desired column for j/k
  let pending = "";             // operator / prefix keys
  let count = "";
  let reg = "", regLine = false;
  let lastFind = null;
  const undoStack = [], redoStack = [];
  let lastKey = { k: "", t: 0 };
  let saveTimer;
  let isOpen = false;
  let cmd = null;               // text after ":" while the command line is open
  let message = null;           // { text, error } shown bottom left for a moment
  let messageTimer;
  let list = null;              // { items, sel, g } while the notes list is shown

  /* --- text helpers --- */
  const n = () => text.length;
  const ls = (p) => text.lastIndexOf("\n", p - 1) + 1;
  const le = (p) => { const i = text.indexOf("\n", p); return i < 0 ? text.length : i; };
  const col = (p) => p - ls(p);
  const cls = (c) => (c === undefined || c === "\n" ? 0 : /\s/.test(c) ? 1 : /\w/.test(c) ? 2 : 3);
  const clampN = (p) => {
    p = Math.max(0, Math.min(p, n()));
    if (mode !== "insert" && p >= le(p) && p > ls(p)) p = le(p) - 1;
    return p;
  };

  function snapshot() { undoStack.push({ text, pos }); if (undoStack.length > 200) undoStack.shift(); redoStack.length = 0; }
  function replace(a, b, s) { text = text.slice(0, a) + s + text.slice(b); save(); }
  function save() { clearTimeout(saveTimer); saveTimer = setTimeout(commit, 400); }
  // Like the app, yanks reach the system clipboard. Deletes only fill the register,
  // so trying the demo never overwrites what a visitor copied.
  function setClip(s, line, yank = false) {
    reg = s; regLine = line;
    if (yank) navigator.clipboard?.writeText(line ? s + "\n" : s).catch(() => {});
  }

  /* --- motions: return a new offset --- */
  function lineDown(p, k) {
    if (want < 0) want = col(p);
    let s = ls(p);
    for (let i = 0; i < k; i++) { const e = le(s); if (e >= n()) break; s = e + 1; }
    return Math.min(s + want, le(s));
  }
  function lineUp(p, k) {
    if (want < 0) want = col(p);
    let s = ls(p);
    for (let i = 0; i < k && s > 0; i++) s = ls(s - 1);
    return Math.min(s + want, le(s));
  }
  function wordFwd(p) {
    const c = cls(text[p]);
    if (c >= 2) while (p < n() && cls(text[p]) === c) p++;
    while (p < n() && (cls(text[p]) === 1 || (text[p] === "\n" && text[p + 1] !== "\n"))) {
      p++;
      if (text[p - 1] === "\n" && text[p] === "\n") break;
    }
    return p;
  }
  function wordBack(p) {
    if (p > 0) p--;
    while (p > 0 && cls(text[p]) <= 1 && !(text[p] === "\n" && text[p - 1] === "\n")) p--;
    const c = cls(text[p]);
    while (p > 0 && c >= 2 && cls(text[p - 1]) === c) p--;
    return p;
  }
  function wordEnd(p) {
    if (p < n()) p++;
    while (p < n() && cls(text[p]) <= 1) p++;
    const c = cls(text[p]);
    while (p + 1 < n() && cls(text[p + 1]) === c) p++;
    return p;
  }
  function firstNonBlank(p) { let s = ls(p); while (s < le(s) && /[ \t]/.test(text[s])) s++; return s; }
  function find(p, kind, ch) {
    const s = ls(p), e = le(p);
    if (kind === "f" || kind === "t") {
      const i = text.indexOf(ch, p + 1);
      if (i < 0 || i >= e) return null;
      return kind === "t" ? i - 1 : i;
    }
    const i = text.lastIndexOf(ch, p - 1);
    if (i < s) return null;
    return kind === "T" ? i + 1 : i;
  }

  /* motion key -> { to, linewise, inclusive } or null */
  function motion(k, p, c) {
    switch (k) {
      case "h": return { to: Math.max(ls(p), p - c) };
      case "l": return { to: Math.min(le(p), p + c) };
      case "j": return { to: lineDown(p, c), linewise: true, keepWant: true };
      case "k": return { to: lineUp(p, c), linewise: true, keepWant: true };
      case "w": case "W": { let q = p; for (let i = 0; i < c; i++) q = wordFwd(q); return { to: q }; }
      case "b": case "B": { let q = p; for (let i = 0; i < c; i++) q = wordBack(q); return { to: q }; }
      case "e": case "E": { let q = p; for (let i = 0; i < c; i++) q = wordEnd(q); return { to: q, inclusive: true }; }
      case "0": return { to: ls(p) };
      case "^": return { to: firstNonBlank(p) };
      case "$": return { to: le(p), inclusive: false, eol: true };
      case "G": {
        if (count) { let s = 0; for (let i = 1; i < c; i++) { const e = le(s); if (e >= n()) break; s = e + 1; } return { to: firstNonBlank(s), linewise: true }; }
        return { to: firstNonBlank(ls(n())), linewise: true };
      }
      case "gg": return { to: firstNonBlank(0), linewise: true };
      case "}": { let q = le(p); while (q < n() && !(text[q] === "\n" && text[q + 1] === "\n")) q = le(q + 1); return { to: Math.min(q + 1, n()) }; }
      case "{": { let q = ls(p) - 1; while (q > 0 && !(text[q] === "\n" && text[q - 1] === "\n")) q = ls(q) - 1; return { to: Math.max(q, 0) }; }
    }
    return null;
  }

  function textObject(inner, k, p) {
    if (k === "w" || k === "W") {
      let a = p, b = p;
      const c = cls(text[p]);
      while (a > ls(p) && cls(text[a - 1]) === c) a--;
      while (b < le(p) && cls(text[b]) === c) b++;
      if (!inner) while (b < le(p) && cls(text[b]) === 1) b++;
      return [a, b];
    }
    const pairs = { "(": "()", ")": "()", b: "()", "[": "[]", "]": "[]", "{": "{}", "}": "{}", B: "{}", "<": "<>", ">": "<>" };
    if ('"\'`'.includes(k)) {
      const idx = [];
      for (let i = ls(p); i < le(p); i++) if (text[i] === k) idx.push(i);
      for (let j = 0; j + 1 < idx.length; j += 2) {
        if (p <= idx[j + 1]) return inner ? [idx[j] + 1, idx[j + 1]] : [idx[j], idx[j + 1] + 1];
      }
      return null;
    }
    const pr = pairs[k];
    if (!pr) return null;
    let depth = 0, a = -1;
    for (let i = p; i >= 0; i--) {
      if (text[i] === pr[1] && i !== p) depth++;
      else if (text[i] === pr[0]) { if (depth === 0) { a = i; break; } depth--; }
    }
    if (a < 0) return null;
    depth = 0;
    for (let i = a + 1; i < n(); i++) {
      if (text[i] === pr[0]) depth++;
      else if (text[i] === pr[1]) { if (depth === 0) return inner ? [a + 1, i] : [a, i + 1]; depth--; }
    }
    return null;
  }

  /* --- operators --- */
  function lineRange(a, b) {
    const s = ls(Math.min(a, b));
    let e = le(Math.max(a, b));
    return [s, e];
  }
  function applyOp(op, a, b, linewise) {
    if (a > b) [a, b] = [b, a];
    if (linewise) {
      const [s, e] = lineRange(a, b);
      const chunk = text.slice(s, e);
      if (op === "y") { setClip(chunk, true, true); pos = s; return; }
      snapshot();
      setClip(chunk, true);
      if (op === "c") { replace(s, e, ""); pos = s; mode = "insert"; return; }
      // delete whole lines including one newline
      let ds = s, de = e;
      if (de < n()) de++; else if (ds > 0) ds--;
      replace(ds, de, "");
      pos = firstNonBlank(Math.min(ds === s ? s : ds + 1, n()));
      if (ds !== s) pos = firstNonBlank(ls(ds));
      return;
    }
    const chunk = text.slice(a, b);
    if (op === "y") { setClip(chunk, false, true); pos = a; return; }
    snapshot();
    if (op === "d" || op === "c") { setClip(chunk, false); replace(a, b, ""); pos = a; if (op === "c") mode = "insert"; return; }
    let out = chunk;
    if (op === "~") out = [...chunk].map((ch) => ch === ch.toUpperCase() ? ch.toLowerCase() : ch.toUpperCase()).join("");
    if (op === "u") out = chunk.toLowerCase();
    if (op === "U") out = chunk.toUpperCase();
    replace(a, b, out);
    pos = a;
  }

  function paste(after) {
    if (!reg) return;
    snapshot();
    if (regLine) {
      if (after) { const e = le(pos); replace(e, e, "\n" + reg); pos = e + 1; }
      else { const s = ls(pos); replace(s, s, reg + "\n"); pos = s; }
      pos = firstNonBlank(pos);
    } else {
      const at = after && pos < le(pos) ? pos + 1 : pos;
      replace(at, at, reg);
      pos = at + reg.length - 1;
    }
  }

  function undo() { const s = undoStack.pop(); if (!s) return; redoStack.push({ text, pos }); text = s.text; pos = s.pos; save(); }
  function redo() { const s = redoStack.pop(); if (!s) return; undoStack.push({ text, pos }); text = s.text; pos = s.pos; save(); }

  function enterInsert(p) { snapshot(); mode = "insert"; pos = p; }
  function exitInsert() { mode = "normal"; if (pos > ls(pos)) pos--; pending = ""; count = ""; }

  /* --- key handling --- */
  function handle(key, ctrl) {
    if (list) return listKey(key, ctrl);
    if (cmd !== null) return commandLineKey(key, ctrl);
    if (mode === "insert") return insertKey(key, ctrl);
    if (key === "Escape" || (ctrl && key === "[")) { if (mode !== "normal") mode = "normal"; pending = ""; count = ""; pos = clampN(pos); return; }
    if (ctrl && key === "r") { redo(); pos = clampN(pos); return; }
    if (ctrl) return;
    const map = { ArrowLeft: "h", ArrowRight: "l", ArrowDown: "j", ArrowUp: "k", Backspace: "h", Enter: "j" };
    key = map[key] || key;
    if (key.length !== 1) return;
    normalKey(key);
    if (mode !== "insert") pos = clampN(pos);
  }

  function insertKey(key, ctrl) {
    if (key === "Escape" || (ctrl && key === "[")) { exitInsert(); return; }
    const now = performance.now();
    if (key === "j" && lastKey.k === "k" && now - lastKey.t < 300 && text[pos - 1] === "k") {
      replace(pos - 1, pos, ""); pos--; lastKey = { k: "", t: 0 }; exitInsert(); return;
    }
    lastKey = { k: key, t: now };
    switch (key) {
      case "Enter": replace(pos, pos, "\n"); pos++; break;
      case "Tab": replace(pos, pos, "\t"); pos++; break;
      case "Backspace": if (pos > 0) { replace(pos - 1, pos, ""); pos--; } break;
      case "Delete": if (pos < n()) replace(pos, pos + 1, ""); break;
      case "ArrowLeft": pos = Math.max(0, pos - 1); want = -1; break;
      case "ArrowRight": pos = Math.min(n(), pos + 1); want = -1; break;
      case "ArrowUp": pos = lineUp(pos, 1); break;
      case "ArrowDown": pos = lineDown(pos, 1); break;
      default:
        if (key.length === 1 && !ctrl) { replace(pos, pos, key); pos++; want = -1; }
    }
  }

  function normalKey(k) {
    const visual = mode === "visual" || mode === "v-line";
    // waiting for a character argument
    if (pending && /[fFtTr]$/.test(pending) && !pending.endsWith("gr")) {
      const p = pending; pending = "";
      const kind = p.slice(-1), op = p.slice(0, -1);
      if (kind === "r") { if (pos < le(pos)) { snapshot(); replace(pos, pos + 1, k); } return; }
      lastFind = { kind, ch: k };
      const c = takeCount();
      let to = pos;
      for (let i = 0; i < c; i++) { const q = find(to, kind, k); if (q === null) break; to = q; }
      if (op) { if (to !== pos) applyOp(op, pos, to + 1, false); return; }
      pos = to; want = -1; return;
    }
    if (pending.endsWith("i") || pending.endsWith("a")) {
      if (pending.length >= 2 || visual) {
        const inner = pending.endsWith("i");
        const op = pending.slice(0, -1);
        pending = "";
        const r = textObject(inner, k, pos);
        if (!r) return;
        if (visual) { anchor = r[0]; pos = Math.max(r[0], r[1] - 1); mode = "visual"; return; }
        applyOp(op, r[0], r[1], false);
        return;
      }
    }
    if (/[1-9]/.test(k) || (k === "0" && count)) { count += k; return; }

    if (pending === "g" || pending.endsWith("g")) {
      const op = pending.slice(0, -1); pending = "";
      if (k === "g") { const m = motion("gg", pos, 1); doMotion(m, op); }
      return;
    }

    // operator pending
    if (pending === "d" || pending === "c" || pending === "y") {
      const op = pending;
      if (k === op) {
        const c = takeCount();
        const end = lineDown(pos, c - 1); want = -1;
        pending = "";
        applyOp(op, pos, end, true);
        if (op === "c") pos = ls(pos);
        return;
      }
      if (k === "i" || k === "a") { pending += k; return; }
      if ("fFtT".includes(k)) { pending += k; return; }
      if (k === "g") { pending += "g"; return; }
      pending = "";
      let mk = k;
      if (op === "c" && (k === "w" || k === "W") && cls(text[pos]) >= 2) mk = "e";
      const m = motion(mk, pos, takeCount());
      if (m) doMotion(m, op);
      return;
    }

    if (visual) return visualKey(k);

    const c = () => takeCount();
    switch (k) {
      case "i": enterInsert(pos); return;
      case "a": enterInsert(pos < le(pos) ? pos + 1 : pos); return;
      case "I": enterInsert(firstNonBlank(pos)); return;
      case "A": enterInsert(le(pos)); return;
      case "o": { snapshot(); const e = le(pos); replace(e, e, "\n"); mode = "insert"; pos = e + 1; return; }
      case "O": { snapshot(); const s = ls(pos); replace(s, s, "\n"); mode = "insert"; pos = s; return; }
      case "x": case "s": {
        const e = Math.min(le(pos), pos + c());
        if (e > pos) { snapshot(); setClip(text.slice(pos, e), false); replace(pos, e, ""); }
        if (k === "s") { mode = "insert"; }
        return;
      }
      case "X": { const s = Math.max(ls(pos), pos - c()); if (s < pos) { snapshot(); replace(s, pos, ""); pos = s; } return; }
      case "D": case "C": { snapshot(); setClip(text.slice(pos, le(pos)), false); replace(pos, le(pos), ""); if (k === "C") mode = "insert"; return; }
      case "S": applyOp("c", pos, pos, true); return;
      case "Y": applyOp("y", pos, pos, true); return;
      case "p": paste(true); return;
      case "P": paste(false); return;
      case "u": { const t = c(); for (let i = 0; i < t; i++) undo(); return; }
      case "J": {
        const e = le(pos);
        if (e < n()) { snapshot(); let q = e + 1; while (q < n() && /[ \t]/.test(text[q])) q++; replace(e, q, " "); pos = e; }
        return;
      }
      case "~": {
        if (pos < le(pos)) { snapshot(); const ch = text[pos]; replace(pos, pos + 1, ch === ch.toUpperCase() ? ch.toLowerCase() : ch.toUpperCase()); pos++; }
        return;
      }
      case ";": case ",": {
        if (!lastFind) return;
        let kind = lastFind.kind;
        if (k === ",") kind = { f: "F", F: "f", t: "T", T: "t" }[kind];
        const q = find(pos, kind, lastFind.ch); if (q !== null) pos = q; return;
      }
      case ":": cmd = ""; count = ""; return;
      case "v": mode = "visual"; anchor = pos; return;
      case "V": mode = "v-line"; anchor = pos; return;
      case "d": case "c": case "y": case "g": case "f": case "F": case "t": case "T": case "r":
        pending = k; return;
    }
    const m = motion(k, pos, c());
    if (m) doMotion(m, "");
  }

  function visualKey(k) {
    if ("fFtT".includes(k)) { pending = k; return; }
    if (k === "g") { pending = "g"; return; }
    if (k === "i" || k === "a") { pending = k; return; }
    const lines = mode === "v-line";
    const a = Math.min(anchor, pos), b = Math.max(anchor, pos);
    const end = Math.min(b + 1, le(b) === b ? b : b + 1);
    switch (k) {
      case "v": mode = mode === "visual" ? "normal" : "visual"; return;
      case "V": mode = mode === "v-line" ? "normal" : "v-line"; return;
      case "o": [anchor, pos] = [pos, anchor]; return;
      case "d": case "x": applyOp("d", a, lines ? b : end, lines); if (mode !== "insert") mode = "normal"; return;
      case "y": applyOp("y", a, lines ? b : end, lines); mode = "normal"; pos = a; return;
      case "c": case "s": mode = "normal"; applyOp("c", a, lines ? b : end, lines); return;
      case "~": case "u": case "U": {
        const [s, e] = lines ? lineRange(a, b) : [a, end];
        applyOp(k, s, e, false); mode = "normal"; return;
      }
      case "p": { if (!reg) return; snapshot(); const r = reg; replace(a, end, r); pos = a; mode = "normal"; return; }
    }
    const m = motion(k, pos, takeCount());
    if (m) { pos = m.eol ? Math.max(ls(m.to), m.to - (m.to > ls(m.to) ? 1 : 0)) : m.to; if (!m.keepWant) want = -1; }
  }

  function doMotion(m, op) {
    if (!op) { pos = m.to; if (!m.keepWant) want = -1; return; }
    want = -1;
    if (m.linewise) { applyOp(op, pos, m.to, true); return; }
    let a = pos, b = m.to;
    if (b < a) [a, b] = [b, a];
    if (m.inclusive) b = Math.min(b + 1, n());
    // dw at end of line stops at the newline
    if (b > le(a) && !m.eol && text[b - 1] === "\n") b = le(a);
    applyOp(op, a, b, false);
  }

  /* --- ":" command line and explicit save, as in the app --- */
  function commandLineKey(key, ctrl) {
    if (key === "Escape" || (ctrl && (key === "[" || key === "c"))) { cmd = null; return; }
    if (ctrl) return;
    if (key === "Enter") { const c = cmd.trim(); cmd = null; runEx(c); return; }
    if (key === "Backspace") { cmd = cmd ? cmd.slice(0, -1) : null; return; }
    if (key.length === 1) cmd += key;
  }

  function runEx(c) {
    if (!c) return;
    if (["w", "w!", "write", "up", "update"].includes(c)) saveNow();
    else if (["q", "q!", "quit", "close", "hide"].includes(c)) close();
    else if (["wq", "wq!", "x", "x!", "xit", "exit"].includes(c)) { commit(); close(); }
    else if (["new", "enew", "ene", "vnew", "tabnew"].includes(c)) newNote();
    else if (["list", "li", "ls", "buffers", "files", "notes"].includes(c)) showList();
    else flash(`Not a command: ${c}  (try :w, :q, :wq)`, true);
  }

  function saveNow() {
    clearTimeout(saveTimer);
    commit();
    flash("Saved");
  }

  function flash(textMsg, error = false) {
    message = { text: textMsg, error };
    clearTimeout(messageTimer);
    messageTimer = setTimeout(() => { message = null; renderHint(); }, error ? 3000 : 1600);
  }

  function renderHint() {
    hintEl.classList.toggle("active", cmd !== null || !!message);
    hintEl.classList.toggle("error", cmd === null && !!message?.error);
    if (cmd !== null) hintEl.textContent = ":" + cmd + "▏";
    else if (message) hintEl.textContent = message.text;
    else if (list) hintEl.textContent = "Enter opens, Esc goes back, :new starts a new one";
    else hintEl.textContent = HINT;
  }

  /* --- several notes: :new, :ls (⌘N and ⌘L where the browser lets go of them) --- */
  function titleOf(t) {
    const line = t.split("\n").map((x) => x.trim())
      .find((x) => x && !x.startsWith("```") && !/^([-*_])(\s*\1){2,}$/.test(x)) ?? "";
    const out = line
      .replace(/^#{1,6}\s+/, "").replace(/^>\s?/, "")
      .replace(/^[-*+]\s+\[[ xX]\]\s+/, "").replace(/^([-*+]|\d+[.)])\s+/, "")
      .replace(/\[([^\]]+)\]\([^)]*\)/g, "$1").replace(/(\*\*|__|~~|`|\*)/g, "").trim();
    return out || "Empty note";
  }

  function relativeDate(ms) {
    const secs = (Date.now() - ms) / 1000;
    if (secs < 60) return "just now";
    if (secs < 3600) return `${Math.floor(secs / 60)} min ago`;
    const d = new Date(ms), now = new Date(), y = new Date(now);
    y.setDate(now.getDate() - 1);
    if (d.toDateString() === now.toDateString()) return `today ${d.getHours()}:${String(d.getMinutes()).padStart(2, "0")}`;
    if (d.toDateString() === y.toDateString()) return "yesterday";
    return d.toLocaleDateString("en-US", { month: "short", day: "numeric" });
  }

  /** Leaves the open note (an empty one is dropped) and opens another. */
  function switchTo(id) {
    const leaving = currentNote();
    if (!text.trim() && lib.notes.length > 1) lib.notes = lib.notes.filter((x) => x !== leaving);
    else commit();
    lib.current = id;
    text = currentNote().text;
    pos = text.length;
    undoStack.length = 0; redoStack.length = 0;
    want = -1; pending = ""; count = ""; cmd = null;
    persist();
  }

  function newNote() {
    list = null;
    if (text.trim()) {
      const id = Date.now();
      lib.notes.push({ id, text: "", modified: id });
      switchTo(id);
    }
    mode = "insert";
    flash("New note");
  }

  function showList() {
    cmd = null;
    commit();
    const items = [...lib.notes].sort((a, b) => b.modified - a.modified);
    list = { items, sel: Math.max(0, items.findIndex((x) => x.id === lib.current)), g: false };
  }

  function openFromList(id) {
    list = null;
    if (id !== lib.current) switchTo(id);
    mode = "insert";
  }

  function listKey(key, ctrl) {
    const L = list, wasG = L.g;
    L.g = false;
    const move = (i) => { L.sel = Math.min(Math.max(i, 0), L.items.length - 1); };
    if (key === "ArrowDown" || key === "j" || (ctrl && key === "n")) move(L.sel + 1);
    else if (key === "ArrowUp" || key === "k" || (ctrl && key === "p")) move(L.sel - 1);
    else if (key === "g") { if (wasG) move(0); else L.g = true; }
    else if (key === "G") move(L.items.length - 1);
    else if (["Enter", "o", "l", " "].includes(key)) openFromList(L.items[L.sel].id);
    else if (["Escape", "q", "h"].includes(key) || (ctrl && key === "[")) list = null;
  }

  function takeCount() { const c = parseInt(count || "1", 10); count = ""; return Math.min(c, 999); }

  /* ---------- Markdown, line by line (same rules as MarkdownParser.swift) ---------- */
  const RX = {
    fence: /^[ \t]*```/,
    heading: /^(#{1,6})[ \t]+/,
    hr: /^[ \t]*([-*_])([ \t]*\1){2,}[ \t]*$/,
    quote: /^>[ \t]?/,
    task: /^([ \t]*)([-*+])[ \t]+(\[[ xX]\])[ \t]/,
    list: /^([ \t]*)([-*+]|\d+[.)])[ \t]+/,
  };
  const INLINE = [
    { re: /`([^`\n]+)`/g, open: 1, close: 1, cls: "code", code: true },
    { re: /(\*\*|__)(?=\S)(.+?)(?<=\S)\1/g, open: 2, close: 2, cls: "b" },
    { re: /~~(?=\S)(.+?)(?<=\S)~~/g, open: 2, close: 2, cls: "st" },
    { re: /(?<![*\w])\*(?=[^\s*])(.+?)(?<=[^\s*])\*(?!\*)/g, open: 1, close: 1, cls: "it" },
    { re: /(?<![_\w])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![_\w])/g, open: 1, close: 1, cls: "it" },
  ];
  const LINK = /\[([^\]\n]+)\]\(([^)\s]+)\)/g;

  function mdLine(line, active, st) {
    const len = line.length;
    const f = Array.from({ length: len }, () => []);
    const add = (a, b, c) => { for (let i = Math.max(0, a); i < Math.min(b, len); i++) f[i].push(c); };
    const M = active ? "mk" : "hd";
    let lc = "";
    let m;
    if (RX.fence.test(line)) { st.fence = !st.fence; add(0, len, "mk"); return { lc, f }; }
    if (st.fence) { add(0, len, "cb"); return { lc, f }; }
    if (RX.hr.test(line)) { if (active) add(0, len, "mk"); else { lc = "hr"; add(0, len, "hd"); } return { lc, f }; }
    if ((m = line.match(RX.heading))) { lc = "h" + m[1].length; add(0, m[0].length, M); }
    else if ((m = line.match(RX.quote))) { add(0, m[0].length, "mk"); add(m[0].length, len, "qt"); }
    else if ((m = line.match(RX.task))) {
      const b = m[1].length;
      add(b, b + 1, "lm");
      const bi = line.indexOf("[", b + 1);
      add(bi, bi + 3, "mk");
      if (/x/i.test(m[3])) add(m[0].length, len, "dn");
    } else if ((m = line.match(RX.list))) { add(m[1].length, m[1].length + m[2].length, "lm"); }

    const taken = new Array(len).fill(false);
    for (const rule of INLINE) {
      rule.re.lastIndex = 0;
      let x;
      while ((x = rule.re.exec(line))) {
        const a = x.index, b = a + x[0].length;
        if (taken.slice(a, b).some(Boolean)) continue;
        add(a, a + rule.open, M); add(b - rule.close, b, M); add(a + rule.open, b - rule.close, rule.cls);
        if (rule.code) for (let i = a; i < b; i++) taken[i] = true;
      }
    }
    LINK.lastIndex = 0;
    let x;
    while ((x = LINK.exec(line))) {
      const a = x.index, t = x[1].length;
      if (taken[a]) continue;
      add(a, a + 1, M); add(a + 1, a + 1 + t, "ln"); add(a + 1 + t, a + x[0].length, M);
    }
    return { lc, f };
  }

  const esc = (s) => s.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

  function render() {
    renderHint();
    body.classList.toggle("listing", !!list);
    if (list) {
      modeEl.textContent = `NOTES  ${list.items.length}`;
      modeEl.classList.remove("normal");
      body.innerHTML = list.items.map((x, i) => {
        const t = titleOf(x.id === lib.current ? text : x.text);
        const cls = ["sn-row", i === list.sel && "sel-row", x.id === lib.current && "current"].filter(Boolean).join(" ");
        return `<div class="${cls}" data-id="${x.id}"><span class="sn-title${t === "Empty note" ? " empty" : ""}">${esc(t)}</span><span class="sn-date">${relativeDate(x.modified)}</span></div>`;
      }).join("");
      $(".sel-row", body)?.scrollIntoView({ block: "nearest" });
      return;
    }
    modeEl.textContent = mode.toUpperCase();
    modeEl.classList.toggle("normal", mode === "normal");
    if (!text.length) {
      body.innerHTML = `<div class="sn-line"><span class="caret"></span><span class="ph">Note…</span></div>`;
      return;
    }
    const visual = mode === "visual" || mode === "v-line";
    let sa = -1, sb = -1;
    if (visual) {
      sa = Math.min(anchor, pos); sb = Math.max(anchor, pos) + 1;
      if (mode === "v-line") { sa = ls(sa); sb = le(sb - 1) + 1; }
    }
    const activeA = ls(visual ? Math.min(anchor, pos) : pos);
    const activeB = le(visual ? Math.max(anchor, pos) : pos);
    const st = { fence: false };
    const out = [];
    let off = 0;
    for (const line of text.split("\n")) {
      const start = off, end = off + line.length;
      const active = end >= activeA && start <= activeB;
      const { lc, f } = mdLine(line, active, st);
      let html = "", run = "", runCls = null;
      const flush = () => { if (run) html += runCls ? `<span class="${runCls}">${esc(run)}</span>` : esc(run); run = ""; };
      const caretAt = mode === "insert" && pos >= start && pos <= end ? pos - start : -1;
      for (let i = 0; i <= line.length; i++) {
        if (i === caretAt) { flush(); html += '<span class="caret" id="sn-cur"></span>'; }
        if (i === line.length) break;
        const g = start + i;
        const c = [...f[i]];
        if (visual && g >= sa && g < sb) c.push("sel");
        if (mode === "normal" && g === pos) c.push("cur");
        const key = c.join(" ") || null;
        if (c.includes("cur")) { flush(); html += `<span class="${key}" id="sn-cur">${esc(line[i])}</span>`; continue; }
        if (key !== runCls) { flush(); runCls = key; }
        run += line[i];
      }
      flush();
      if (mode === "normal" && pos === end && line.length === 0) html += '<span class="cur" id="sn-cur"> </span>';
      if (visual && sb > end && sa <= end && end < text.length) html += '<span class="sel"> </span>';
      out.push(`<div class="sn-line ${lc}">${html || "​"}</div>`);
      off = end + 1;
    }
    body.innerHTML = out.join("");
    const cur = $("#sn-cur", body);
    if (cur) cur.scrollIntoView({ block: "nearest" });
  }

  /* ---------- Open / close ---------- */
  function open() {
    if (isOpen) return;
    isOpen = true;
    mode = "insert"; pending = ""; count = ""; list = null;
    snapshot();
    root.hidden = false;
    requestAnimationFrame(() => root.classList.add("open"));
    render();
    sink.focus({ preventScroll: true });
  }
  function close() {
    if (!isOpen) return;
    isOpen = false;
    cmd = null;
    list = null;
    commit();
    root.classList.remove("open");
    setTimeout(() => { if (!isOpen) root.hidden = true; }, reduced ? 0 : 110);
    sink.blur();
  }
  function toggle() { isOpen ? close() : open(); }

  // ⌥N, anywhere on the page
  window.addEventListener("keydown", (e) => {
    if (e.altKey && !e.metaKey && !e.ctrlKey && e.code === "KeyN") {
      e.preventDefault();
      keyGroups.forEach((g) => press(g));
      toggle();
    }
  }, true);

  $$("[data-open]").forEach((b) => b.addEventListener("click", (e) => { e.stopPropagation(); keyGroups.forEach((g) => press(g)); toggle(); }));

  // Click outside hides it, like the app
  document.addEventListener("mousedown", (e) => { if (isOpen && !panel.contains(e.target) && !e.target.closest("[data-open]")) close(); });
  panel.addEventListener("mousedown", (e) => { e.preventDefault(); sink.focus({ preventScroll: true }); });
  body.addEventListener("click", (e) => {
    const row = e.target.closest(".sn-row");
    if (!list || !row) return;
    openFromList(Number(row.dataset.id));
    render();
  });

  sink.addEventListener("keydown", (e) => {
    if (e.altKey && e.code === "KeyN") return; // handled by the window listener
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "s") { e.preventDefault(); saveNow(); render(); return; }
    if (e.metaKey && e.key.toLowerCase() === "l") { e.preventDefault(); if (list) list = null; else showList(); render(); return; }
    if (e.metaKey && e.key.toLowerCase() === "n") { e.preventDefault(); newNote(); render(); return; }
    if (e.metaKey) return; // leave the other ⌘ shortcuts to the browser
    const special = ["Escape", "Enter", "Backspace", "Delete", "Tab", "ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown"];
    if (e.key === "Unidentified" || e.key === "Process" || e.isComposing) return; // mobile keyboards: beforeinput
    if (e.key.length === 1 || special.includes(e.key)) {
      e.preventDefault();
      handle(e.key, e.ctrlKey);
      render();
    }
  });
  sink.addEventListener("beforeinput", (e) => {
    e.preventDefault();
    if (e.inputType === "insertText" && e.data) for (const ch of e.data) handle(ch, false);
    else if (e.inputType === "insertLineBreak" || e.inputType === "insertParagraph") handle("Enter", false);
    else if (e.inputType === "deleteContentBackward") handle("Backspace", false);
    render();
  });
  sink.addEventListener("paste", (e) => {
    e.preventDefault();
    const s = e.clipboardData.getData("text/plain");
    if (!s) return;
    if (mode !== "insert") { reg = s.replace(/\n$/, ""); regLine = s.endsWith("\n"); handle("p", false); }
    else { replace(pos, pos, s); pos += s.length; }
    render();
  });
})();
