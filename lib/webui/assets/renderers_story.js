(() => {
  "use strict";
  const families = window.LichWebUIRendererFamilies ||= Object.create(null);

  /**
   * Builds story windows whose element lives across renders.
   *
   * Every render replaces the page's DOM. A story's own element (its lines,
   * scroll position, selection, find bar and split) is kept per page and cid
   * and moved into each new render's host; capture() runs before the page is
   * replaced and mount() after, restoring what a move loses. The wheel is
   * animated here, from state kept outside the DOM, so a scroll in progress
   * carries on through renders instead of stopping at each one.
   * Loading registers only this factory; the factory adds the document and
   * window listeners for keys and pointer release when app.js calls it.
   * @param {Object} context Explicit capabilities; no page map or transport state.
   * @param {Function} context.node Creates literal DOM nodes.
   * @param {Function} context.common Applies validated common properties.
   * @param {Function} context.bound Checks delivered event authority.
   * @param {Function} context.emit Sends admitted events through the central transport.
   * @param {Function} context.compositeColor Maps validated colors to renderer-owned CSS.
   * @param {Function} context.holdPointer Defers replacement until the active press completes.
   * @param {Function} context.modifiers Encodes shift, ctrl and alt as event state bits.
   * @returns {{story: Function, capture: Function, mount: Function, dispose: Function}}
   */
  families.story = function createStoryRenderers({ node, common, bound, emit, compositeColor, holdPointer, modifiers }) {
    const WHEEL_LINES = 3; // lines per wheel notch, Saga's system default
    const AT_END = 4; // pixels from the end that still count as the end
    // The wheel glides: each frame covers this share of what is left, per
    // millisecond as a time constant, so more notches only move the goal
    // and a fast wheel goes fast (no glide starts over at every notch).
    const GLIDE_MS = 45;
    const USER_MS = 1200; // a scroll this soon after input is the user's
    const HISTORY_WAIT_MS = 1500; // how long the owner has to send lines asked for before a gap shows instead
    // Lines are kept in chunks the browser skips while they are out of view
    // (content-visibility), so moving the story into a new render costs the
    // lines on screen, not the thousands held.
    const CHUNK = 50;
    const states = new Set();
    const now = () => performance.now();
    const clamp = (value, low, high) => Math.min(Math.max(value, low), high);
    const color = value => value ? compositeColor(value) : "";

    function element(tag, className, text) {
      const el = document.createElement(tag);
      if (className) el.className = className;
      if (text !== undefined) el.textContent = text;
      return el;
    }

    function button(className, label, title) {
      const el = element("button", className, label);
      el.type = "button";
      el.tabIndex = -1;
      el.title = title;
      el.setAttribute("aria-label", title);
      // Keep the keyboard where it was (the command line, as a rule).
      el.addEventListener("mousedown", event => event.preventDefault());
      return el;
    }

    function create(cid) {
      const s = {
        cid, epoch: undefined, next: 0, count: 0, following: true, top: 0, setTop: 0, splitAt: null, newSince: 0,
        lineH: 16, anim: null, frame: null, asked: null, held: false, userAt: 0, touchedAt: 0, matches: [], current: -1, saved: null
      };
      s.root = element("div", "webui-story");
      s.root.setAttribute("role", "log");
      s.findBar = element("div", "webui-story-find");
      s.findBar.hidden = true;
      s.findInput = element("input");
      s.findInput.type = "search";
      s.findInput.placeholder = "Find in story";
      s.findInput.setAttribute("aria-label", "Find in story");
      s.findCount = element("span", "webui-story-find-count");
      const older = button("webui-story-find-step", "\u25b2", "Older match (Enter)");
      const newer = button("webui-story-find-step", "\u25bc", "Newer match (Shift+Enter)");
      const shut = button("webui-story-find-step", "\u00d7", "Close (Escape)");
      s.findBar.append(s.findInput, s.findCount, older, newer, shut);
      s.main = element("div", "webui-story-main");
      s.lines = element("div", "webui-story-lines");
      s.empty = element("div", "webui-story-empty");
      s.main.append(s.empty, s.lines);
      s.seam = element("div", "webui-story-seam");
      s.seam.title = "Drag to size the live lines";
      const rejoin = button("webui-story-seam-close", "\u00d7", "Close the split and return to live");
      s.seam.append(rejoin);
      s.liveBox = element("div", "webui-story-live");
      s.liveLines = element("div", "webui-story-lines");
      s.liveBox.append(s.liveLines);
      s.jump = button("webui-story-jump", "\u2913", "Return to live story (Escape)");
      s.root.append(s.findBar, s.main, s.seam, s.liveBox, s.jump);
      s.seam.hidden = s.liveBox.hidden = s.jump.hidden = true;

      s.jump.addEventListener("click", () => goLive(s));
      rejoin.addEventListener("click", () => goLive(s));
      older.addEventListener("click", () => stepFind(s, -1));
      newer.addEventListener("click", () => stepFind(s, 1));
      shut.addEventListener("click", () => closeFind(s));
      s.findInput.addEventListener("input", () => runFind(s, false));
      s.findInput.addEventListener("keydown", event => {
        if (event.isComposing) return;
        if (event.key === "Enter") stepFind(s, event.shiftKey ? 1 : -1);
        else if (event.key === "Escape") closeFind(s);
        else return;
        event.preventDefault();
        event.stopPropagation();
      });

      const touch = () => { s.userAt = s.touchedAt = now(); };
      s.root.addEventListener("pointerenter", () => { s.touchedAt = now(); });
      s.root.addEventListener("pointerdown", event => {
        touch();
        // Hold renders while a selection, a scroll bar or the seam is dragged.
        if (event.button === 0 && s.page) holdPointer(s.page);
        // Held in the lines or on their scroll bar: no split opens until the
        // release, as it would shrink the scroll bar under the held thumb
        // (the pointer then far below it). A glide stops for the hand.
        if (event.button === 0 && s.main.contains(event.target)) {
          s.held = true;
          stopAnimation(s);
        }
      });
      s.root.addEventListener("keydown", touch);
      s.root.addEventListener("wheel", event => wheel(s, event), { passive: false });
      s.main.addEventListener("scroll", () => scrolled(s));
      s.root.addEventListener("click", event => link(s, event, "primary"));
      s.root.addEventListener("contextmenu", event => {
        link(s, event, "secondary");
        // Over selected text the browser's own menu (Copy), not a menu the page put round the story.
        if (!event.defaultPrevented && !document.getSelection()?.isCollapsed) event.stopPropagation();
      });

      s.seam.addEventListener("pointerdown", event => {
        if (event.button !== 0 || event.target !== s.seam) return;
        event.preventDefault();
        s.seam.setPointerCapture(event.pointerId);
        s.sizing = true;
      });
      s.seam.addEventListener("pointermove", event => {
        if (!s.sizing) return;
        const box = s.root.getBoundingClientRect();
        s.splitAt = clamp((event.clientY - box.top) / Math.max(box.height, 1), 0.15, 0.85);
        layout(s);
      });
      const unsize = () => { s.sizing = false; };
      s.seam.addEventListener("pointerup", unsize);
      s.seam.addEventListener("pointercancel", unsize);

      if (window.ResizeObserver) {
        const observer = s.observer = new ResizeObserver(() => {
          if (!s.root.isConnected) return;
          if (s.following) toEnd(s);
          else holdLine(s);
          if (!s.liveBox.hidden) s.liveBox.scrollTop = s.liveBox.scrollHeight;
        });
        // A chunk drawn for the first time may differ from its guessed size.
        // Each chunk is watched: one can shrink by what another grows, which
        // leaves the size of the whole as it was.
        observer.observe(s.main);
        observer.observe(s.lines);
      }
      states.add(s);
      return s;
    }

    // --- lines -------------------------------------------------------------
    function timeText(seconds) {
      const date = new Date(seconds * 1000);
      const two = n => String(n).padStart(2, "0");
      return `${two(date.getHours())}:${two(date.getMinutes())}:${two(date.getSeconds())}`;
    }

    function segment(seg) {
      if (typeof seg === "string") return document.createTextNode(seg);
      const span = element("span", null, seg.text);
      if (seg.color) span.style.color = color(seg.color);
      if (seg.background) span.style.backgroundColor = color(seg.background);
      if (seg.bold) span.style.fontWeight = "bold";
      if (seg.italic) span.style.fontStyle = "italic";
      if (seg.underline) span.style.textDecoration = "underline";
      if (seg.mono) span.classList.add("webui-story-mono");
      if (seg.link) {
        span.classList.add("webui-story-link");
        for (const key of ["command", "exist", "noun"]) if (seg.link[key]) span.dataset[key] = seg.link[key];
        span.title = seg.link.tooltip || seg.link.command || "";
      }
      return span;
    }

    function lineElement(line) {
      const record = typeof line === "string" ? { segments: [line] } : line;
      const row = element("div", "webui-story-line");
      if (record.background) row.style.backgroundColor = color(record.background);
      if (Number.isInteger(record.time)) row.append(element("span", "webui-story-time", timeText(record.time)));
      const text = element("span", "webui-story-text");
      for (const seg of record.segments) text.append(segment(seg));
      row.append(text);
      return row;
    }

    function removeFirst(container, count) {
      if (count <= 0) return;
      const range = document.createRange();
      range.setStartBefore(container.firstChild);
      range.setEndAfter(container.children[Math.min(count, container.childElementCount) - 1]);
      range.deleteContents();
    }

    function guessSize(s, chunk) {
      chunk.style.containIntrinsicSize = `auto ${Math.ceil(chunk.childElementCount * s.lineH * 1.15)}px`;
    }

    // Drops the oldest rows over max: whole chunks while they fit, then rows of
    // the chunk that is left, which may be the one holding the newest lines.
    function trim(s, max) {
      while (s.count > max) {
        const chunk = s.lines.firstElementChild;
        const rows = chunk.childElementCount, extra = s.count - max;
        if (rows <= extra) { s.observer?.unobserve(chunk); chunk.remove(); }
        else { removeFirst(chunk, extra); guessSize(s, chunk); }
        s.count -= Math.min(rows, extra);
      }
    }

    // Rows go into the last chunk until it holds CHUNK; its size while it is
    // out of view is guessed from its rows until the browser has drawn it.
    function appendRows(s, rows) {
      let chunk = s.lines.lastElementChild;
      let i = 0;
      while (i < rows.length) {
        if (!chunk || chunk.childElementCount >= CHUNK) {
          chunk = element("div", "webui-story-chunk");
          s.lines.append(chunk);
          s.observer?.observe(chunk);
        }
        const take = rows.slice(i, i + CHUNK - chunk.childElementCount);
        chunk.append(...take);
        i += take.length;
        s.count += take.length;
        guessSize(s, chunk);
      }
    }

    // Asks the owner for the lines from one serial on, once this render is
    // installed, so the event carries its generation. A refused request is
    // replayed like any other event. Without an answer in time, the lines this
    // viewer has are shown after a gap: an owner that cannot send them all must
    // not leave the window blank.
    function ask(s, from, first) {
      const asked = s.asked = { first, over: false };
      setTimeout(() => { if (s.asked === asked) emit(s.page, s.component, "history", { from }); }, 0);
      asked.timer = setTimeout(() => { asked.over = true; noteLine(s); update(s); }, HISTORY_WAIT_MS);
    }

    // Keeps the lines of a render held while a request waits, so a request
    // that gets no answer does not cost the viewer what it was sent meanwhile.
    // Runs of consecutive serials, oldest first, at most max lines in all.
    function keep(asked, first, lines, max) {
      const kept = asked.kept || (asked.kept = []);
      const last = kept[kept.length - 1];
      const end = last ? last.first + last.lines.length : 0;
      if (last && first >= last.first && first <= end) last.lines.push(...lines.slice(end - first));
      else kept.push({ first, lines: lines.slice() });
      let over = kept.reduce((sum, part) => sum + part.lines.length, 0) - max;
      while (over > 0) {
        const drop = Math.min(over, kept[0].lines.length);
        kept[0].lines.splice(0, drop);
        kept[0].first += drop;
        if (!kept[0].lines.length) kept.shift();
        over -= drop;
      }
    }

    function stopAsking(s) {
      if (s.asked) clearTimeout(s.asked.timer);
      s.asked = null;
    }

    function clear(s) {
      stopAsking(s);
      for (const chunk of s.lines.children) s.observer?.unobserve(chunk);
      s.lines.textContent = "";
      s.count = 0;
      s.liveLines.textContent = "";
      s.newSince = 0;
      s.matches = [];
      s.current = -1;
    }

    // Appends the lines this viewer has not shown. lines[0] is line number
    // props.serial of the story; anything before s.next is already here.
    function sync(s) {
      const props = s.component.props;
      const lines = props.lines || [];
      const first = props.serial || 0;
      const end = first + lines.length;
      const epoch = props.epoch ?? "";
      // The oldest line the owner could still send (props.floor); without
      // one, the oldest line in this render.
      const floor = Math.min(props.floor ?? first, first);
      if (epoch !== s.epoch || end < s.next) {
        clear(s);
        s.epoch = epoch;
        s.next = floor;
      }
      const max = props.max_lines || 2000;
      // Lines this viewer lacks that the owner left out of this render (a
      // viewer just opened, or renders were dropped while the pointer was
      // held): an owner that handles history is asked for those it would keep,
      // and the render waits. A render that starts earlier than the one that
      // asked is the answer, even when it does not reach all the way back.
      const wanted = Math.max(s.next, floor, end - max);
      if (first > wanted && bound(s.page, s.component.cid, "history")) {
        if (!s.asked) ask(s, wanted, first);
        if (!s.asked.over && first >= s.asked.first) {
          keep(s.asked, first, lines, max);
          return 0;
        }
      }
      // What held renders brought goes in with this one, in serial order, with
      // a gap wherever serials are missing.
      const parts = [...(s.asked?.kept || []), { first, lines }].sort((a, b) => a.first - b.first);
      stopAsking(s);
      const fresh = document.createDocumentFragment();
      const added = [];
      for (const part of parts) {
        let from = s.next - part.first;
        if (from < 0) {
          const gap = element("div", "webui-story-gap", `\u2026 ${-from} line${from === -1 ? "" : "s"} not shown \u2026`);
          fresh.append(gap);
          added.push(gap);
          from = 0;
        }
        for (const line of part.lines.slice(from)) {
          const row = lineElement(line);
          fresh.append(row);
          added.push(row);
        }
        s.next = Math.max(s.next, part.first + part.lines.length);
      }
      if (!added.length) return 0;
      appendRows(s, added);
      const live = document.createDocumentFragment();
      for (const row of added.slice(-(props.live_lines || 120))) live.append(row.cloneNode(true));
      s.liveLines.append(live);
      removeFirst(s.liveLines, s.liveLines.childElementCount - (props.live_lines || 120));
      if (s.count > max) {
        trim(s, max);
        if (s.matches.length) s.findStale = true;
      }
      if (!s.following) s.newSince += added.length;
      if (s.findQuery) s.findStale = true;
      return added.length;
    }

    function style(s) {
      const props = s.component.props;
      const root = s.root;
      root.style.fontFamily = props.font_family || "";
      root.style.fontSize = props.font_size ? `${props.font_size}px` : "";
      root.style.lineHeight = props.line_height ? String(props.line_height) : "";
      root.style.color = color(props.foreground);
      root.style.backgroundColor = color(props.background);
      root.style.setProperty("--webui-story-link", color(props.link_color) || "");
      root.style.setProperty("--webui-story-mono", props.mono_family || "");
      root.style.setProperty("--webui-story-accent", color(props.accent) || "");
      root.style.setProperty("--webui-story-padding", `${props.padding ?? 4}px`);
      root.classList.toggle("webui-story-times", props.timestamps === true);
      root.classList.toggle("webui-story-nowrap", props.wrap === "none");
      root.classList.toggle("webui-story-anywhere", props.wrap === "word_char");
      s.empty.textContent = props.placeholder || "";
      s.empty.hidden = !props.placeholder || s.lines.childElementCount > 0;
      if (s.splitAt === null) s.splitAt = props.split_at ?? 0.6;
    }

    // --- scrolling -----------------------------------------------------------
    const shown = s => s.root.isConnected && s.main.clientHeight > 0;
    const maxTop = s => Math.max(0, s.main.scrollHeight - s.main.clientHeight);
    const atEnd = s => maxTop(s) - s.main.scrollTop <= AT_END;

    function setTop(s, value) {
      s.main.scrollTop = value;
      s.setTop = s.main.scrollTop;
      s.top = s.setTop;
    }

    // Scrolled back, the view stays on its lines while the oldest go. The size
    // of a chunk out of view is a guess, so the lines lost above cannot be
    // added up: the line at the top of the view is noted and put back instead.
    function noteLine(s) {
      s.anchor = null;
      if (s.following || !shown(s)) return;
      const top = s.main.getBoundingClientRect().top;
      const below = element => element.getBoundingClientRect().bottom > top;
      const row = [...[...s.lines.children].find(below)?.children || []].find(below);
      if (row) s.anchor = { row, at: row.getBoundingClientRect().top - top };
    }

    function toNotedLine(s) {
      setTop(s, s.top);
      const anchor = s.anchor;
      if (!anchor) return;
      // Trimmed away itself: the oldest line left is the nearest to it.
      const moved = anchor.row.isConnected
        ? anchor.row.getBoundingClientRect().top - s.main.getBoundingClientRect().top - anchor.at : -s.top;
      if (Math.abs(moved) >= 1) {
        setTop(s, s.top + moved);
        if (s.anim) { s.anim.at += moved; s.anim.to += moved; }
      }
      anchor.top = s.setTop;
    }

    // A chunk above the view takes its real size only when the browser draws
    // it, a frame after the render: the noted line is put back then too, unless
    // the view has been scrolled since.
    function holdLine(s) {
      const anchor = s.anchor;
      if (!anchor?.row.isConnected || s.anim || s.held || !shown(s)) return;
      if (Math.abs(s.main.scrollTop - anchor.top) < 1) toNotedLine(s);
    }

    function toEnd(s) {
      if (!shown(s)) return;
      setTop(s, s.main.scrollHeight);
    }

    function layout(s) {
      const split = !s.following && !s.held && s.component?.props.split !== false;
      s.seam.hidden = s.liveBox.hidden = !split;
      s.main.style.flex = split ? `0 0 ${(s.splitAt * 100).toFixed(2)}%` : "";
      s.jump.hidden = s.following;
      s.jump.style.top = `${(s.findBar.hidden ? 0 : s.findBar.offsetHeight) + 8}px`;
      if (s.newSince > 0) s.jump.dataset.count = s.newSince > 999 ? "999+" : String(s.newSince);
      else delete s.jump.dataset.count;
      s.jump.title = s.newSince > 0
        ? `Return to live story (${s.newSince} newer line${s.newSince === 1 ? "" : "s"}) - Escape`
        : "Return to live story - Escape";
      if (split) s.liveBox.scrollTop = s.liveBox.scrollHeight;
    }

    function leaveLive(s) {
      if (!s.following) return;
      const top = s.main.scrollTop;
      s.following = false;
      s.newSince = 0;
      layout(s);
      setTop(s, top);
    }

    function goLive(s) {
      stopAnimation(s);
      s.following = true;
      s.newSince = 0;
      layout(s);
      toEnd(s);
    }

    function stopAnimation(s) {
      if (s.frame !== null) cancelAnimationFrame(s.frame);
      s.frame = null;
      s.anim = null;
      s.revealing = null;
    }

    // After a scroll ends: back at the newest, the split closes (on the
    // release, while a press is held: the scroll bar keeps its size).
    function settle(s, down) {
      if (down && !s.following && !s.held && atEnd(s)) goLive(s);
    }

    function scrollTo(s, target, smooth) {
      if (!shown(s)) return;
      if (target < s.main.scrollTop - 0.5) leaveLive(s);
      const goal = clamp(target, 0, maxTop(s));
      const from = s.anim ? s.anim.at : s.main.scrollTop;
      const down = goal > from;
      if (!smooth) { stopAnimation(s); setTop(s, goal); settle(s, down); return; }
      // A glide under way keeps its pace and takes the new goal.
      if (s.anim) Object.assign(s.anim, { to: goal, down });
      else s.anim = { at: from, to: goal, last: now(), down };
      if (s.frame === null) s.frame = requestAnimationFrame(() => animate(s));
    }

    function animate(s) {
      s.frame = null;
      const a = s.anim;
      if (!a) return;
      const t = now();
      const dt = Math.min(t - a.last, 100); // a stalled frame does not leap
      a.last = t;
      if (!shown(s)) { s.frame = requestAnimationFrame(() => animate(s)); return; }
      const left = a.to - a.at;
      a.at = Math.abs(left) < 1 ? a.to : a.at + left * (1 - Math.exp(-dt / GLIDE_MS));
      setTop(s, a.at);
      if (a.at !== a.to) { s.frame = requestAnimationFrame(() => animate(s)); return; }
      s.anim = null;
      settle(s, a.down);
      const row = s.revealing;
      s.revealing = null;
      if (row?.isConnected) revealRow(s, row, false);
    }

    function scrollBy(s, pixels, smooth) {
      if (!pixels || !shown(s)) return;
      if (pixels < 0) leaveLive(s);
      const base = s.anim ? s.anim.to : s.main.scrollTop;
      scrollTo(s, base + pixels, smooth);
    }

    function wheel(s, event) {
      if (event.ctrlKey || event.target.closest?.(".webui-story-find")) return;
      event.preventDefault();
      event.stopPropagation();
      s.userAt = s.touchedAt = now();
      s.revealing = null;
      if (event.deltaX && s.root.classList.contains("webui-story-nowrap")) s.main.scrollLeft += event.deltaX;
      if (!event.deltaY) return;
      // A mouse wheel moves by notches (deltaY 100 in Chrome, or lines or
      // pages); a touchpad moves by small pixel steps, followed as they come.
      const unit = event.deltaMode === 1 ? s.lineH : event.deltaMode === 2 ? s.main.clientHeight : 1;
      const notch = event.deltaMode !== 0 || Math.abs(event.deltaY) >= 50;
      const pixels = notch && event.deltaMode === 0 ? event.deltaY / 100 * WHEEL_LINES * s.lineH : event.deltaY * unit;
      scrollBy(s, pixels, notch);
    }

    // The scroll bar, a selection drag or the keys in the window moved it.
    function scrolled(s) {
      if (!s.root.isConnected || s.mounting || s.anim) return;
      if (Math.abs(s.main.scrollTop - s.setTop) < 1) return;
      // Held (a thumb dragged however slowly) it is the user's too.
      if (!s.held && now() - s.userAt > USER_MS) { s.setTop = s.top = s.main.scrollTop; return; }
      const down = s.main.scrollTop > s.setTop;
      s.setTop = s.top = s.main.scrollTop;
      if (s.following && !atEnd(s)) leaveLive(s);
      else settle(s, down);
    }

    function page(s, direction) {
      if (!shown(s)) return;
      if (direction < 0) leaveLive(s);
      scrollBy(s, direction * Math.max(s.main.clientHeight - s.lineH * 2, s.lineH), true);
    }

    // --- links ---------------------------------------------------------------
    function link(s, event, which) {
      const target = event.target.closest?.(".webui-story-link");
      if (!target || !s.root.contains(target) || !s.page || !s.component) return;
      if (which === "primary" && !document.getSelection()?.isCollapsed) return; // the end of a selection
      if (!bound(s.page, s.component.cid, "link")) return;
      event.preventDefault();
      event.stopPropagation();
      const payload = {
        button: which, text: target.textContent.slice(0, 4096),
        x: Math.round(event.clientX), y: Math.round(event.clientY), state: modifiers(event)
      };
      for (const key of ["command", "exist", "noun"]) if (target.dataset[key]) payload[key] = target.dataset[key];
      emit(s.page, s.component, "link", payload);
    }

    // --- find ----------------------------------------------------------------
    const highlights = () => window.CSS?.highlights && window.Highlight ? window.CSS.highlights : null;

    function openFind(s) {
      for (const other of states) if (other !== s && !other.findBar.hidden) closeFind(other, false);
      if (s.findBar.hidden) {
        // The page draws its controls anew each render: remember the one by its cid.
        const active = document.activeElement;
        s.findReturn = active && active !== document.body ? { element: active, cid: active.closest?.("[data-cid]")?.dataset.cid } : null;
      }
      s.findBar.hidden = false;
      layout(s);
      s.findInput.focus({ preventScroll: true });
      s.findInput.select();
      runFind(s, false);
    }

    function closeFind(s, refocus = true) {
      s.findBar.hidden = true;
      s.findQuery = "";
      s.matches = [];
      s.current = -1;
      const registry = highlights();
      registry?.delete("webui-story-find");
      registry?.delete("webui-story-find-current");
      layout(s);
      const back = s.findReturn;
      s.findReturn = null;
      if (!refocus || !back) return;
      let target = back.element.isConnected ? back.element : null;
      if (!target && back.cid && s.page?.element) {
        const holder = s.page.element.querySelector(`[data-cid="${CSS.escape(back.cid)}"]`);
        target = holder?.matches("input, textarea, select, button") ? holder : holder?.querySelector("input, textarea, select, button");
      }
      target?.focus({ preventScroll: true });
    }

    function rangeIn(text, at, length) {
      const walker = document.createTreeWalker(text, NodeFilter.SHOW_TEXT);
      let start = null, startOffset = 0, pos = 0, node;
      while ((node = walker.nextNode())) {
        const size = node.data.length;
        if (!start && at < pos + size) { start = node; startOffset = at - pos; }
        if (start && at + length <= pos + size) {
          return new StaticRange({ startContainer: start, startOffset, endContainer: node, endOffset: at + length - pos });
        }
        pos += size;
      }
      return null;
    }

    function runFind(s, keep) {
      const query = s.findInput.value;
      const was = keep && s.matches[s.current];
      s.findQuery = query;
      s.findStale = false;
      s.matches = [];
      if (query) {
        const needle = query.toLowerCase();
        for (const row of s.lines.querySelectorAll(".webui-story-line")) {
          const text = row.querySelector(".webui-story-text");
          if (!text) continue;
          const hay = text.textContent.toLowerCase();
          for (let at = hay.indexOf(needle); at >= 0; at = hay.indexOf(needle, at + needle.length)) {
            s.matches.push({ row, text, at, length: needle.length });
          }
        }
      }
      s.current = s.matches.length - 1; // the newest first
      if (was) {
        const same = s.matches.findIndex(m => m.row === was.row && m.at === was.at);
        if (same >= 0) s.current = same;
      }
      paintFind(s, !keep);
    }

    function stepFind(s, step) {
      if (s.findStale) runFind(s, true);
      if (!s.matches.length) return;
      s.current = (s.current + step + s.matches.length) % s.matches.length;
      paintFind(s, true);
    }

    function paintFind(s, reveal) {
      const n = s.matches.length;
      s.findCount.textContent = s.findQuery ? (n ? `${s.current + 1}/${n}` : "No match") : "";
      const registry = highlights();
      if (registry) {
        const ranges = s.matches.map(m => (m.range ||= rangeIn(m.text, m.at, m.length))).filter(Boolean);
        registry.set("webui-story-find", new window.Highlight(...ranges));
        const current = s.matches[s.current]?.range;
        if (current) registry.set("webui-story-find-current", new window.Highlight(current));
        else registry.delete("webui-story-find-current");
      }
      const match = s.matches[s.current];
      if (reveal && match && shown(s)) revealRow(s, match.row, true);
    }

    // Brings a row into view. Its place is measured against the pane: a chunk
    // is its rows' offset parent, so offsetTop would count from the chunk.
    // Chunks not yet drawn have guessed sizes, so a glide is checked again
    // where it ends.
    function revealRow(s, row, smooth) {
      s.revealing = null;
      const place = () => {
        const pane = s.main.getBoundingClientRect(), box = row.getBoundingClientRect();
        return { top: box.top - pane.top + s.main.scrollTop, height: box.height };
      };
      const at = place();
      if (at.top >= s.main.scrollTop && at.top + at.height <= s.main.scrollTop + s.main.clientHeight) return;
      leaveLive(s);
      scrollTo(s, place().top - s.main.clientHeight / 2, smooth);
      if (smooth && s.anim) s.revealing = row;
    }

    // --- keys ----------------------------------------------------------------
    // Where a key typed stays put rather than going to the command line.
    const FORWARD_KEEP = 'input:not([type="checkbox"]):not([type="radio"]):not([type="button"]):not([type="submit"])' +
      ':not([type="range"]):not([type="color"]):not([type="file"]), textarea, select, [contenteditable]:not([contenteditable="false"]),' +
      ' [role="menu"], [role="menuitem"], [role="listbox"], [popover]';

    function visible(s) {
      return s.root.isConnected && s.root.getClientRects().length > 0 && !s.root.closest("[hidden],[inert]");
    }

    // The story under the keys: the one holding the focus, else the last one
    // the pointer was over, else the largest.
    function storyFor(target) {
      let best = null;
      for (const s of states) {
        if (!visible(s)) continue;
        if (s.root.contains(target)) return s;
        if (!best || s.touchedAt > best.touchedAt ||
            (s.touchedAt === best.touchedAt && s.root.clientWidth * s.root.clientHeight > best.root.clientWidth * best.root.clientHeight)) best = s;
      }
      return best;
    }

    // Registered on window, so the page's own key handlers (menus, dialogs,
    // accelerators) see each key first and a key one of them used is left alone.
    // The release after a press in a story (wherever the pointer is then):
    // left at the newest, it is live again; else a split held back opens
    // now, the top line where it was.
    const release = () => {
      for (const s of states) {
        if (!s.held) continue;
        s.held = false;
        if (!s.root.isConnected) continue;
        if (!s.following && atEnd(s)) { goLive(s); continue; }
        const top = s.main.scrollTop;
        layout(s);
        setTop(s, top);
      }
    };
    document.addEventListener("pointerup", release, true);
    document.addEventListener("pointercancel", release, true);
    window.addEventListener("blur", release);

    window.addEventListener("keydown", event => {
      if (event.defaultPrevented || event.isComposing) return;
      const s = storyFor(event.target);
      if (!s?.component) return;
      const props = s.component.props;
      const ctrl = event.ctrlKey || event.metaKey;
      if (props.forward_typing && !ctrl && !event.altKey && [...event.key].length === 1) {
        const active = document.activeElement;
        // As in Saga, typing goes to the command line from anywhere that does
        // not take text itself: the page, the story, or a button or canvas
        // spot just clicked (the page's own refocus comes a round trip later).
        // Text boxes, choices, open menus and dialogs keep their keys, and a
        // space still presses a focused button, checkbox, radio or expander.
        const inStory = s.root.contains(active);
        const clicked = active && !inStory && s.page?.element?.contains(active) &&
          !active.closest?.(FORWARD_KEEP) && !document.querySelector("dialog[open]") &&
          !(event.key === " " && active.closest?.('button, [role="button"], a[href], input[type="checkbox"], input[type="radio"], summary'));
        if (!active || active === document.body || active === s.page?.element || (inStory && !s.findBar.contains(active)) || clicked) {
          const cid = s.page?.facilities?.focus;
          const holder = cid && s.page.element?.querySelector(`[data-cid="${CSS.escape(cid)}"]`);
          const input = holder?.matches("input, textarea") ? holder : holder?.querySelector("input, textarea");
          if (input && !input.disabled && !input.closest("[hidden],[inert]")) {
            // Focused during keydown, the input gets this key's character.
            input.focus({ preventScroll: true });
            const end = input.value.length;
            try { input.setSelectionRange(end, end); } catch { /* not a text input */ }
          }
          return;
        }
      }
      // Behind an open dialog the find bar could not take the focus: the key is left alone.
      const dialog = [...document.querySelectorAll("dialog[open]")].at(-1);
      if (ctrl && !event.altKey && !event.shiftKey && event.key.toLowerCase() === "f" && props.find !== false &&
          (!dialog || dialog.contains(s.root))) {
        event.preventDefault();
        openFind(s);
        return;
      }
      if (props.keys === false || document.querySelector("dialog[open]")) return;
      const target = event.target;
      if (target.closest?.('textarea, select, [contenteditable]:not([contenteditable="false"])')) return;
      if (target.closest?.(".webui-story-find")) return;
      let handled = true;
      if ((event.key === "PageUp" || event.key === "PageDown") && !ctrl && !event.altKey) page(s, event.key === "PageUp" ? -1 : 1);
      else if (ctrl && !event.altKey && event.key === "End") goLive(s);
      else if (ctrl && !event.altKey && event.key === "Home") { leaveLive(s); scrollTo(s, 0, true); }
      else if (event.key === "Escape" && !ctrl && !event.altKey && !s.following) goLive(s);
      else handled = false;
      if (handled) { s.userAt = now(); event.preventDefault(); }
    });

    // --- renders ---------------------------------------------------------------
    /** Adds the current render's new lines and puts the view where it belongs. */
    function update(s) {
      if (shown(s)) s.lineH = Number.parseFloat(getComputedStyle(s.lines).lineHeight) || s.lineH;
      sync(s);
      s.empty.hidden = !s.component.props.placeholder || s.lines.childElementCount > 0;
      if (s.component.props.split === false && !s.following) s.seam.hidden = s.liveBox.hidden = true;
      layout(s);
      if (!shown(s)) return;
      // A scroll in progress goes on from where it was drawn last.
      if (s.following) toEnd(s);
      else toNotedLine(s);
      if (!s.liveBox.hidden) s.liveBox.scrollTop = s.liveBox.scrollHeight;
    }

    /**
     * Records the focus, selection and scroll inside each story before the
     * page's DOM is replaced, and starts this render's list of hosts.
     * @param {Object} page Page about to render.
     */
    function capture(page) {
      page.storyMounts = [];
      if (!page.storyStates?.size) return;
      const selection = document.getSelection();
      for (const s of page.storyStates?.values() || []) {
        s.saved = null;
        if (!s.root.isConnected) continue;
        const saved = {};
        const active = document.activeElement;
        if (active && active !== document.body && s.root.contains(active)) {
          saved.focus = { element: active, start: active.selectionStart, end: active.selectionEnd };
        } else if (selection?.rangeCount && !selection.isCollapsed && (!active || active === document.body || active === page.element) &&
                   s.root.contains(selection.anchorNode) && s.root.contains(selection.focusNode)) {
          // Only a real selection, and only when no control outside has the
          // keyboard: putting a selection back takes the focus from an input.
          saved.selection = [selection.anchorNode, selection.anchorOffset, selection.focusNode, selection.focusOffset];
        }
        if (shown(s) && !s.anim && !s.following) s.top = s.main.scrollTop;
        noteLine(s);
        saved.liveTop = s.liveBox.scrollTop;
        s.saved = saved;
      }
    }

    /**
     * Moves each story into its new host, adds its new lines and puts back
     * the scroll position, selection and focus. Stories this render no longer
     * has are forgotten.
     * @param {Object} page Page whose new DOM is in the document.
     */
    function mount(page) {
      const kept = new Set();
      for (const { host, s } of page.storyMounts || []) {
        kept.add(s);
        s.mounting = true;
        try {
          host.append(s.root);
          style(s);
          update(s);
          const saved = s.saved;
          s.saved = null;
          if (saved?.focus?.element.isConnected) {
            saved.focus.element.focus({ preventScroll: true });
            if (Number.isInteger(saved.focus.start)) saved.focus.element.setSelectionRange(saved.focus.start, saved.focus.end);
          } else if (saved?.selection && saved.selection[0].isConnected && saved.selection[2].isConnected) {
            try { document.getSelection().setBaseAndExtent(...saved.selection); } catch { /* lines trimmed away */ }
          }
          if (s.findStale && !s.findBar.hidden) runFind(s, true);
        } finally {
          s.mounting = false;
        }
      }
      page.storyMounts = [];
      for (const [cid, s] of page.storyStates || []) if (!kept.has(s)) forget(page, cid, s);
    }

    /** Drops one story and everything that would keep its lines in memory. */
    function forget(page, cid, s) {
      stopAnimation(s);
      stopAsking(s);
      s.observer?.disconnect();
      if (!s.findBar.hidden) closeFind(s, false);
      page.storyStates.delete(cid);
      states.delete(s);
    }

    /**
     * Forgets every story of a page that closed.
     * @param {Object} page Page being retired.
     */
    function dispose(page) {
      for (const [cid, s] of page.storyStates || []) forget(page, cid, s);
    }

    return {
      /** Renders a host for the page's persistent story element. */
      story(page, component) {
        page.storyStates ||= new Map();
        let s = page.storyStates.get(component.cid);
        if (!s) {
          s = create(component.cid);
          page.storyStates.set(component.cid, s);
        }
        s.page = page;
        s.component = component;
        const host = common(node("div", "webui-story-host"), component);
        (page.storyMounts ||= []).push({ host, s });
        return host;
      },
      capture,
      mount,
      dispose
    };
  };
})();
