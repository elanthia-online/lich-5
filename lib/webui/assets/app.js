(() => {
  "use strict";

  const VERSION = "2.55.0";
  const pagesNode = document.getElementById("pages");
  const statusNode = document.getElementById("status");
  const notifications = document.getElementById("notifications");
  const announcer = document.getElementById("announcer");
  const pages = new Map();
  // Script app windows share the service, not its entire page catalog. Dialogs
  // advertise their eligible parent pages using server-owned opaque addresses.
  const requestedPage = new URLSearchParams(window.location.search).get("page");
  let socket;
  let reconnectDelay = 250;
  let nextRequest = 0;
  let lastNotch = null; // the wheel notch a scroll part took last: see the bare-page redirect
  const pending = new Map();
  // A stale-generation refusal means the server never evaluated the intent:
  // the browser sent it against a tree the server had already replaced. Each
  // replay goes out against the newer tree just installed, so it is refused
  // again only when the page changed once more while it was in flight. One
  // replay lost clicks whenever two renders landed back to back; this bounds
  // a render storm instead. Tab selection keeps its own deadline.
  const STALE_REPLAY_LIMIT = 5;
  // Tree shapes, and sibling alignments between two trees, per delivered tree.
  // Trees are not changed once installed, except for properties a viewer can
  // change, which neither reads.
  const shapeCache = new WeakMap();
  const alignmentCache = new WeakMap();
  // Upper bound on the cells the sibling alignments between one pair of trees
  // may compute together; past it nothing more aligns, so a control in a change
  // that large is refused rather than guessed. ViewerStore::SiblingAlignment::CELL_LIMIT.
  const ALIGNMENT_CELL_LIMIT = 1000000;
  // Properties a viewer can change (contract scope :viewer, in any component);
  // left out of content digests in every component, like
  // ViewerStore::VIEWER_PROPERTIES, which assets_spec checks this against.
  const VIEWER_PROPERTIES = new Set(["checked", "cursor", "expanded", "open", "pointer_position", "popup_position", "position",
    "scroll_position", "scroll_position_x", "scroll_request", "scroll_revision", "scroll_revision_x", "scroll_to", "selected", "sort", "value"]);

  // Retain bounded, short-lived intent snapshots. Correlation numbers carry
  // no server routing authority; every retry is validated against a new tree.
  function dropPending(request) {
    window.clearTimeout(pending.get(request)?.timer);
    pending.delete(request);
  }

  /** Drops matching retry records and their timers, including secret-bearing submissions. */
  function discardPending(predicate) {
    for (const [request, record] of pending) if (predicate(record)) dropPending(request);
  }

  /** Finds a stable identity in the accepted tree; absent controls cannot receive a retry. */
  function findComponent(component, cid) {
    if (component.cid === cid) return component;
    for (const child of component.children || []) {
      const found = findComponent(child, cid);
      if (found) return found;
    }
  }

  /**
   * Records the shape of a delivered tree: each component's parent, children
   * and position among them, the digest of its step (a keyed child's ID
   * segment, which never moves; an unkeyed child's whole visible content, every
   * property but VIEWER_PROPERTIES throughout its subtree) and its type and
   * label. Unkeyed components take positional IDs (TreeBuilder#component), so
   * an inserted or removed sibling hands an ID to a neighbour; locateControl
   * aligns content instead. Mirrors ViewerStore#control_identities.
   * @param {Object} tree Delivered page tree.
   * @returns {{root: string, parentOf: Map<string, string>, childrenOf: Map<string, string[]>,
   *   indexOf: Map<string, number>, stepOf: Map<string, string>, signOf: Map<string, string>, keyed: Set<string>}} Shape of the tree.
   */
  function treeShape(tree) {
    const cached = shapeCache.get(tree);
    if (cached) return cached;
    const digests = new Map();
    // Digest of a subtree's visible content: every property a viewer cannot change.
    const deep = node => {
      let value = digests.get(node);
      if (value === undefined) {
        const visible = Object.keys(node.props || {}).filter(name => !VIEWER_PROPERTIES.has(name)).sort()
          .map(name => [name, node.props[name]]);
        value = digestText(`${canonicalJSON([node.type, visible])}|${(node.children || []).map(deep).join(",")}`);
        digests.set(node, value);
      }
      return value;
    };
    const shape = { root: tree.cid, parentOf: new Map(), childrenOf: new Map(), indexOf: new Map(), stepOf: new Map(), signOf: new Map(), keyed: new Set() };
    const visit = node => {
      shape.signOf.set(node.cid, JSON.stringify([node.type, node.props?.label ?? null]));
      const children = node.children || [];
      shape.childrenOf.set(node.cid, children.map(child => child.cid));
      children.forEach((child, index) => {
        shape.parentOf.set(child.cid, node.cid);
        shape.indexOf.set(child.cid, index);
        // A keyed step's own ID segment (its type and key), which stays put
        // when an unkeyed ancestor's position changes.
        const segment = child.cid.startsWith(`${node.cid}/`) ? child.cid.slice(node.cid.length + 1) : child.cid;
        if (child.props?.key != null) shape.keyed.add(child.cid);
        shape.stepOf.set(child.cid, child.props?.key != null ? `k${segment}` : `c${deep(child)}`);
        visit(child);
      });
    };
    visit(tree);
    shapeCache.set(tree, shape);
    return shape;
  }

  /**
   * Aligns two sibling sequences the way a diff aligns lines, and reports only
   * what every longest alignment agrees on. An element is followed when every
   * longest common subsequence matches it, and always to the same element. An
   * element whose content occurs nowhere on the other side may be paired
   * inside a stretch between followed elements that holds only such elements:
   * by position when the stretch is as long on both sides, otherwise where its
   * kind occurs once on each side, in order. An element whose content still
   * occurs on the other side (it moved) is never paired by position, and it
   * blocks its stretch. Mirrors ViewerStore::SiblingAlignment.map.
   * @param {string[]} earlier Step digests of the earlier siblings.
   * @param {string[]} later Step digests of the later siblings.
   * @param {{cells: number}} budget Cells left for this pair of trees, spent here.
   * @param {?Array<string[]>} [kinds] Kinds (type and label) of the earlier and later siblings.
   * @returns {Array<?number>} Index in later for each earlier sibling, or null.
   */
  function alignSiblings(earlier, later, budget, kinds = null) {
    const same = (left, right) => left.length === right.length && left.every((step, index) => step === right[index]);
    if (same(earlier, later)) return earlier.map((_step, index) => index);
    // Only elements whose content the other side also has can match; leaving
    // the rest out changes no longest alignment and keeps changed rows cheap.
    const laterSteps = new Set(later);
    const olds = earlier.map((_step, index) => index).filter(index => laterSteps.has(earlier[index]));
    const shared = new Set(olds.map(index => earlier[index]));
    const news = later.map((_step, index) => index).filter(index => shared.has(later[index]));
    const left = olds.map(index => earlier[index]);
    const right = news.map(index => later[index]);
    const found = same(left, right) ? { followed: left.map((_step, index) => index) } : longestMatches(left, right, budget);
    if (!found) return earlier.map(() => null);
    // An element whose content the other side also has is used whether or not
    // a longest alignment matched it: one that moved must not be paired with
    // whatever took its old place.
    const followed = earlier.map(() => null);
    const oldUsed = earlier.map(() => false);
    const newUsed = later.map(() => false);
    olds.forEach((index, at) => {
      followed[index] = found.followed[at] === null ? null : news[found.followed[at]];
      oldUsed[index] = true;
    });
    news.forEach(index => { newUsed[index] = true; });
    const anchors = [[-1, -1]];
    followed.forEach((at, index) => { if (at !== null) anchors.push([index, at]); });
    anchors.push([earlier.length, later.length]);
    for (let next = 1; next < anchors.length; next += 1) {
      const [oldFrom, newFrom] = anchors[next - 1];
      const [oldTo, newTo] = anchors[next];
      const stretchOld = [];
      const stretchNew = [];
      for (let index = oldFrom + 1; index < oldTo; index += 1) stretchOld.push(index);
      for (let index = newFrom + 1; index < newTo; index += 1) stretchNew.push(index);
      if (!stretchOld.length || stretchOld.some(index => oldUsed[index]) || stretchNew.some(index => newUsed[index])) continue;
      if (stretchOld.length === stretchNew.length) {
        stretchOld.forEach((index, at) => { followed[index] = stretchNew[at]; });
      } else if (kinds) {
        // A kind (type and label) that occurs once on each side of the
        // stretch pairs, when every such pair keeps its order.
        const once = (indexes, side) => {
          const groups = new Map();
          indexes.forEach(index => groups.set(kinds[side][index], (groups.get(kinds[side][index]) || []).concat(index)));
          return new Map([...groups].filter(([, group]) => group.length === 1).map(([kind, group]) => [kind, group[0]]));
        };
        const earlierOnce = once(stretchOld, 0);
        const laterOnce = once(stretchNew, 1);
        const pairs = [...earlierOnce].filter(([kind]) => laterOnce.has(kind)).map(([kind, index]) => [index, laterOnce.get(kind)]).sort((a, b) => a[0] - b[0]);
        if (pairs.every((pair, at) => at === 0 || pairs[at - 1][1] < pair[1])) pairs.forEach(([index, at]) => { followed[index] = at; });
      }
    }
    return followed;
  }


  /**
   * Longest common subsequences of two sequences, computed in a band around
   * the diagonal that widens until it holds every longest one (an alignment
   * drifting k diagonals away needs at least k edits).
   * @param {string[]} earlier Earlier sequence.
   * @param {string[]} later Later sequence.
   * @param {{cells: number}} budget Cells left for this pair of trees, spent here.
   * @returns {?{followed: Array<?number>, oldUsed: boolean[], newUsed: boolean[]}} The partner every
   *   longest alignment gives each earlier element, and whether some longest alignment matches each
   *   earlier and later element; null once the budget is spent.
   */
  function longestMatches(earlier, later, budget) {
    const n = earlier.length;
    const m = later.length;
    for (let width = Math.max(8, Math.abs(n - m)); ; width *= 2) {
      budget.cells -= 2 * (2 * width + 1) * (n + 1);
      if (budget.cells < 0) return null;
      const band = (reverse, same) => {
        const table = Array.from({ length: n + 1 }, () => new Array(2 * width + 1).fill(-1));
        const read = (i, j) => i < 0 || i > n || j < 0 || j > m || Math.abs(j - i) > width ? -1 : table[i][j - i + width];
        for (let row = 0; row <= n; row += 1) {
          const i = reverse ? n - row : row;
          const from = Math.max(i - width, 0);
          const to = Math.min(i + width, m);
          for (let column = from; column <= to; column += 1) {
            const j = reverse ? to - (column - from) : column;
            const step = reverse ? 1 : -1;
            let value = 0;
            if (!(reverse ? i === n || j === m : i === 0 || j === 0)) {
              const diagonal = table[i + step][j - i + width];
              value = Math.max(read(i + step, j), read(i, j + step));
              if (diagonal >= 0 && same(i, j)) value = Math.max(value, diagonal + 1);
            }
            table[i][j - i + width] = value;
          }
        }
        return read;
      };
      const forward = band(false, (i, j) => earlier[i - 1] === later[j - 1]);
      const length = forward(n, m);
      // A band as wide as the longer sequence holds the whole table.
      if (n + m - 2 * length > width && width < Math.max(n, m)) continue;
      const backward = band(true, (i, j) => earlier[i] === later[j]);
      const followed = new Array(n).fill(null);
      const oldUsed = new Array(n).fill(false);
      const newUsed = new Array(m).fill(false);
      for (let i = 0; i < n; i += 1) {
        const partners = [];
        let skipped = -1;
        for (let j = Math.max(i - width, 0); j <= Math.min(i + width + 1, m); j += 1) {
          skipped = Math.max(skipped, forward(i, j) + backward(i + 1, j));
          if (j < m && earlier[i] === later[j] && forward(i, j) + 1 + backward(i + 1, j + 1) === length) {
            partners.push(j);
            newUsed[j] = true;
          }
        }
        oldUsed[i] = partners.length > 0;
        if (partners.length === 1 && skipped < length) followed[i] = partners[0];
      }
      return { followed, oldUsed, newUsed };
    }
  }

  /**
   * Finds where a control of an earlier tree is in a newer one, by aligning
   * its siblings, then its parent's siblings and so on up to the page
   * (alignSiblings). A keyed step is found by its key alone, wherever it
   * moved; an unkeyed step whose content changed is paired, with the same type
   * and label, only where nothing around it moved or is ambiguous, so an
   * unkeyed row that moved is not followed (rows that move take keys). A retry (strict) is also
   * refused when a sibling next to the control vanished and another of the same
   * type and label now stands in its place, among its own siblings and, while
   * it is the only child of an unkeyed wrapper, the wrapper's: in a flat list
   * the line a control follows is what tells rows apart. Typed text does not
   * use this, so an error line removed next to a field keeps it. Without keys,
   * look-alikes that match in every visible way trading places, and a row
   * replaced by a different one in the same place, cannot be told apart.
   * Mirrors ViewerStore::ControlIdentities#locate.
   * @param {string} cid The control's ID in the earlier tree.
   * @param {Object} from Earlier tree.
   * @param {Object} to Newer tree.
   * @param {boolean} [strict=false] Refuse when a neighbour was replaced (retries, toggles, button focus).
   * @returns {?string} The control's ID in the newer tree, or null when it is gone or not distinguishable.
   */
  function locateControl(cid, from, to, strict = false) {
    if (!from || !to) return null;
    const before = treeShape(from);
    const after = treeShape(to);
    let pairs = alignmentCache.get(from);
    if (!pairs) alignmentCache.set(from, pairs = new WeakMap());
    let alignments = pairs.get(to);
    // All alignments between one pair of trees share one budget.
    if (!alignments) pairs.set(to, alignments = { maps: new Map(), budget: { cells: ALIGNMENT_CELL_LIMIT } });
    const found = new Map([[before.root, after.root]]);
    const alignment = (parent, target) => {
      // Kind pairing serves values only (see below), so a retry's alignment is
      // kept apart from a value's.
      const key = `${strict ? "s" : "p"}\u0000${parent}\u0000${target}`;
      if (!alignments.maps.has(key)) {
        const olds = before.childrenOf.get(parent);
        const news = after.childrenOf.get(target);
        // A keyed sibling is found by its key alone, wherever it moved, and
        // never takes part in aligning the unkeyed ones: a component whose key
        // changed is a new one.
        const oldFree = olds.map((_cid, index) => index).filter(index => !before.keyed.has(olds[index]));
        const newFree = news.map((_cid, index) => index).filter(index => !after.keyed.has(news[index]));
        // Pairing a changed sibling by its kind in an uneven stretch serves
        // values only: for a retry, a row edited and a row replaced look the
        // same, and running a click on the replacement is worse than refusing.
        const unkeyed = alignSiblings(oldFree.map(index => before.stepOf.get(olds[index])), newFree.map(index => after.stepOf.get(news[index])), alignments.budget,
          strict ? null : [oldFree.map(index => before.signOf.get(olds[index])), newFree.map(index => after.signOf.get(news[index]))]);
        const byKey = new Map(news.map((cid, index) => [cid, index]).filter(([cid]) => after.keyed.has(cid)).map(([cid, index]) => [after.stepOf.get(cid), index]));
        const map = olds.map(old => (before.keyed.has(old) ? byKey.get(before.stepOf.get(old)) ?? null : null));
        oldFree.forEach((index, at) => { map[index] = unkeyed[at] === null ? null : newFree[unkeyed[at]]; });
        alignments.maps.set(key, map);
      }
      return alignments.maps.get(key);
    };
    const walk = id => {
      if (found.has(id)) return found.get(id);
      const parent = before.parentOf.get(id);
      const target = parent === undefined ? null : walk(parent);
      let result = null;
      if (target !== null) {
        const at = alignment(parent, target)[before.indexOf.get(id)];
        const candidate = at === null ? null : after.childrenOf.get(target)[at];
        if (candidate !== null && (after.stepOf.get(candidate) === before.stepOf.get(id) || after.signOf.get(candidate) === before.signOf.get(id))) result = candidate;
      }
      found.set(id, result);
      return result;
    };
    const target = walk(cid);
    if (target === null || !strict) return target;
    // A sibling at was vanished and one of its type and label now stands at now.
    const replaced = (olds, news, map, was, now) => was >= 0 && was < olds.length && now >= 0 && now < news.length &&
      map[was] === null && after.signOf.get(news[now]) === before.signOf.get(olds[was]);
    for (let id = cid; ;) {
      const parent = before.parentOf.get(id);
      if (parent === undefined || before.keyed.has(id)) return target;
      const olds = before.childrenOf.get(parent);
      const news = after.childrenOf.get(found.get(parent));
      const map = alignment(parent, found.get(parent));
      const index = before.indexOf.get(id);
      const at = map[index];
      if (replaced(olds, news, map, index - 1, at - 1) || replaced(olds, news, map, index + 1, at + 1)) return null;
      if (olds.length !== 1) return target;
      id = parent;
    }
  }

  /**
   * Serializes a value with object keys sorted, so equal content digests equally
   * whatever order its properties arrived in.
   * @param {*} value JSON-compatible value.
   * @returns {string} Canonical JSON.
   */
  function canonicalJSON(value) {
    if (Array.isArray(value)) return `[${value.map(canonicalJSON).join(",")}]`;
    if (value && typeof value === "object") {
      return `{${Object.keys(value).sort().map(name => `${JSON.stringify(name)}:${canonicalJSON(value[name])}`).join(",")}}`;
    }
    return JSON.stringify(value ?? null);
  }

  /**
   * Digests text to a short string (two 32-bit lanes), for positions that
   * would otherwise repeat the content of every sibling before a component.
   * @param {string} text Text to digest.
   * @returns {string} Digest.
   */
  function digestText(text) {
    let first = 0x811c9dc5, second = 0x01000193 ^ text.length;
    for (let index = 0; index < text.length; index += 1) {
      const code = text.charCodeAt(index);
      first = Math.imul(first ^ code, 0x01000193);
      second = Math.imul(second ^ code, 0x5bd1e995) ^ (second >>> 15);
    }
    return `${(first >>> 0).toString(36)}.${(second >>> 0).toString(36)}`;
  }

  /** Identifies indexed tab destinations independently of paint-only changes. */
  function tabIdentity(component) {
    return JSON.stringify([component.props.names, component.props.headers?.map(header => header.key),
      (component.children || []).filter(child => !child.placement?.tab_action).map(child => [child.cid, child.slot])]);
  }

  /** Navigation intent expires or retires as soon as its original destination becomes unavailable. */
  function canRetryTab(page, component, record) {
    const index = record.message.payload.index;
    if (!component || component.type !== "tabs" || Date.now() >= record.tabSelection.deadline ||
        tabIdentity(component) !== record.tabSelection.identity || !bound(page, component.cid, "select") ||
        component.props.disabled || component.props.hidden || component.props.show_tabs === false ||
        (component.props.selected ?? 0) === index || component.props.headers?.[index]?.hidden ||
        component.props.headers?.[index]?.disabled) return false;
    const element = [...page.element.querySelectorAll("[data-cid]")].find(child => child.dataset.cid === component.cid);
    return !!element && !element.closest("[hidden],[inert]");
  }

  /**
   * Serializes host measurements using content or outer-frame dimensions explicitly.
   * @param {boolean} content Whether dimensions describe the client area.
   * @returns {string} JSON dimensions and desktop position.
   */
  function windowGeometry(content) {
    return JSON.stringify({
      width: content ? window.innerWidth : window.outerWidth,
      height: content ? window.innerHeight : window.outerHeight,
      position: [window.screenX, window.screenY]
    });
  }

  /** Removes the previous render's timer and resize listener before replacement or closure. */
  function stopWindowGeometry(page) {
    window.clearInterval(page.geometryTimer);
    if (page.reportGeometry) window.removeEventListener("resize", page.reportGeometry);
    page.reportGeometry = null;
  }

  /** Retires native state observation with its owning rendered page. */
  function stopWindowState(page) {
    if (page.reportWindowState) window.removeEventListener("lich-window-state", page.reportWindowState);
    page.reportWindowState = null;
  }

  /** Reports measured native minimize/restore transitions, independently of page visibility. */
  function trackWindowState(page, component) {
    stopWindowState(page);
    if (requestedPage && page.address !== requestedPage) return;
    if (!bound(page, component.cid, "window_state") || !window.lichNativeWindow) return;
    page.reportWindowState = () => {
      const minimized = window.lichNativeWindow.minimized;
      if (typeof minimized !== "boolean" || minimized === page.lastWindowMinimized) return;
      page.lastWindowMinimized = minimized;
      emit(page, component, "window_state", { minimized });
    };
    window.addEventListener("lich-window-state", page.reportWindowState);
    page.reportWindowState();
  }

  // A saved position can name a display that is gone. A window gets this many
  // tries, half a second apart, to bring its title bar back after opening. A
  // window no display shows also needs the launch switch in browser_launcher.rb.
  const TITLE_FIT_ATTEMPTS = 5;
  const TITLE_FIT_INTERVAL = 500;
  const TITLE_BAR = 32;
  const TITLE_GRIP = 100;

  /**
   * Moves a window whose title bar cannot be reached onto the display the browser
   * assigns it, which is the nearest one when no display contains it. Coordinates
   * come from the browser, so display scaling needs no conversion.
   * @returns {boolean} Whether the title bar was already reachable.
   */
  function fitTitleBar() {
    const { screen, screenX: x, screenY: y, outerWidth: width, outerHeight: height } = window;
    if (!(screen?.availWidth > 0 && screen.availHeight > 0)) return true;
    const left = screen.availLeft ?? 0, top = screen.availTop ?? 0;
    const right = left + screen.availWidth, bottom = top + screen.availHeight;
    const across = Math.min(x + width, right) - Math.max(x, left);
    const down = Math.min(y + TITLE_BAR, bottom) - Math.max(y, top);
    if (across >= Math.min(TITLE_GRIP, width) && down >= TITLE_BAR / 2) return true;
    // The top left corner wins when the window is larger than the display.
    window.moveTo(Math.max(left, Math.min(x, right - width)), Math.max(top, Math.min(y, bottom - height)));
    return false;
  }

  /**
   * Brings an opening window's title bar back if the move at first render did not,
   * which can happen while the window is still opening. Once the title bar can be
   * reached, a window the user moves is left alone. It keeps its own timer because
   * trackPageGeometry replaces the launcher's geometry poll, and every render
   * restarts the poll of a script window.
   */
  function settleTitleBar(attempts = TITLE_FIT_ATTEMPTS) {
    window.setTimeout(() => {
      if (!fitTitleBar() && attempts > 1) settleTitleBar(attempts - 1);
    }, TITLE_FIT_INTERVAL);
  }

  /**
   * Whether the window is completely off the display the browser assigns it, which
   * is where Windows parks a minimized one. That is not a place the user chose, so
   * it is never reported. Page visibility cannot tell: it changes after the move,
   * and a window merely covered by another one is hidden too.
   */
  function windowParked() {
    const { screen, screenX: x, screenY: y, outerWidth: width, outerHeight: height } = window;
    // Lich's own window reports positions from a different origin than its screen.
    if (window.lichNativeWindow || !(screen?.width > 0 && screen.height > 0)) return false;
    const { availLeft = 0, availTop = 0, availWidth = screen.width, availHeight = screen.height } = screen;
    // A taskbar can sit on any edge, and a window over it is still on the display.
    const barX = screen.width - availWidth, barY = screen.height - availHeight;
    return x + width <= availLeft - barX || x >= availLeft + availWidth + barX ||
      y + height <= availTop - barY || y >= availTop + availHeight + barY;
  }

  // Native windows may preserve either outer size (launcher) or content size
  // (fixed artwork). Meter renders must not reset the last observed geometry.
  function trackWindowGeometry(page, component, content) {
    stopWindowGeometry(page);
    if (!content) page.geometryRestored = true; // Launcher launch flags already describe its outer frame.
    // Lich's own window keeps its title bar on a display itself, and reports
    // positions from a different origin than the page's screen values.
    if (!content && !window.lichNativeWindow && !page.titleChecked) {
      page.titleChecked = true;
      fitTitleBar();
      // The first result settles nothing: the window can still be opening.
      settleTitleBar();
    }
    if (content && !page.geometryRestored) {
      page.geometryRestored = true;
      try {
        const saved = JSON.parse(component.props.value);
        if ([saved.width, saved.height].every(n => Number.isInteger(n) && n > 0 && n <= 65536)) {
          window.resizeTo(saved.width + window.outerWidth - window.innerWidth,
            saved.height + window.outerHeight - window.innerHeight);
        }
      } catch (_) { /* Missing or invalid hints leave the browser's size intact. */ }
    }
    page.reportGeometry = () => {
      // A held newer tree makes any report against this one stale.
      if (page.deferredRender || windowParked()) return;
      const current = windowGeometry(content);
      if (current === page.lastGeometry) return;
      page.lastGeometry = current;
      // Kept so a stale refusal of this request can forget the value (receive).
      page.geometryRequest = emit(page, component, "change", { value: current }) ? nextRequest : null;
    };
    window.addEventListener("resize", page.reportGeometry);
    page.geometryTimer = window.setInterval(page.reportGeometry, 500);
  }

  // One geometry reporter per host window. Keep legacy hidden geometry fields
  // working while every page also reports typed measurements to core. Only the
  // requested root owns desktop geometry; an in-window dialog cannot resize it.
  function naturalPageSize(element, requestedWidth) {
    const previous = { width: element.style.width, height: element.style.height, minHeight: element.style.minHeight };
    try {
      // A viewport-sized allocation is not the contents' minimum. Collapse
      // only the root while measuring; child requests and overflow still count.
      element.style.width = "0px";
      element.style.height = "0px";
      element.style.minHeight = "0px";
      const width = element.scrollWidth;
      // Wrapped content's height depends on its allocated width. Measure it
      // at the requested width after deriving the independent width minimum.
      element.style.width = `${Math.max(width, requestedWidth)}px`;
      return { width, height: element.scrollHeight };
    } finally {
      Object.assign(element.style, previous);
    }
  }

  /** Reports typed root geometry and applies each explicit resize request only once. */
  function trackPageGeometry(page, component) {
    if (requestedPage && page.address !== requestedPage) return;
    const reportsGeometry = bound(page, component.cid, "configure");
    // Minima govern the host even when the script does not subscribe to geometry.
    if (!reportsGeometry && !Number.isFinite(component.props.min_width) && !Number.isFinite(component.props.min_height)) return;
    const legacyReport = page.reportGeometry;
    stopWindowGeometry(page);
    page.reportGeometry = (event) => {
      // Launch dimensions are not minima. An explicitly unscrolled table
      // also retains its contents' requisition, as a naked GTK TreeView does.
      if (event?.type === "resize") {
        const natural = page.unscrolledTableMinimum ? naturalPageSize(page.element,
          Math.max(window.innerWidth, component.props.min_width || 0)) : { width: 0, height: 0 };
        const width = Math.max(window.innerWidth, component.props.min_width || 0, natural.width);
        const height = Math.max(window.innerHeight, component.props.min_height || 0, natural.height);
        const attempt = `${window.innerWidth},${window.innerHeight}->${width},${height}`;
        if (width !== window.innerWidth || height !== window.innerHeight) {
          if (page.minimumResizeAttempt !== attempt) {
            page.minimumResizeAttempt = attempt;
            window.resizeTo(width + window.outerWidth - window.innerWidth,
              height + window.outerHeight - window.innerHeight);
          }
        } else page.minimumResizeAttempt = null;
      }
      legacyReport?.();
      if (!reportsGeometry || windowParked()) return;
      const payload = { width: Math.round(window.innerWidth), height: Math.round(window.innerHeight),
        position: [Math.round(window.screenX), Math.round(window.screenY)] };
      const nativeMonitors = window.lichNativeWindow?.monitors;
      const screen = window.screen;
      payload.monitors = nativeMonitors || (screen?.width > 0 && screen?.height > 0 ? {
        source: "browser", screens: [{ x: Math.round(screen.left ?? screen.availLeft ?? 0),
          y: Math.round(screen.top ?? screen.availTop ?? 0), width: Math.round(screen.width), height: Math.round(screen.height),
          primary: false, active: true }]
      } : { source: "unavailable", screens: [] });
      const signature = JSON.stringify(payload);
      if (signature === page.lastPageGeometry) return;
      page.lastPageGeometry = signature;
      emit(page, component, "configure", payload);
    };
    window.addEventListener("resize", page.reportGeometry);
    page.geometryTimer = window.setInterval(page.reportGeometry, 250);
    // The launch position arrives as this property too, and can name a place no
    // display shows. The launcher has already started its own check, and Lich's
    // own window keeps its title bar on a display itself.
    if (!page.titleChecked) {
      page.titleChecked = true;
      if (component.props.position?.length === 2 && !window.lichNativeWindow) settleTitleBar();
    }
    window.requestAnimationFrame(() => {
      if (!page.element?.isConnected) return;
      let requestedResize = false;
      if (!page.geometryRestored) {
        const size = component.props.size;
        const position = component.props.position;
        // GTK requested dimensions refer to the client area. Chrome's launch
        // flags use the outer frame, so add the measured decoration once.
        if (size?.[0] > 0 && size?.[1] > 0) {
          const natural = naturalPageSize(page.element, Math.max(size[0], component.props.min_width || 0));
          const height = Math.max(size[1], component.props.min_height || 0, natural.height);
          window.resizeTo(Math.max(size[0], component.props.min_width || 0, natural.width) + window.outerWidth - window.innerWidth,
            height + window.outerHeight - window.innerHeight);
          requestedResize = true;
        }
        if (position?.length === 2) window.moveTo?.(...position);
        page.geometryRestored = true;
      }
      // A script may explicitly request another resize. The id distinguishes
      // that action from an ordinary meter render and from replayed renders.
      const request = component.props.resize_request;
      if (request && request.id !== page.lastResizeRequest) {
        page.lastResizeRequest = request.id;
        const natural = naturalPageSize(page.element, Math.max(request.size[0], component.props.min_width || 0));
        const width = Math.max(request.size[0], component.props.min_width || 0, natural.width);
        const height = Math.max(request.size[1], component.props.min_height || 0, natural.height);
        window.resizeTo(width + window.outerWidth - window.innerWidth,
          height + window.outerHeight - window.innerHeight);
        requestedResize = true;
      }
      // Enforce partial or changed minima on first display and every render,
      // retaining the other axis and larger user geometry. An explicit request
      // already clamps both minima; do not compete with that asynchronous resize
      // using the old host measurements. Repeated host refusals are deduplicated.
      page.reportGeometry?.(requestedResize ? undefined : { type: "resize" });
    });
  }

  /** Creates a DOM node with literal textContent; supplied text is never parsed as HTML. */
  function node(tag, className, text) {
    const result = document.createElement(tag);
    if (className) result.className = className;
    if (text !== undefined) result.textContent = String(text);
    return result;
  }

  /** Applies validated common properties; it does not accept arbitrary CSS or HTML source. */
  function common(element, component) {
    const props = component.props || {};
    if (component.type === "button") nativeTextStyle(element, props);
    element.dataset.cid = component.cid;
    element.dataset.componentType = component.type;
    if (props.presentation_role) element.dataset.presentationRole = props.presentation_role;
    if (props.width_groups?.length) element.dataset.widthGroups = props.width_groups.join(" ");
    element.hidden = props.hidden === true;
    if (["stack", "button", "text"].includes(component.type)) element.style.opacity = props.opacity ?? "";
    if ("disabled" in element) element.disabled = props.disabled === true;
    if (props.disabled) element.inert = true;
    if (props.tooltip) element.title = props.tooltip;
    if (props.cursor_hint) {
      element.dataset.cursorHint = props.cursor_hint;
      element.style.setProperty("--webui-cursor-hint", props.cursor_hint);
    } else {
      delete element.dataset.cursorHint;
      element.style.removeProperty("--webui-cursor-hint");
    }
    if (props.a11y_label) element.setAttribute("aria-label", props.a11y_label);
    if (props.a11y_description) element.setAttribute("aria-description", props.a11y_description);
    if (props.a11y_role) element.setAttribute("role", props.a11y_role);
    ["align", "emphasis", "tone"].forEach((name) => {
      if (props[name]) element.classList.add(`${name}-${props[name]}`);
    });
    if (component.type === "button" && ["start", "center", "end"].includes(props.align)) {
      element.style.alignSelf = props.align === "center" ? "center" : `flex-${props.align}`;
      element.style.justifySelf = props.align;
    }
    if (Number.isFinite(props.margin)) element.style.margin = `${props.margin}px`;
    else if (props.margin) for (const side of ["top", "right", "bottom", "left"]) {
      element.style[`margin${side[0].toUpperCase()}${side.slice(1)}`] = `${props.margin[side] || 0}px`;
    }
    if (Number.isFinite(props.width) && props.width >= 0) element.style.width = `${props.width}px`;
    if (Number.isFinite(props.min_width)) element.style.minWidth = `${props.min_width}px`;
    if (component.type === "button" && props.width === undefined && Number.isFinite(props.min_width) &&
        ["start", "center", "end"].includes(props.align)) element.style.width = "max-content";
    if (Number.isFinite(props.height) && props.height >= 0) element.style.height = `${props.height}px`;
    if (Number.isFinite(props.min_height) && props.min_height >= 0) element.style.minHeight = `${props.min_height}px`;
    if (Number.isFinite(props.max_height) && props.max_height >= 0) element.style.maxHeight = `${props.max_height}px`;
    if (props.fill && ["stack", "columns", "table", "split", "group"].includes(component.type)) {
      element.style.flex = "1"; element.style.minHeight = `${props.min_height || 0}px`; element.style.height = "0px";
    }
    return element;
  }

  /** Equalizes page-local width requests, including overlapping horizontal groups. */
  function equalizeWidthGroups(page) {
    const root = page.element;
    const members = [...root.querySelectorAll("[data-width-groups]")];
    if (!members.length) return;
    const authored = new Map(members.map(element => [element, {
      width: element.style.width, minimum: element.style.minWidth
    }]));
    let scheduled = false;
    const measure = () => {
      scheduled = false;
      if (!root.isConnected || page.element !== root) return;
      // Measure all intrinsic requests in one layout pass, without touching live inputs.
      const fragment = document.createDocumentFragment();
      const probes = members.map(element => {
        const clone = element.cloneNode(true), base = authored.get(element);
        clone.hidden = false;
        clone.setAttribute("aria-hidden", "true");
        clone.style.position = "absolute";
        clone.style.visibility = "hidden";
        clone.style.width = "max-content";
        clone.style.maxWidth = "none";
        clone.style.minWidth = base.minimum;
        if (/^\d+(?:\.\d+)?px$/.test(base.width)) {
          clone.style.minWidth = base.minimum ? `max(${base.minimum}, ${base.width})` : base.width;
        }
        // A cloned checked radio must never join and deselect its live group.
        for (const node of [clone, ...clone.querySelectorAll("[id],input[name]")]) {
          node.removeAttribute("id");
          if (node.tagName === "INPUT") node.removeAttribute("name");
        }
        fragment.append(clone);
        return clone;
      });
      root.append(fragment);
      const widths = probes.map(probe => Math.min(65_536, Math.ceil(probe.getBoundingClientRect().width)));
      probes.forEach(probe => probe.remove());
      const parents = new Map();
      const find = key => {
        if (!parents.has(key)) parents.set(key, key);
        let root = key;
        while (parents.get(root) !== root) root = parents.get(root);
        while (key !== root) { const next = parents.get(key); parents.set(key, root); key = next; }
        return root;
      };
      const groups = members.map(element => element.dataset.widthGroups.split(" "));
      groups.forEach(keys => keys.slice(1).forEach(key => parents.set(find(key), find(keys[0]))));
      const maxima = new Map();
      groups.forEach((keys, index) => {
        const key = find(keys[0]);
        maxima.set(key, Math.max(maxima.get(key) || 0, widths[index]));
      });
      members.forEach((element, index) => {
        const width = maxima.get(find(groups[index][0]));
        const base = authored.get(element).minimum;
        element.style.minWidth = width > 0 ? (base ? `max(${base}, ${width}px)` : `${width}px`) : base;
      });
    };
    const schedule = () => {
      if (!scheduled) { scheduled = true; window.requestAnimationFrame(measure); }
    };
    schedule();
    if (window.ResizeObserver) {
      const observer = new window.ResizeObserver(schedule);
      observer.observe(root);
      (page.layoutObservers ||= []).push(observer);
    }
    document.fonts?.ready.then(schedule);
  }

  /** Checks the delivered event allowlist before sending a control interaction. */
  function bound(page, cid, event) {
    return (page.bindings[cid] || []).includes(event);
  }

  /**
   * Extracts the wire value rather than presentation text (notably editable-select labels).
   * @param {?HTMLElement} control Rendered control, or null when it is absent.
   * @returns {*} Current scalar value, or null when the control is absent.
   */
  function controlValue(control) {
    if (!control) return null;
    // A numeric control supplies its own bounded value, the same calculation
    // its blur clamp uses, for a submit that skips blur.
    if (control.boundedValue) return control.boundedValue();
    if (control.choiceValue) return control.choiceValue();
    if (control.type === "checkbox") return control.checked;
    if (control.type === "number" || control.type === "range") return control.valueAsNumber;
    return control.value;
  }

  /**
   * Reads a control's in-progress value for carrying across a render. A numeric
   * field that still has focus keeps what the user has typed so far,
   * unclamped; clamping happens on blur and at submit. Typed text is carried
   * as text, so a render does not rewrite what is still being typed. While
   * its text is still the formatted display, focused or not, the field's
   * precise value is carried rather than the rounded text.
   * @param {?HTMLElement} control Rendered control, or null when it is absent.
   * @returns {*} Current draft value, or null when the control is absent.
   */
  function draftValue(control) {
    if (control?.boundedValue && control === control.ownerDocument.activeElement) {
      const text = control.typedText?.();
      if (text != null) return text;
      return control.choiceValue ? control.choiceValue() : control.valueAsNumber;
    }
    return controlValue(control);
  }

  /** Retires unsent wheel movement when its attachment closes or disconnects. */
  function clearWheel(page) {
    if (page.wheelFrame != null) window.cancelAnimationFrame(page.wheelFrame);
    page.wheelFrame = null;
    page.wheelBatches = [];
  }

  /** Sends ordered, bounded chunks against the current tree, never an old DOM closure. */
  function flushWheel(page) {
    const batches = page.wheelBatches || [];
    clearWheel(page);
    for (const batch of batches) {
      const component = page.tree && findComponent(page.tree, batch.cid);
      const element = page.element && [page.element, ...page.element.querySelectorAll("[data-cid]")].find(node => node.dataset.cid === batch.cid);
      if (!component || !element || !bound(page, batch.cid, "scroll") || component.props.disabled ||
          element.closest("[hidden],[inert]")) continue;
      let { x, y } = batch;
      while (x || y) {
        const scale = Math.min(1, 65536 / Math.max(Math.abs(x), Math.abs(y)));
        const dx = Math.round(x * scale), dy = Math.round(y * scale);
        emit(page, component, "scroll", { delta_x: dx, delta_y: dy, state: batch.state, ...batch.point });
        x -= dx; y -= dy;
      }
    }
  }

  /** Coalesces only compatible wheel movement; modifier/direction transitions retain order. */
  function queueWheel(page, component, x, y, state, point = {}) {
    if (!Number.isFinite(x) || !Number.isFinite(y) || (!x && !y)) return;
    const direction = `${Math.sign(x)}:${Math.sign(y)}:${Math.abs(x) > Math.abs(y)}`;
    let batches = page.wheelBatches ||= [];
    let last = batches.at(-1);
    const compatible = last && last.cid === component.cid && last.state === state && last.direction === direction &&
      last.point.x === point.x && last.point.y === point.y;
    // Bound unsent segments and sums without dropping accumulated movement.
    // Saturation flushes through the standing server bounds, never bypassing them.
    if (batches.length >= 256 || (compatible && Math.max(Math.abs(last.x + x), Math.abs(last.y + y)) > 16777216)) {
      flushWheel(page);
      batches = page.wheelBatches;
      last = null;
    }
    if (last && compatible) {
      last.x += x; last.y += y;
    } else batches.push({ cid: component.cid, x, y, state, direction, point });
    if (page.wheelFrame == null) page.wheelFrame = window.requestAnimationFrame(() => flushWheel(page));
  }

  /**
   * Counts UTF-8 bytes in serialized JSON without allocating a second byte buffer.
   * @param {string} text JSON text (unpaired surrogates have already been escaped).
   * @returns {number} Encoded byte count.
   */
  function utf8Bytes(text) {
    let size = 0;
    for (const character of text) {
      const code = character.codePointAt(0);
      size += code <= 0x7f ? 1 : code <= 0x7ff ? 2 : code <= 0xffff ? 3 : 4;
    }
    return size;
  }

  // Defaults match Contract::WIRE_LIMITS; the greeting supplies server limits.
  let wireLimits = { message_bytes: 2097152, event_payload_bytes: 524288, submission_bytes: 1048576 };

  // Kept in parity with Contract lifecycle events by contract_foundation_spec.
  const LIFECYCLE_EVENTS = new Set(["attach", "detach", "close", "dismiss", "focus", "blur", "pointer_press", "tab_pointer", "window_state"]);
  // Input-scope terminals exclude runtime close and row/widget drag payloads.
  const TERMINAL_EVENTS = new Set(["activate", "submit", "response", "row_activate", "region_activate", "surface_activate", "link"]);

  /**
   * Sends a bound event with the delivered generation and its server-declared input scope.
   * Keeps at most 256 intent snapshots totaling 8 MiB for 30 seconds and one correlated stale-tree retry.
   * The latest tab navigation may retry through repeated redraws within its original 30-second deadline.
   * Sensitive snapshots are released by clear_sensitive, expiry, closure, or disconnect.
   * Counts serialized message bytes once and updates a local subtotal during eviction.
   * @param {Object} page Viewer state containing bindings, controls, and submission scopes.
   * @param {Object} component Component whose bound event is being emitted.
   * @param {string} event Bound event name.
   * @param {Object} payload Event data checked against the payload byte budget.
   * @param {Object|null} previous Retained intent for replay, otherwise null.
   * @returns {boolean} True only when the event was written to the socket.
   */
  function emit(page, component, event, payload = {}, previous = null) {
    if (!socket || socket.readyState !== WebSocket.OPEN || page.disconnected || !bound(page, component.cid, event)) return false;
    if ((component.props.sensitive || component.type === "password_input") &&
        !TERMINAL_EVENTS.has(event) && Object.prototype.hasOwnProperty.call(payload, "value")) return false;
    if (!previous && !["scroll", "scrolled", "configure", "window_state"].includes(event)) flushWheel(page);
    if (event !== "configure" && !LIFECYCLE_EVENTS.has(event) && (component.props.disabled || page.element?.hidden)) return false;
    const message = {
      type: "event", page: page.address, cid: component.cid, event,
      generation: page.generation, payload, request: ++nextRequest
    };
    const scope = page.submissions[component.cid];
    if (scope && TERMINAL_EVENTS.has(event)) {
      message.submission = previous ? previous.message.submission : scope.map(cid => controlValue(page.controls.get(cid)));
    }
    // Measure the actual serialized UTF-8 bytes, including Unicode and escaping,
    // before advancing draft baselines or retaining a retry snapshot.
    const serialized = JSON.stringify(message);
    const messageBytes = utf8Bytes(serialized);
    if (messageBytes > wireLimits.message_bytes ||
        utf8Bytes(JSON.stringify(payload)) > wireLimits.event_payload_bytes ||
        (message.submission && utf8Bytes(JSON.stringify(message.submission)) > wireLimits.submission_bytes)) {
      notify("This change is too large to send. Your edits are retained; reduce the input size and retry.", "error");
      return false;
    }
    const liveText = component.type === "text_input" && event === "change" && !component.props.sensitive;
    const toggle = component.type === "checkbox" || component.type === "toggle";
    // A table shows its own selection, cursor and checkbox cells before the
    // server has them; captureRenderState holds them until a render names them.
    const tableHold = component.type === "table" && ["selection_change", "cursor_change", "cell_edit"].includes(event);
    const tabSelection = component.type === "tabs" && event === "select";
    if (tabSelection) discardPending(record => record.tabSelection && record.message.page === page.address && record.message.cid === component.cid);
    // Only the newest live edit may be retried. Earlier callbacks may still
    // finish, but their render acknowledges an older request and cannot own
    // the current draft or caret. This also bounds typing to one retained edit.
    if (liveText) discardPending(record => record.liveText && record.message.page === page.address && record.message.cid === component.cid);
    // A sent toggle is no longer an unsent draft. A callback may reset it to
    // the previous server value; the render that acknowledges the request
    // shows that. Until then the retained record keeps the sent state through
    // redraws built before the server applied it (see captureRenderState).
    // A replay must keep the replacement tree's baseline: its DOM may still
    // show the old server value, which must not become a fabricated local edit.
    if (!previous && event === "change" && toggle) {
      page.bases?.set(component.cid, payload.value);
    }
    if (scope && TERMINAL_EVENTS.has(event)) {
      // A submitted draft becomes the comparison baseline. Otherwise a server
      // clearing an initially empty field looks like an unrelated redraw and
      // the client restores the just-submitted text (sbounty's Create form).
      // Retrying a retained snapshot is not a new edit of the current controls.
      scope.forEach((cid, index) => {
        if (!previous) discardPending(record => record.liveText && record.message.page === page.address && record.message.cid === cid);
        const control = page.controls.get(cid);
        if (!previous && control && control.type !== "password" && control.dataset?.sensitive !== "true") {
          page.bases?.set(cid, message.submission[index]);
        }
      });
    }
    // Scroll is a fresh measurement, not replayable user intent.
    if (!["scrolled", "pointer_motion"].includes(event)) {
      let retained = [...pending.values()].reduce((sum, record) => sum + record.bytes, 0);
      while (pending.size >= 256 || retained + messageBytes > 8 * 1024 * 1024) {
        const oldest = pending.keys().next().value;
        retained -= pending.get(oldest).bytes;
        dropPending(oldest);
      }
      const record = { message: JSON.parse(JSON.stringify(message)), scope: scope ? [...scope] : [],
        attempt: previous ? previous.attempt + 1 : 0, replay: false, liveText, toggle: toggle && event === "change", tableHold, bytes: messageBytes,
        // The control the user acted on, so a retry against a newer tree goes to
        // it wherever it now is, and never to a control that took its ID.
        origin: previous ? previous.origin : { cid: component.cid, tree: page.tree } };
      if (tabSelection) record.tabSelection = previous?.tabSelection || { identity: tabIdentity(component), deadline: Date.now() + 30000 };
      if (event === "widget_drop") record.dragSourceKey = previous?.dragSourceKey || findComponent(page.tree, payload.source)?.props.drag_source;
      record.timer = window.setTimeout(() => dropPending(message.request), record.tabSelection ? record.tabSelection.deadline - Date.now() : 30000);
      pending.set(message.request, record);
    }
    socket.send(serialized);
    return true;
  }

  function appendChildren(page, component, parent) {
    (component.children || []).forEach((child) => parent.append(render(page, child)));
    return parent;
  }

  // Allocation observers belong to one render and never outlive its page.
  function observeAllocation(page, element, work) {
    window.requestAnimationFrame(work);
    if (window.ResizeObserver) {
      const observer = new window.ResizeObserver(work);
      observer.observe(element);
      (page.layoutObservers ||= []).push(observer);
    }
  }

  const modifiers = event => (event.shiftKey ? 1 : 0) | (event.ctrlKey ? 4 : 0) | (event.altKey ? 8 : 0);

  // The mouse wheel glides in every scrolling list and keeps
  // its place through redraws, as in the story window. A page is rebuilt at
  // every render (a script's page several times a second), so a scroll box,
  // a scrollable table or a menu list was a new element each time: it showed
  // its top until its place was put back a frame later, and the browser's own
  // smooth scroll, running on the old element, stopped. Each such list keeps
  // where it is and where the wheel is taking it under its component ID
  // (page.glideScroll, followed to the next tree like other per-control state).
  // A wheel notch moves that goal by three lines, as the story's does, and
  // each frame covers a share of what is left (45 ms time constant), so more
  // notches only move the goal. restore() puts each list the new render built
  // back where it was before the page is painted.
  const glide = (() => {
    const GLIDE_MS = 45;
    const NOTCH_LINES = 3;
    const NOTCH_PX = 50; // pixel steps from here up are a wheel's notches, below it a touchpad's
    const clamp = (value, low, high) => Math.min(Math.max(value, low), high);
    const range = element => Math.max(element.scrollHeight - element.clientHeight, 0);
    const lineHeight = element => {
      const style = window.getComputedStyle(element);
      const line = parseFloat(style.lineHeight);
      if (Number.isFinite(line) && line > 0) return line;
      const size = parseFloat(style.fontSize);
      return Number.isFinite(size) && size > 0 ? size * 1.35 : 18;
    };
    const states = page => page.glideScroll ||= new Map();
    const elements = page => page.glideElements ||= new Map();

    /** Whether something between the target and the list scrolls this way itself (a textarea, a story, an unmanaged box). */
    function innerScroller(target, list, deltaY) {
      for (let element = target; element && element !== list; element = element.parentElement) {
        if (!(element instanceof HTMLElement) || element.scrollHeight <= element.clientHeight) continue;
        if (!/auto|scroll/.test(window.getComputedStyle(element).overflowY)) continue;
        if (deltaY > 0 ? element.scrollTop < range(element) - 1 : element.scrollTop > 1) return true;
      }
      return false;
    }

    /**
     * Moves what the browser would have moved sideways: taking a diagonal
     * swipe for its vertical part cancels the whole event.
     */
    function across(event) {
      if (!event.deltaX) return;
      for (let element = event.target; element; element = element.parentElement) {
        if (!(element instanceof HTMLElement) || element.scrollWidth <= element.clientWidth) continue;
        if (element !== document.scrollingElement && !/auto|scroll/.test(window.getComputedStyle(element).overflowX)) continue;
        const room = element.scrollWidth - element.clientWidth;
        if (event.deltaX > 0 ? element.scrollLeft >= room - 0.5 : element.scrollLeft <= 0.5) continue;
        const unit = event.deltaMode === 1 ? lineHeight(element) : event.deltaMode === 2 ? element.clientWidth : 1;
        element.scrollLeft += event.deltaX * unit;
        return;
      }
    }

    function wheel(page, cid, element, event, owns) {
      if (event.defaultPrevented || event.ctrlKey || event.shiftKey || !event.deltaY || !element.isConnected) return;
      if (owns && !owns(event)) return;
      // A focused number box steps on the wheel; cancelling the event would stop that.
      if (event.target instanceof HTMLInputElement && event.target.type === "number" && event.target === document.activeElement) return;
      if (elements(page).get(cid) !== element || element.closest("[hidden],[inert]")) return;
      const max = range(element);
      if (max <= 0 || innerScroller(event.target, element, event.deltaY)) return;
      const state = states(page).get(cid);
      const base = state?.gliding ? state.to : element.scrollTop;
      // At its end already: the wheel goes on to whatever holds the list.
      if (event.deltaY > 0 ? base >= max - 0.5 : base <= 0.5) return;
      event.preventDefault();
      event.stopPropagation();
      across(event);
      // A mouse wheel moves by notches (deltaY 100 in Chrome, or lines or
      // pages); a touchpad moves by small pixel steps, followed as they come.
      // A notch never moves less than the largest small step, or a fling would
      // speed up as it slowed past NOTCH_PX.
      const unit = event.deltaMode === 1 ? lineHeight(element) : event.deltaMode === 2 ? element.clientHeight : 1;
      const notch = event.deltaMode !== 0 || Math.abs(event.deltaY) >= NOTCH_PX;
      const pixels = notch && event.deltaMode === 0
        ? Math.sign(event.deltaY) * Math.max(Math.abs(event.deltaY) / 100 * NOTCH_LINES * lineHeight(element), NOTCH_PX)
        : event.deltaY * unit;
      const to = clamp(base + pixels, 0, max);
      // A small step during a glide moves its goal: set at once, it would
      // skip the rest of the glide in one frame (a fling slowing below 50 px,
      // an accelerated wheel).
      if (notch || state?.gliding) {
        states(page).set(cid, { pos: state?.gliding ? state.pos : element.scrollTop, to, gliding: true });
        run(page);
      } else {
        element.scrollTop = to;
        states(page).set(cid, { pos: element.scrollTop, to: element.scrollTop, gliding: false });
      }
    }

    /** One frame loop per page moves every gliding list, whichever element holds it now. */
    function run(page) {
      if (page.glideFrame != null) return;
      let last = performance.now();
      const step = now => {
        page.glideFrame = null;
        const share = 1 - Math.exp(-Math.max(now - last, 0) / GLIDE_MS);
        last = Math.max(now, last);
        let more = false;
        states(page).forEach((state, cid) => {
          if (!state.gliding) return;
          const element = elements(page).get(cid);
          if (!element?.isConnected || !element.getClientRects().length) {
            state.gliding = false;
            state.pos = state.to;
            return;
          }
          state.to = Math.min(state.to, range(element));
          state.pos += (state.to - state.pos) * share;
          if (Math.abs(state.to - state.pos) < 0.5) {
            state.pos = state.to;
            state.gliding = false;
          } else more = true;
          element.scrollTop = state.pos;
        });
        if (more) page.glideFrame = window.requestAnimationFrame(step);
      };
      page.glideFrame = window.requestAnimationFrame(step);
    }

    return {
      /**
       * Takes the wheel in one scrolling list and follows its place under cid.
       * @param {Object} page Owning page.
       * @param {string} cid Component ID the place is kept under.
       * @param {HTMLElement} element The list's scrolling element in this render.
       * @param {{owns?: Function}} [options] owns(event) false leaves a wheel to the list's own children.
       */
      attach(page, cid, element, { owns } = {}) {
        elements(page).set(cid, element);
        // Until restore() puts it back, focusing an entry must not scroll it
        // (WebKit scrolls a focused element into view after the restore).
        element.keepsScroll = states(page).has(cid);
        element.addEventListener("wheel", event => wheel(page, cid, element, event, owns), { passive: false });
        // The scroll bar, the keys or a focused entry moved it: it is there now.
        element.addEventListener("scroll", () => {
          if (!element.isConnected || elements(page).get(cid) !== element || element.keepsScroll) return;
          const state = states(page).get(cid);
          if (state?.gliding) return;
          states(page).set(cid, { pos: element.scrollTop, to: element.scrollTop, gliding: false });
        }, { passive: true });
        // A key or a press on the list or its scroll bar takes over from the
        // wheel: the glide stops where it is, so the frame loop does not pull
        // the list back from where they move it. Focus alone does not stop it,
        // since a held-open menu focuses its entry again at every render.
        const halt = event => {
          if (event.type === "keydown" && ["Shift", "Control", "Alt", "Meta"].includes(event.key)) return;
          if (elements(page).get(cid) !== element) return;
          const state = states(page).get(cid);
          if (!state?.gliding) return;
          states(page).set(cid, { pos: element.scrollTop, to: element.scrollTop, gliding: false });
        };
        element.addEventListener("keydown", halt, { capture: true });
        element.addEventListener("pointerdown", halt, { capture: true });
      },
      /**
       * Before a render: where each list is now. A key, a focused entry or the
       * scroll bar may have moved it since the last frame, and its scroll event
       * has not come yet; the replaced list would take that move with it.
       */
      capture(page) {
        page.glideElements?.forEach((element, cid) => {
          if (!element.isConnected || element.keepsScroll || !element.getClientRects().length) return;
          element.captureAcross?.();
          const state = states(page).get(cid), top = element.scrollTop;
          if (state ? !state.gliding && state.pos !== top : top > 0) states(page).set(cid, { pos: top, to: top, gliding: false });
        });
      },
      /** After a render: every list back where it was, before it is painted. */
      restore(page) {
        elements(page).forEach((element, cid) => {
          if (!element.isConnected) {
            elements(page).delete(cid);
            return;
          }
          const state = states(page).get(cid);
          if (state && element.getClientRects().length) {
            // Across first: the scroll event this restore fires is reported, and
            // a box that scrolls both ways (a map) would be reported at 0 across.
            element.restoreAcross?.();
            element.scrollTop = state.pos;
          }
          element.keepsScroll = false;
        });
      },
      /** The place kept for cid, or undefined. */
      position(page, cid) {
        return page.glideScroll?.get(cid)?.pos;
      },
      /** Forgets cid's place (the script asked for a position, or the list was closed). */
      forget(page, cid) {
        page.glideScroll?.delete(cid);
      },
      /** Forgets the place of root and every list inside it (a menu opened afresh starts at its top). */
      forgetWithin(page, root) {
        if (!root) return;
        page.glideElements?.forEach((element, cid) => {
          if (element === root || root.contains(element)) page.glideScroll?.delete(cid);
        });
      }
    };
  })();

  // Families are inert until this bootstrap supplies their explicit capabilities.
  // They receive the owning page at render time, never the page map or socket.
  const families = Object.freeze(window.LichWebUIRendererFamilies);
  for (const name of ["menus", "layout", "display", "inputs", "table", "story"]) {
    if (typeof families?.[name] !== "function") throw new Error(`Missing renderer family: ${name}`);
  }
  const renderers = {};
  const menusRenderers = families.menus({
    node, common, emit, appendChildren, render, compositeColor, surfacePayload, glide
  });
  const { hideSubmenus, captureMenuNavigation, restoreMenuNavigation, contextMenuFocus, hideContextMenu, showContextMenu } = menusRenderers;
  const layoutRenderers = families.layout({
    node, common, emit, appendChildren, render, observeAllocation, requestedPage, holdPointer, compositeColor, modifiers, acceptRender, glide
  });
  const displayRenderers = families.display({
    node, common, bound, emit, observeAllocation, nativeTextStyle, compositeColor, surfacePayload, showContextMenu
  });
  const inputsRenderers = families.inputs({
    node, common, emit, appendChildren, findComponent, trackWindowGeometry, nativeTextStyle, renderers
  });
  const tableRenderers = families.table({
    node, common, bound, emit, compositeColor, holdPointer, acceptRender, findComponent, controlValue, glide
  });
  const storyRenderers = families.story({ node, common, bound, emit, compositeColor, holdPointer, modifiers });
  Object.assign(renderers, {
    expander: layoutRenderers.expander,
    page: layoutRenderers.page,
    group: menusRenderers.group,
    stack: layoutRenderers.stack,
    columns: layoutRenderers.columns,
    grid: layoutRenderers.grid,
    scroll: layoutRenderers.scroll,
    tabs: layoutRenderers.tabs,
    divider: layoutRenderers.divider,
    overlay: layoutRenderers.overlay,
    split: layoutRenderers.split,
    log: displayRenderers.log,
    text: displayRenderers.text,
    markdown: displayRenderers.markdown,
    progress: displayRenderers.progress,
    button: inputsRenderers.button,
    checkbox: inputsRenderers.checkbox,
    toggle: inputsRenderers.toggle,
    radio_option: inputsRenderers.radio_option,
    radio: inputsRenderers.radio,
    textarea: inputsRenderers.textarea,
    text_input: inputsRenderers.text_input,
    password_input: inputsRenderers.password_input,
    slider: inputsRenderers.slider,
    number_input: inputsRenderers.number_input,
    select: inputsRenderers.select,
    image: displayRenderers.image,
    composite: displayRenderers.composite,
    table: tableRenderers.table,
    dialog: layoutRenderers.dialog,
    story: storyRenderers.story
  });

  // Adapted from Nisugi's individual DOM style assignments. Native consumers
  // supply validated properties; no markup or CSS source is interpreted.
  function nativeTextStyle(element, props) {
    if (props.font_size !== undefined) element.style.fontSize = `${props.font_size}${props.font_unit || "pt"}`;
    if (props.font_family) element.style.fontFamily = props.font_family;
    if (props.font_style) element.style.fontStyle = props.font_style;
    if (props.foreground) element.style.color = compositeColor(props.foreground);
    if (props.background) element.style.backgroundColor = compositeColor(props.background);
  }

  /** Converts validated RGBA channels or semantic tones to a renderer-owned CSS color. */
  function compositeColor(value) {
    if (value && typeof value === "object" && "r" in value) return `rgba(${value.r}, ${value.g}, ${value.b}, ${value.a})`;
    const tone = typeof value === "string" ? value : value?.tone;
    return ({ neutral: "CanvasText", positive: "#27833e", caution: "#b57900", danger: "#b12a2a" })[tone] || "CanvasText";
  }

  /** Converts pointer coordinates back to original image pixels and includes an optional region ID. */
  function surfacePayload(event, surface, scale, button) {
    const bounds = surface.getBoundingClientRect();
    const modifiers = ["ctrl", "shift", "alt", "meta"].filter(key => event[`${key}Key`]);
    const payload = { x: Math.round((event.clientX - bounds.left) / scale),
      y: Math.round((event.clientY - bounds.top) / scale), button, modifiers };
    const region = event.target.closest?.(".composite-region");
    if (region) payload.region = region.dataset.region;
    return payload;
  }

  const widgetCoordinate = value => Math.max(-65536, Math.min(65536, Math.round(value)));

  /** Measures only the destination's declared children, in contract order. */
  function widgetAllocations(element, component) {
    const origin = element.getBoundingClientRect();
    const children = new Map([...element.querySelectorAll("[data-cid]")].map(child => [child.dataset.cid, child]));
    return (component.children || []).map(child => {
      const rect = children.get(child.cid)?.getBoundingClientRect();
      return { cid: child.cid, y: widgetCoordinate((rect?.top ?? origin.top) - origin.top),
        height: Math.max(0, Math.min(65536, Math.round(rect?.height || 0))) };
    });
  }

  /** Dispatches by contract type, leaving an explicit diagnostic node for unsupported types. */
  function render(page, component) {
    const inherited = page.renderDisabled;
    page.renderDisabled = inherited || component.props.disabled === true;
    if (page.renderDisabled) component = { ...component, props: { ...component.props, disabled: true } };
    try {
      return renderComponent(page, component);
    } finally {
      page.renderDisabled = inherited;
    }
  }

  /** Renders one effective component while recursive children inherit its sensitivity. */
  function renderComponent(page, component) {
    const renderer = renderers[component.type];
    if (!renderer) {
      const error = common(node("div", "renderer-error", `Renderer not implemented: ${component.type}`), component);
      error.dataset.error = "renderer_not_implemented";
      return error;
    }
    const element = renderer(page, component);
    // Keep widget transfers in this viewer and generation. Browser text/files
    // never authorize a drop, and nested targets consume only their own surface.
    if (component.props.drag_source && !component.props.disabled) {
      element.draggable = true;
      element.dataset.widgetDragSource = "true";
      element.addEventListener("pointerdown", () => holdPointer(page));
      element.addEventListener("dragstart", event => {
        if (event.target.closest("[data-widget-drag-source]") !== element || !element.isConnected) return;
        event.stopPropagation();
        page.widgetDrag = { source: component.cid, generation: page.generation };
        page.rowDragging = true; // Reuse render deferral through native dragend/drop.
        holdPointer(page);
        event.dataTransfer.effectAllowed = "move";
        event.dataTransfer.setData("application/x-lich-widget", component.cid);
      });
      element.addEventListener("dragend", () => { page.widgetDrag = null; });
    }
    if (component.props.drag_destination && bound(page, component.cid, "widget_drop")) {
      element.dataset.widgetDragDestination = "true";
      const accepts = event => page.widgetDrag?.generation === page.generation && !component.props.disabled &&
        element.isConnected && !element.closest("[hidden],[inert]") && event.target.closest("[data-widget-drag-destination]") === element;
      element.addEventListener("dragover", event => {
        if (!accepts(event)) return;
        event.preventDefault(); event.stopPropagation();
        event.dataTransfer.dropEffect = "move";
      });
      element.addEventListener("drop", event => {
        if (!accepts(event)) return;
        event.preventDefault(); event.stopPropagation();
        const source = page.widgetDrag.source;
        page.widgetDrag = null;
        const origin = element.getBoundingClientRect();
        emit(page, component, "widget_drop", { source, x: widgetCoordinate(event.clientX - origin.left),
          y: widgetCoordinate(event.clientY - origin.top), allocations: widgetAllocations(element, component) });
      });
    }

    if (bound(page, component.cid, "pointer_enter") || bound(page, component.cid, "pointer_leave")) {
      page.hoveredComponents ||= new Set();
      const rememberPointer = event => { page.hoverPointer = { x: event.clientX, y: event.clientY }; };
      element.addEventListener("pointermove", rememberPointer);
      element.addEventListener("pointerenter", event => {
        rememberPointer(event);
        // Suppressed enters must not poison hover tracking when re-enabled.
        if (component.props.disabled || page.element?.hidden) return;
        if (page.hoveredComponents.has(component.cid)) return;
        page.hoveredComponents.add(component.cid);
        emit(page, component, "pointer_enter");
      });
      const leave = event => {
        if (!element.isConnected || page.restoringFocus) return;
        if (event) rememberPointer(event);
        const point = page.hoverPointer;
        if (point && element.contains(document.elementFromPoint(point.x, point.y))) return;
        if (page.hoveredComponents.delete(component.cid)) emit(page, component, "pointer_leave");
      };
      (page.hoverElements ||= new Map()).set(component.cid, { element, leave });
      element.addEventListener("pointerleave", leave);
    }
    if (component.type === "page") {
      if (bound(page, component.cid, "key_press") || bound(page, component.cid, "key_release")) element.tabIndex = 0;
      for (const [native, name] of [["keydown", "key_press"], ["keyup", "key_release"]]) {
        if (!bound(page, component.cid, name)) continue;
        element.addEventListener(native, event => {
          if (event.isComposing || event === takenRelease) return;
          const keyval = event.key === "Escape" ? 0xff1b : [...event.key].length === 1 ? event.key.codePointAt(0) : null;
          if (keyval !== null) emit(page, component, name, { keyval, state: modifiers(event) });
        });
      }
    }
    if (bound(page, component.cid, "scroll")) {
      element.dataset.scrollSurface = "true";
      element.addEventListener("wheel", event => {
        if (!element.isConnected || event.target.closest("[data-scroll-surface]") !== element || component.props.disabled || element.closest("[hidden],[inert]")) return;
        event.preventDefault(); event.stopPropagation();
        const scale = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? window.innerHeight : 1;
        const pixels = value => widgetCoordinate(value * scale);
        const origin = element.getBoundingClientRect();
        if (event.isTrusted) lastNotch = { page, tree: page.tree, cid: component.cid, at: performance.now(), x: event.clientX, y: event.clientY };
        queueWheel(page, component, pixels(event.deltaX), pixels(event.deltaY), modifiers(event),
          { x: widgetCoordinate(event.clientX - origin.left), y: widgetCoordinate(event.clientY - origin.top) });
      }, { passive: false });
    }
    if (component.props.pointer_events) {
      const press = (event, clickCount) => {
        if ((component.type === "button" && component.props.disabled) || event.target.closest("[data-pointer-surface]") !== element || event.button > 2) return;
        event.stopPropagation();
        emit(page, component, "pointer_press", { x: Math.round(event.clientX), y: Math.round(event.clientY),
          button: event.button + 1, time: Math.floor(event.timeStamp),
          state: modifiers(event), click_count: clickCount });
      };
      let pressed = null;
      element.addEventListener("pointerdown", event => {
        if (component.props.pointer_tracking && event.button === 0 && event.target.closest("[data-pointer-surface]") === element &&
            !component.props.disabled && !element.closest("[hidden],[inert]")) {
          event.preventDefault();
          startTrackedPointer(page, component, event);
          press(event, 1);
          return;
        }
        if (event.target.closest("[data-pointer-surface]") === element && event.button <= 2 &&
            !component.props.disabled && !element.closest("[hidden],[inert]")) {
          pressed = { id: event.pointerId, button: event.button };
          page.pointerRelease = pressed;
          if (bound(page, component.cid, "pointer_release")) holdPointer(page);
        }
        press(event, 1);
      });
      const cancelRelease = () => { pressed = null; };
      element.addEventListener("pointercancel", cancelRelease);
      element.addEventListener("dragstart", cancelRelease);
      element.addEventListener("pointerup", event => {
        const previous = pressed; pressed = null;
        if (!previous || page.pointerRelease !== previous || previous.id !== event.pointerId || previous.button !== event.button || component.props.disabled ||
            element.closest("[hidden],[inert]") || event.target.closest("[data-pointer-surface]") !== element) return;
        if (!bound(page, component.cid, "pointer_release")) return;
        event.stopPropagation();
        try {
          emit(page, component, "pointer_release", { x: Math.round(event.clientX), y: Math.round(event.clientY),
            button: event.button + 1, time: Math.floor(event.timeStamp), state: modifiers(event), click_count: 1 });
        } finally {
          // This handler stops bubbling, so document pointerup cannot release it.
          releasePointers(event);
        }
      });
      element.addEventListener("dblclick", event => press(event, 2));
      element.dataset.pointerSurface = "true";
      element.addEventListener("contextmenu", event => event.preventDefault());
    }
    return element;
  }

  /** Tracks a positioned canvas across paints without holding scroll updates until release. */
  function startTrackedPointer(page, component, event) {
    page.trackedPointer?.finish({ type: "replace" });
    const start = page.generation;
    let point = event, frame = null, ended = false;
    let deadline;
    const payload = () => ({ x: widgetCoordinate(point.clientX), y: widgetCoordinate(point.clientY), state: modifiers(point) });
    const current = () => page.tree && findComponent(page.tree, component.cid);
    const sample = () => {
      frame = null;
      const target = current();
      if (!ended && target?.props.pointer_tracking) emit(page, target, "pointer_motion", payload());
    };
    const move = next => {
      if (next.pointerId !== event.pointerId) return;
      point = next;
      if (frame == null) frame = window.requestAnimationFrame(sample);
    };
    const finish = next => {
      if (ended || (next.pointerId !== undefined && next.pointerId !== event.pointerId)) return;
      if (next.clientX !== undefined) point = next;
      ended = true;
      window.clearTimeout(deadline);
      if (frame != null) window.cancelAnimationFrame(frame);
      window.removeEventListener("pointermove", move);
      window.removeEventListener("pointerup", finish);
      window.removeEventListener("pointercancel", finish);
      window.removeEventListener("blur", finish);
      document.body.removeEventListener("lostpointercapture", finish);
      page.trackedPointer = null;
      const target = current();
      if (target?.props.pointer_tracking) {
        // Release keeps the original server authority even though the DOM can repaint.
        const generation = page.generation;
        page.generation = start;
        emit(page, target, "pointer_release", { ...payload(), button: 1, time: Math.floor(point.timeStamp), click_count: 1 });
        page.generation = generation;
      }
      if (document.body.hasPointerCapture?.(event.pointerId)) document.body.releasePointerCapture(event.pointerId);
    };
    page.trackedPointer = { finish };
    window.addEventListener("pointermove", move);
    window.addEventListener("pointerup", finish);
    window.addEventListener("pointercancel", finish);
    window.addEventListener("blur", finish);
    document.body.addEventListener("lostpointercapture", finish);
    document.body.setPointerCapture?.(event.pointerId);
    // End before the server's 30-second release authority expires.
    deadline = window.setTimeout(() => finish({ type: "timeout" }), 25000);
  }

  /** Applies accepted viewer-local wheel deltas once, after scroll restoration. */
  function applyScrollRequests(page) {
    page.wheelRequests ||= new Map();
    const live = new Set();
    const visit = component => {
      if (component.props.scroll_request) {
        live.add(component.cid);
        const current = component.props.scroll_request;
        const previous = page.wheelRequests.get(component.cid) || { x: 0, y: 0 };
        const dx = current.x - previous.x, dy = current.y - previous.y;
        page.wheelRequests.set(component.cid, current);
        const element = page.element.querySelector(`[data-cid="${CSS.escape(component.cid)}"]`);
        let target = element;
        while (target && target !== page.element) {
          const style = window.getComputedStyle(target);
          if ((dx && /auto|scroll/.test(style.overflowX) && target.scrollWidth > target.clientWidth) ||
              (dy && /auto|scroll/.test(style.overflowY) && target.scrollHeight > target.clientHeight)) break;
          target = target.parentElement;
        }
        if (target === page.element) target = document.scrollingElement;
        if (target && !element?.closest("[hidden],[inert]")) {
          target.scrollLeft += dx; target.scrollTop += dy;
          if (target.dataset.cid && target.classList.contains("webui-scroll")) {
            (page.scrollOffsets ||= new Map()).set(target.dataset.cid, target.scrollTop);
            (page.horizontalScrollOffsets ||= new Map()).set(target.dataset.cid, target.scrollLeft);
          }
        }
      }
      component.children?.forEach(visit);
    };
    visit(page.tree);
    for (const cid of page.wheelRequests.keys()) if (!live.has(cid)) page.wheelRequests.delete(cid);
  }

  /**
   * Applies page facilities, delegating OS presentation only for the owning root.
   * Native alpha replaces CSS opacity; in-window modals retain their parent's window.
   * @param {Object} page Rendered page state with properties and facility overrides.
   */
  function applyFacilities(page) {
    const facilities = page.facilities || {};
    const presentation = { ...page.windowProps?.presentation, ...facilities.presentation };
    const ownsWindow = !requestedPage || page.address === requestedPage;
    const nativeOpacity = ownsWindow && (window.lichNativeWindow || page.windowPresentation?.opacity);
    page.element.style.opacity = nativeOpacity ? "" : (presentation.opacity ?? "");
    page.element.hidden = presentation.hidden === true;
    // Only the requested root owns the native window. In-window modals retain
    // their parent's title, level and geometry. Browsers have no native bridge.
    if (!requestedPage || page.address === requestedPage) {
      window.lichNativeWindow?.present({ ...presentation, title: page.windowProps.title,
        min_width: page.windowProps.min_width, min_height: page.windowProps.min_height });
    }
    if (facilities.geometry) {
      if (facilities.geometry.width > 0) page.element.style.width = `${facilities.geometry.width}px`;
      if (facilities.geometry.height > 0) page.element.style.minHeight = `${facilities.geometry.height}px`;
    }
    if (facilities.focus && (facilities.focus_revision === undefined || page.focusRevision !== facilities.focus_revision)) {
      const focusRoot = page.element.querySelector(`[data-cid="${CSS.escape(facilities.focus)}"]`);
      const focusTarget = focusRoot?.matches("input, select, button, textarea")
        ? focusRoot
        : focusRoot?.querySelector("input, select, button, textarea");
      if (focusTarget) {
        focusTarget.focus();
        if (Number.isInteger(facilities.focus_caret) && typeof focusTarget.setSelectionRange === "function") {
          // Inputs without a text selection (number, email) throw; the caret then stays where focus put it.
          try {
            const at = Math.min(facilities.focus_caret, focusTarget.value.length);
            focusTarget.setSelectionRange(at, at);
          } catch (_error) { /* no text selection */ }
        }
        if (document.activeElement === focusTarget) page.focusRevision = facilities.focus_revision;
      }
    }
    if (facilities.announce) {
      announcer.setAttribute("aria-live", facilities.announce.politeness);
      announcer.textContent = facilities.announce.text;
    }
    if (facilities.notify) notify(facilities.notify.text, facilities.notify.level);
  }

  // focus_home: a page can name a text box typing returns to. A primary
  // click that leaves nothing typeable focused puts the focus back there, and
  // so does coming back to the window with nothing focused. Selected text,
  // menus, popovers and dialogs keep it.
  const homeTypeable = element => element instanceof HTMLElement && (element.isContentEditable ||
    element.matches("textarea, select, input:not([type=button]):not([type=submit]):not([type=reset])" +
      ":not([type=checkbox]):not([type=radio]):not([type=range]):not([type=color]):not([type=file]):not([type=image])"));
  // What a click lands in while it is open: a menu or popover panel, a dialog,
  // or the trigger of an open panel, which sits outside the panel.
  const HOME_HELD_OPEN = '[role="menu"], [role="dialog"], dialog[open], .submenu-trigger[aria-expanded="true"]';
  const focusHome = page => {
    const cid = page?.facilities?.focus_home;
    if (typeof cid !== "string" || !page.element || page.element.hidden) return false;
    const root = page.element.querySelector(`[data-cid="${CSS.escape(cid)}"]`);
    const box = root?.matches("input, textarea") ? root : root?.querySelector("input, textarea");
    if (!box || box.disabled || box.readOnly) return false;
    box.focus({ preventScroll: true });
    return document.activeElement === box;
  };
  // An entry of a menu the click closed can still be document.activeElement
  // when the timer runs, so only what is still drawn counts.
  const homeShown = element => Boolean(element?.getClientRects?.().length);
  const homeKept = (page, clicked, menu) => {
    const active = document.activeElement;
    // A listbox option that has the focus keeps it. A click on the listbox's
    // other parts, or on an option in a browser that does not focus a button
    // on a click, leaves nothing focused and goes home.
    if (homeShown(active) && (homeTypeable(active) || active.closest('[role="listbox"]'))) return true;
    // Text in an open menu takes no focus, so where the click landed shows
    // what is open too.
    if (homeShown(clicked) && clicked.closest(HOME_HELD_OPEN)) return true;
    // A redraw may have replaced what was clicked: a click in a popover or a
    // context menu, or on a popover's trigger, keeps the focus while that
    // same one is open.
    if (menu === true ? page.contextMenuPosition : page.openPopovers?.has(menu)) return true;
    const selection = window.getSelection?.();
    return Boolean(selection && !selection.isCollapsed && String(selection).length > 0);
  };
  document.addEventListener("pointerup", event => {
    if (event.button !== 0 || event.isPrimary === false) return;
    const page = [...pages.values()].find(candidate => candidate.element?.contains(event.target));
    if (typeof page?.facilities?.focus_home !== "string") return;
    // Read now: a redraw may replace the page before the check below. A
    // popover is known by its component ID, a context menu by true.
    const menu = event.target.closest?.(".webui-popover")?.dataset.cid ||
      Boolean(event.target.closest?.(".webui-context-menu"));
    // After the click's own focus change, and anything it opened, settles.
    setTimeout(() => { if (!homeKept(page, event.target, menu)) focusHome(page); }, 0);
  });
  window.addEventListener("focus", () => {
    const active = document.activeElement;
    if (active && active !== document.body) return;
    const page = [...pages.values()].find(candidate => !candidate.element?.hidden &&
      typeof candidate.facilities?.focus_home === "string");
    if (page) focusHome(page);
  });

  document.addEventListener("pointerdown", event => {
    if (!event.target.closest?.(".webui-context-menu")) pages.forEach(hideContextMenu);
    pages.forEach(page => page.popovers?.forEach(entry => {
      if (!entry.group.contains(event.target)) entry.close();
    }));
  });
  document.addEventListener("keydown", event => {
    if (event.key !== "Escape") return;
    pages.forEach(page => {
      page.popovers?.forEach(entry => {
        if (entry.trigger.getAttribute("aria-expanded") === "true") {
          entry.close(); entry.trigger.focus(); event.preventDefault();
        }
      });
      page.contextMenus?.forEach(menu => {
        if (menu.style.display === "none") return;
        // There is one selected branch. Its last expanded trigger is deepest.
        const expanded = [...menu.querySelectorAll('.submenu-trigger[aria-expanded="true"]')].at(-1);
        if (expanded) {
          hideSubmenus(expanded.parentElement, page);
          expanded.focus();
        } else hideContextMenu(page);
        event.preventDefault();
      });
    });
  });
  // A blur can commit an edited cell during a Save button's pointerdown.
  // Preserve that button through pointerup/click before applying the response.
  function holdPointer(page) {
    page.pointerActive = true;
    page.pointerEpoch = (page.pointerEpoch || 0) + 1;
  }
  const releasePointers = event => {
    const endingDrag = ["drop", "dragend", "blur"].includes(event.type);
    const releases = [...pages.values()].map(page => {
      page.pointerRelease = null;
      if (endingDrag) { page.rowDragging = false; page.widgetDrag = null; }
      return [page, page.pointerEpoch || 0];
    });
    window.setTimeout(() => releases.forEach(([page, epoch]) => {
      // Chrome cancels its pointer stream when native HTML dragging takes over.
      // Also ignore a previous gesture's delayed release after a new press.
      if (page.rowDragging || (page.pointerEpoch || 0) !== epoch) return;
      page.pointerActive = false;
      if (!page.editingCell && !page.splitDragging && !page.columnDragging && page.deferredRender) {
        const deferred = page.deferredRender; page.deferredRender = null; acceptRender(deferred);
      }
    }), 0);
  };
  document.addEventListener("pointerup", releasePointers);
  document.addEventListener("pointercancel", releasePointers);
  // Native HTML drags can end without pointerup/cancel. Release the render
  // after drop handlers finish, or after a cancelled drag, without another click.
  document.addEventListener("drop", releasePointers);
  document.addEventListener("dragend", releasePointers);
  window.addEventListener("blur", releasePointers);
  // Just after a render, placed overlays are laid out a frame late, so a wheel
  // notch in that frame finds bare page under the pointer and nothing takes it
  // (a fast wheel over a page that redraws several times a second lost about
  // one notch in ten). A notch on bare page with the pointer where the previous
  // notch was (within 2 px, under 300 ms ago) is passed a frame later to the
  // scroll surface that took that notch. Only a part bound to the scroll event
  // that took the notch itself arms this (its own wheel listener does, so a list
  // inside it that scrolls does not); any other wheel is left alone. On a page
  // that fills its window, bare page is the page element with no part on it.
  // A render replaces the page's DOM,
  // so the part is found in the newer tree as a retry is (replayRenderIntents):
  // by alignment, never by ID alone, and only when its type and label are
  // unchanged. A part that only took the old ID is a different part, and the
  // notch is dropped as it was before.
  (() => {
    const WINDOW_MS = 300;
    const bare = target => {
      const part = target?.closest?.("[data-cid]");
      return !part || (!part.dataset.scrollSurface && [...pages.values()].some(page =>
        page.tree?.cid === part.dataset.cid && page.element?.contains(part)));
    };
    const surfaceFor = (page, tree, cid) => {
      if (!page.element || !page.tree) return null;
      const at = page.tree === tree ? cid : locateControl(cid, tree, page.tree, true);
      const component = at === null ? undefined : findComponent(page.tree, at);
      const was = findComponent(tree, cid);
      if (!component || component.type !== was?.type || (component.props.label ?? null) !== (was?.props.label ?? null)) return null;
      const element = [...page.element.querySelectorAll("[data-scroll-surface]")].find(candidate => candidate.dataset.cid === component.cid);
      return element ? { element, cid: component.cid } : null;
    };
    document.addEventListener("wheel", event => {
      const now = performance.now();
      if (!event.isTrusted) return;
      if (!bare(event.target)) {
        lastNotch = null; // the part under the pointer arms it again if it takes this one
        return;
      }
      if (!lastNotch || now - lastNotch.at > WINDOW_MS ||
          Math.abs(event.clientX - lastNotch.x) > 2 || Math.abs(event.clientY - lastNotch.y) > 2) return;
      event.preventDefault();
      event.stopPropagation();
      lastNotch.at = now;
      const init = {
        bubbles: true, cancelable: true, composed: true, deltaX: event.deltaX, deltaY: event.deltaY, deltaZ: event.deltaZ,
        deltaMode: event.deltaMode, clientX: event.clientX, clientY: event.clientY, screenX: event.screenX, screenY: event.screenY,
        ctrlKey: event.ctrlKey, shiftKey: event.shiftKey, altKey: event.altKey, metaKey: event.metaKey
      };
      const armed = lastNotch;
      window.requestAnimationFrame(() => {
        const found = surfaceFor(armed.page, armed.tree, armed.cid);
        if (!found) {
          if (lastNotch === armed) lastNotch = null;
          return;
        }
        // Later notches start from the tree this one was matched in.
        if (lastNotch === armed) Object.assign(lastNotch, { tree: armed.page.tree, cid: found.cid });
        found.element.dispatchEvent(new WheelEvent("wheel", init));
      });
    }, { capture: true, passive: false });
  })();

  // Keys a page takes for itself through its keymap facility, matched by
  // KeyboardEvent.code and the exact modifier state (shift 1, meta 2, ctrl 4,
  // alt 8). The capture phase puts this ahead of the accelerators, the dialog
  // Escape handler and the focused control. In a text field a key is taken
  // only with Ctrl, Alt or Meta held, for F-keys and numpad keys, or when the
  // entry says in_text, so ordinary typing is untouched. While NumLock is on,
  // unmodified numpad digits and Decimal still type unless the entry says
  // numlock. A taken key stops here: no browser default and no later listener,
  // so NumpadEnter or Ctrl+Enter bound in a text_input does not also submit it.
  // An entry with pass is reported and keeps its usual handling. Auto-repeat
  // is consumed but reported once, and a taken key sends no key_release either.
  // Nothing is taken while a dialog is open, in an open context menu or popover
  // or on its trigger (they own their keys; Escape closes one from anywhere, as
  // WebKit leaves the focus where it was on a click), for a hidden page,
  // or for a character typed with AltGr in a text field (Windows browsers report
  // AltGr as Ctrl+Alt, so AltGr+Q would otherwise not type @).
  const KEYMAP_TEXT_FIELDS = 'input:not([type="checkbox"]):not([type="radio"]):not([type="button"]):not([type="submit"])' +
    ':not([type="range"]):not([type="color"]):not([type="file"]),textarea,select,[contenteditable]:not([contenteditable="false"])';
  const takenKeys = new Set(); // codes held down whose press a keymap took
  let takenRelease = null; // the keyup of such a key; the page's key_release listener skips it
  const menuOpen = () => [...pages.values()].some(page =>
    [...page.popovers?.values() || []].some(entry => entry.trigger.getAttribute("aria-expanded") === "true") ||
    [...page.contextMenus?.values() || []].some(menu => menu.style.display !== "none"));
  document.addEventListener("keydown", event => {
    // The mark means every keydown of this hold was taken. A fresh press decides
    // from scratch; a repeat can keep the mark or clear it, never set it: once
    // any keydown of the hold reached the page as key_press (the modifier went
    // up, or came down late), the release must reach it as well.
    const marked = takenKeys.delete(event.code);
    if (event.defaultPrevented || event.isComposing || !event.code) return;
    if (document.querySelector("dialog[open]")) return;
    if (event.target.closest?.('.webui-context-menu,.submenu-items,.submenu-trigger[aria-expanded="true"]')) return;
    if (event.key === "Escape" && menuOpen()) return;
    const state = modifiers(event) | (event.metaKey ? 2 : 0);
    const active = event.target;
    const inText = !!active?.closest?.(KEYMAP_TEXT_FIELDS);
    const numLockDigit = /^Numpad(?:[0-9]|Decimal)$/.test(event.code) && event.getModifierState?.("NumLock") === true;
    if (inText && event.getModifierState?.("AltGraph") === true && [...event.key].length === 1) return;
    const strong = event.ctrlKey || event.altKey || event.metaKey || /^(?:F\d{1,2}|Numpad\w+)$/.test(event.code);
    for (const page of pages.values()) {
      if (page.disconnected || !page.tree || page.element?.hidden || (page.element?.contains(active) === false && active !== document.body)) continue;
      const entry = (page.facilities?.keymap || []).find(item => item.code === event.code && item.state === state);
      if (!entry || !bound(page, page.tree.cid, "keymap")) continue;
      if (numLockDigit && state === 0 && !entry.numlock) continue;
      if (inText && !strong && !entry.in_text) continue;
      if (!entry.pass) {
        event.preventDefault();
        event.stopPropagation();
        if (!event.repeat || marked) takenKeys.add(event.code);
      }
      if (!event.repeat) emit(page, page.tree, "keymap", { code: event.code, state });
      break;
    }
  }, true);
  // Marked, not stopped: other listeners (the select hold) still need the release.
  document.addEventListener("keyup", event => {
    if (takenKeys.delete(event.code)) takenRelease = event;
  }, true);

  /** Canonicalizes modifier ordering to match registered page accelerator tokens. */
  function acceleratorKey(event) {
    const parts = [];
    if (event.ctrlKey) parts.push("ctrl");
    if (event.altKey) parts.push("alt");
    if (event.shiftKey) parts.push("shift");
    if (event.metaKey) parts.push("meta");
    parts.push(event.key.toLowerCase());
    return parts.join("+");
  }

  document.addEventListener("keydown", (event) => {
    if (event.defaultPrevented || event.isComposing || event.repeat) return;
    const key = acceleratorKey(event);
    const modified = event.ctrlKey || event.altKey || event.metaKey || event.shiftKey;
    const active = event.target;
    // Bare Enter may activate the default widget from a single-line entry.
    // Buttons, multiline editors and native choices retain their own keys.
    if (!modified) {
      if (active.closest?.('button,a[href],select,textarea,[contenteditable]:not([contenteditable="false"]),[role="button"],[role="menuitem"]')) return;
      if (active.matches?.("input") &&
          (event.key !== "Enter" || !["text", "password", "search", "email", "url", "tel", "number"].includes(active.type))) return;
    }
    const modal = [...document.querySelectorAll("dialog[open]")].at(-1);
    for (const page of pages.values()) {
      if (page.disconnected || (page.element?.contains(active) === false && active !== document.body)) continue;
      const activeCid = event.target.closest?.("[data-cid]")?.dataset.cid;
      if (event.key === "Enter" && activeCid && bound(page, activeCid, "submit")) continue;
      const accelerator = (page.facilities?.accelerators || []).find((item) => item.keys.toLowerCase() === key);
      if (!accelerator) continue;
      const target = page.element?.querySelector(`[data-cid="${CSS.escape(accelerator.target)}"]`);
      if (!target || target.disabled || target.closest("[hidden],[inert]") ||
          target.getClientRects().length === 0 || window.getComputedStyle(target).visibility !== "visible" ||
          (modal && !modal.contains(target))) continue;
      event.preventDefault();
      target.click();
      break;
    }
  });

  // WebUI pages are an application, so the browser's own context menu (Back,
  // Reload, Print, Save as) does nothing useful there. Controls with a menu of
  // their own already cancel the event; cancel what remains, except in a field
  // that takes typed text (Cut, Paste, spelling), on a link (Copy link address)
  // and over selected text (Copy).
  const MENU_KEPT = "a[href], textarea, [contenteditable]:not([contenteditable=false]), " +
    "input:not([type=checkbox], [type=radio], [type=range], [type=color], [type=file], " +
    "[type=button], [type=submit], [type=reset], [type=image])";
  // containsNode is also true for every ancestor of the selected text (a pane,
  // the page itself), so a press must land on the selection's own boxes too.
  // A menu opened from the keyboard has no point and goes by the node alone.
  const overSelection = (target, x, y) => {
    const selection = document.getSelection();
    if (!selection || selection.isCollapsed || !target || !selection.containsNode(target, true)) return false;
    if (x === undefined) return true;
    for (let index = 0; index < selection.rangeCount; index += 1) {
      for (const box of selection.getRangeAt(index).getClientRects()) {
        if (x >= box.left && x <= box.right && y >= box.top && y <= box.bottom) return true;
      }
    }
    return false;
  };
  // macOS selects the word under a secondary click before contextmenu fires,
  // which would make every right-click on text look like one over a selection.
  // So the question is answered at the press, before the platform selects.
  let menuPress = null;
  document.addEventListener("mousedown", event => {
    menuPress = event.button === 2 || event.ctrlKey
      ? { target: event.target, selected: overSelection(event.target, event.clientX, event.clientY) }
      : null;
  }, true);
  // A menu opened from the keyboard has no press: drop a stale one.
  document.addEventListener("keydown", () => { menuPress = null; }, true);
  document.addEventListener("contextmenu", event => {
    const press = menuPress;
    menuPress = null;
    if (event.defaultPrevented) return;
    const target = event.target;
    if (target?.closest?.(MENU_KEPT)) return;
    if (press && press.target === target ? press.selected : overSelection(target)) return;
    event.preventDefault();
  });

  // Escape answers the topmost delivered modal dialog from keydown, never from the
  // native cancel event, which Chrome stops making cancelable after repeated presses.
  // Registered after the popover, menu and accelerator handlers so one that already
  // consumed this Escape keeps it. A dialog without cancel_button swallows the key.
  document.addEventListener("keydown", event => {
    if (event.key !== "Escape" || event.defaultPrevented || event.isComposing || event.repeat) return;
    const dialog = [...document.querySelectorAll("dialog[open]")].at(-1);
    if (!dialog) return;
    for (const page of pages.values()) {
      if (page.disconnected || !page.element?.contains(dialog)) continue;
      const component = page.tree && findComponent(page.tree, dialog.dataset.cid);
      if (component?.type !== "dialog") continue;
      event.preventDefault();
      if (component.props.cancel_button) emit(page, component, "response", { button: component.props.cancel_button });
      return;
    }
  });

  /**
   * Hover tips drawn by the renderer. A native title tip waits for the pointer
   * to rest on one element and closes when that element leaves the document.
   * Every render replaces the page, so on a page redrawn several times a second
   * native tips flicker or never appear. One fixed box outside the pages shows
   * the tip under the pointer instead. A title stays where the page put it,
   * for the accessibility tree and for anything that finds an element by it,
   * except on the element under the pointer and the elements around that one:
   * theirs moves to data-tip, so the browser draws no tip of its own, and goes
   * back when the pointer leaves. Meanwhile the element keeps the name or
   * description its title gave it. Through renders the tip stays while the
   * pointer is on the same thing (the same control, or the same region of the
   * same composite), and its text follows the page. A press, the wheel or a
   * key dismisses it; the same thing shows it again only after the pointer has
   * left it.
   */
  const tooltips = (() => {
    const DELAY = 500;
    const WARM = 700; // Just after a tip closes, the next one opens at once, as native tips do.
    const RECHECK = 120;
    const box = document.createElement("div");
    box.className = "webui-tip";
    box.setAttribute("role", "tooltip");
    box.hidden = true;
    let x = -1, y = -1, id = null, text = "", timer = 0, shown = false, warmUntil = 0, dismissed = null, settle = 0, anchor = null, mismatch = 0;
    // Elements whose title is held in data-tip, each with the ARIA attribute
    // that stands in for it ("" when it needs none).
    const claimed = new Map();
    // A title is an element's name only when nothing else names it.
    const unnamed = element => !element.hasAttribute("aria-label") && !element.hasAttribute("aria-labelledby") &&
      !element.textContent.trim() && !element.alt && !element.labels?.length && !element.querySelector("img[alt]:not([alt=''])");
    const claim = element => {
      const tip = element.getAttribute("title");
      element.removeAttribute("title");
      element.dataset.tip = tip;
      let aria = claimed.get(element);
      if (aria === undefined) {
        aria = !tip.trim() ? "" : unnamed(element) ? "aria-label" : element.hasAttribute("aria-description") ? "" : "aria-description";
        claimed.set(element, aria);
      }
      if (aria) element.setAttribute(aria, tip);
    };
    const release = keep => {
      for (const [element, aria] of claimed) {
        if (keep?.has(element)) continue;
        if (!element.hasAttribute("title")) element.setAttribute("title", element.dataset.tip ?? "");
        delete element.dataset.tip;
        if (aria) element.removeAttribute(aria);
        claimed.delete(element);
      }
    };
    // The nearest element with a tip under the pointer. The browser would fall
    // back to a title further out, so those are held as well. elementFromPoint
    // is optional so synthetic test documents without layout still load.
    const anchorAt = () => {
      const under = x < 0 ? null : document.elementFromPoint?.(x, y);
      const held = new Set();
      for (let element = under?.closest?.("[title], [data-tip]"); element; element = element.parentElement?.closest("[title], [data-tip]")) {
        if (element.hasAttribute("title")) claim(element);
        held.add(element);
      }
      release(held);
      return under?.closest?.("[data-tip]") || null;
    };
    // What a tip belongs to: its component, and within one a named region, a
    // table cell by row and column, or else the part's place in the component.
    const identity = element => {
      const owner = element.closest("[data-cid]");
      const cid = owner?.dataset.cid || "";
      if (element === owner) return `${cid}#`;
      if (element.dataset.region) return `${cid}#${element.dataset.region}`;
      const row = element.closest("tr")?.dataset.rowKey;
      if (row !== undefined && element.dataset.columnKey !== undefined) return `${cid}#${element.tagName}:${row}/${element.dataset.columnKey}`;
      const path = [];
      for (let part = element; part && part !== owner; part = part.parentElement) {
        path.push(Array.prototype.indexOf.call(part.parentElement?.children || [], part));
      }
      return `${cid}#${element.tagName}:${path.reverse().join(".")}`;
    };
    const place = () => {
      const rect = box.getBoundingClientRect();
      let left = x + 12, top = y + 20;
      if (left + rect.width > window.innerWidth - 4) left = Math.max(4, window.innerWidth - 4 - rect.width);
      if (top + rect.height > window.innerHeight - 4) top = Math.max(4, y - 10 - rect.height);
      box.style.left = `${left}px`;
      box.style.top = `${top}px`;
    };
    const hide = () => {
      window.clearTimeout(timer);
      timer = 0;
      if (shown) warmUntil = Date.now() + WARM;
      shown = false;
      box.hidden = true;
    };
    // A modal dialog or popover is in the top layer, above any z-index, so the
    // tip for something inside one is drawn inside it.
    const mount = () => {
      if (anchor && !anchor.isConnected) anchor = anchorAt();
      const host = anchor?.closest("dialog[open], [popover]") || document.body;
      if (box.parentNode !== host) host.append(box);
    };
    const show = () => {
      timer = 0;
      if (!text) return;
      // The page may have gone, or changed under a still pointer, since the delay began.
      const element = anchorAt();
      if (!element || identity(element) !== id) { update(); return; }
      anchor = element;
      mount();
      box.textContent = text;
      box.hidden = false;
      shown = true;
      place();
    };
    function update() {
      mismatch = 0;
      const element = anchorAt();
      anchor = element;
      const nextId = element ? identity(element) : null;
      const nextText = element ? (element.dataset.tip || "").trim() : "";
      if (dismissed !== null && nextId !== dismissed) dismissed = null;
      if (nextId !== null && nextId === dismissed) {
        hide();
        id = nextId;
        text = "";
        return;
      }
      if (nextId === id) {
        // The same thing, perhaps redrawn: keep the tip, or its pending delay.
        if (shown) mount();
        if (nextText !== text) {
          text = nextText;
          if (shown && text) { box.textContent = text; place(); } else if (shown) hide();
        }
        if (!shown && !timer && text) timer = window.setTimeout(show, DELAY);
        return;
      }
      hide();
      id = nextId;
      text = nextText;
      if (text) timer = window.setTimeout(show, Date.now() < warmUntil ? 40 : DELAY);
    }
    const dismiss = () => {
      if (id !== null) dismissed = id;
      hide();
    };
    document.addEventListener("pointermove", event => {
      if (event.pointerType === "touch") return;
      // Chrome sends a pointermove without movement when the page changes under
      // a still pointer, sometimes before a render has settled; the post-render
      // check handles that case.
      if (event.clientX === x && event.clientY === y) return;
      x = event.clientX;
      y = event.clientY;
      update();
    }, { capture: true, passive: true });
    document.addEventListener("pointerdown", dismiss, { capture: true, passive: true });
    document.addEventListener("wheel", dismiss, { capture: true, passive: true });
    document.addEventListener("keydown", dismiss, true);
    document.documentElement.addEventListener("mouseleave", () => {
      x = y = -1;
      id = dismissed = null;
      text = "";
      hide();
      release();
    });
    window.addEventListener("blur", hide);
    // After a render the same thing under the pointer keeps its tip at once.
    // A different target is believed only when a later look agrees, since a
    // page can still be placing positioned children after two frames. The
    // wait is counted from the first look that disagreed, across renders: a
    // page redrawn faster than the wait would otherwise never get a later look.
    const recheck = (token, tries) => {
      if (token !== settle) return;
      const element = anchorAt();
      if ((element ? identity(element) : null) === id) { update(); return; }
      mismatch ||= Date.now();
      if (tries <= 0 || Date.now() - mismatch >= RECHECK) update();
      else window.setTimeout(() => recheck(token, tries - 1), RECHECK);
    };
    return {
      /** Looks under the pointer again after a page has gone. */
      refresh: update,
      /**
       * Checks the pointer's target again once a new render has settled.
       * Positioned overlay children are placed, and scroll positions restored,
       * a frame or two after the render; checked at once, the pointer would
       * seem to be on the bare page and the tip would close until the pointer
       * moved.
       * @param {Object} page Page whose element was just installed.
       */
      adopt(page) {
        if (!page.element) return;
        // A redrawn dialog is shown again in a microtask queued by its render;
        // move a tip drawn inside the old one into it as soon as it is open.
        if (shown) queueMicrotask(() => {
          const element = anchorAt();
          if (element && identity(element) === id) { anchor = element; mount(); }
        });
        const token = settle = settle % 1000000 + 1;
        window.requestAnimationFrame(() => window.requestAnimationFrame(() => recheck(token, 1)));
      }
    };
  })();

  /**
   * Admits the current generation or retains only the newest gesture-deferred tree.
   * @param {Object} page Attached page whose gesture flags own render deferral.
   * @param {Object} message Server render envelope.
   * @returns {boolean} Whether replacement may proceed now.
   */
  function admitRender(page, message) {
    if (page.disconnected && !page.attaching) return false;
    if (message.generation < page.generation) return false;
    const nativeChoice = !page.disconnected && page.selectHold?.isConnected === true;
    // Keep the active pointer target alive through periodic meter renders.
    // Only the latest tree is retained and applied when the gesture finishes.
    if (nativeChoice || page.splitDragging || page.columnDragging || page.editingCell || page.pointerActive || page.rowDragging) {
      if (!page.deferredRender || message.generation > page.deferredRender.generation) page.deferredRender = message;
      return false;
    }
    return true;
  }

  // A native option popup is destroyed when its select is replaced, so renders
  // wait from pointerdown or a potential opening key (Space, F4, ArrowUp or
  // ArrowDown, including modifiers) until change, focus-out or Escape. Where
  // select :open is supported, keyup also releases if no popup remains open.
  // Focus alone never holds a page, so the server's answer to a change shows at
  // once. Only the latest render is retained; release rechecks gesture admission.
  // Known limits: without :open, an ignored opening key can hold until change,
  // focus-out or Escape. Dismissal without those events or a subsequent keyup
  // (for example re-picking the current option by pointer) can also keep the hold.
  function holdSelect(select) {
    if (!select || select.disabled) return;
    pages.forEach(page => { if (!page.disconnected && page.element?.contains(select)) page.selectHold = select; });
  }

  /** Ends the hold on one select, or on every held select when none is named, then replays the retained render. */
  function releaseSelect(select) {
    let released = false;
    pages.forEach(page => {
      if (page.selectHold && (!select || page.selectHold === select)) { page.selectHold = null; released = true; }
    });
    if (!released) return;
    window.setTimeout(() => pages.forEach(page => {
      if (!page.deferredRender) return;
      const deferred = page.deferredRender;
      page.deferredRender = null;
      acceptRender(deferred);
    }), 0);
  }

  document.addEventListener("pointerdown", event => {
    if (event.button === 0) holdSelect(event.target.closest?.("select"));
  });
  document.addEventListener("keydown", event => {
    const select = event.target.closest?.("select");
    if (event.key === "Escape") releaseSelect();
    else if (select && [" ", "F4", "ArrowDown", "ArrowUp"].includes(event.key)) holdSelect(select);
  });
  document.addEventListener("keyup", event => {
    const select = event.target.closest?.("select");
    if (!select) return;
    let open;
    try { open = select.matches(":open"); }
    catch { return; } // Unsupported selector: retain change/focusout/Escape release.
    if (!open) releaseSelect(select);
  });
  document.addEventListener("change", event => { if (event.target.tagName === "SELECT") releaseSelect(event.target); });
  document.addEventListener("focusout", event => { if (event.target.tagName === "SELECT") releaseSelect(event.target); });

  /**
   * Reports whether a control without a selection range (a number field) has
   * its whole text selected. Where the engine exposes a text control's
   * selection through getSelection, that decides; otherwise the control's own
   * record of the value select() or select-all selected does, while it holds it.
   * @param {HTMLInputElement} control Focused control whose selectionStart is null.
   * @returns {boolean} Whether a replacement should select its whole text.
   */
  function wholeSelection(control) {
    if (control.value === "") return false;
    const text = window.getSelection?.()?.toString() ?? "";
    return text ? text === control.value : control.wholeSelectedValue === control.value;
  }

  // Per-page browser state kept across renders under component IDs.
  const PAGE_STATE_BY_CID = ["overlaySizes", "hoveredComponents", "openPopovers", "wheelRequests", "scrollMeasurements", "scrollRequests",
    "scrollOffsets", "horizontalScrollOffsets", "pixelSplits", "tableWidths", "tableSearches", "tableAnchors", "tableCursors",
    "compositeOrigins", "compositeCenters", "glideScroll"];

  /**
   * Moves per-page state kept under component IDs to the IDs those controls
   * have in the incoming tree, and forgets the state of controls it cannot find.
   * Left in place, a scroll offset, column widths, a typeahead search or a
   * pending wheel delta would apply to the control that took the old ID.
   * @param {Object} page Page about to install a new tree.
   * @param {function(?string): ?string} follow Maps an old ID to the new one, or null.
   * @returns {void}
   */
  function followPageState(page, follow) {
    for (const name of PAGE_STATE_BY_CID) {
      const kept = page[name];
      if (!kept) continue;
      if (kept instanceof Set) page[name] = new Set([...kept].map(follow).filter(cid => cid !== null));
      else page[name] = new Map([...kept].map(([cid, value]) => [follow(cid), value]).filter(([cid]) => cid !== null));
    }
  }

  /**
   * Stops old geometry reporting and captures drafts, acknowledgement state and focus.
   * @param {Object} page Current DOM, controls and comparison bases.
   * @param {Object} message Incoming tree and optional input acknowledgements.
   * @returns {Object} Replacement-local state; sensitive values never enter page.bases.
   */
  function captureRenderState(page, message) {
    stopWindowGeometry(page);
    // Reuse the draft/base comparison from PR1650. A deliberate server value
    // change wins; unrelated renders preserve typing. Everything kept for a
    // control goes to the ID that control has in the incoming tree, which an
    // unkeyed sibling inserted or removed before it may have changed, and never
    // to a control that merely took its old ID (locateControl). Focus on a
    // button or checkbox, a focused menu entry and the control focus returns to
    // when a menu closes follow strictly, like a retry: the next Enter or Space
    // acts on it, so it must never land on another row's control.
    const follow = cid => cid == null ? null : locateControl(cid, page.tree, message.tree);
    const followStrictly = cid => cid == null ? null : locateControl(cid, page.tree, message.tree, true);
    glide.capture(page);
    followPageState(page, follow);
    const edits = [];
    const active = document.activeElement;
    const pageFocus = active === page.element && active.tabIndex === 0 ? active.dataset.cid : null;
    const activeRow = active?.closest?.("tr[data-row-key]");
    const tableFocus = activeRow && page.element?.contains(activeRow) ? {
      cid: follow(activeRow.closest("[data-cid]")?.dataset.cid), row: activeRow.dataset.rowKey,
      column: active.closest("td")?.dataset.columnKey
    } : null;
    const navigation = captureMenuNavigation(page);
    const menuState = navigation && { ...navigation, cid: follow(navigation.cid), branches: navigation.branches.map(follow),
      focus: followStrictly(navigation.focus), focusLost: navigation.focus != null && followStrictly(navigation.focus) === null,
      // Still there by content, but the strict form refused it (another row's
      // entry could have taken its place): focus the menu, not an entry.
      focusRefused: navigation.focus != null && followStrictly(navigation.focus) === null && follow(navigation.focus) !== null };
    // Preserve an open menu's original target, not its currently focused item.
    // A newly server-opened menu needs the origin before replaceWith detaches it.
    if (page.contextMenuReturnFocus) page.contextMenuReturnFocus = { ...page.contextMenuReturnFocus, cid: followStrictly(page.contextMenuReturnFocus.cid) };
    const origin = page.contextMenuPosition ? page.contextMenuReturnFocus : contextMenuFocus(page, active);
    const menuReturnFocus = origin && { ...origin, cid: page.contextMenuPosition ? origin.cid : followStrictly(origin.cid) };
    let focus = null;
    // Sent live text and toggles still awaiting acknowledgement, by the ID their
    // control has in the tree being replaced; the newest decides.
    const held = new Map();
    for (const record of pending.values()) {
      if (!(record.liveText || record.toggle) || record.message.page !== page.address) continue;
      const { cid, tree } = record.held || record.origin;
      const at = locateControl(cid, tree, page.tree, Boolean(record.toggle));
      if (at !== null) held.set(at, record);
    }
    for (const [cid, control] of page.controls || []) {
      const base = page.bases?.get(cid);
      if (control === active) focus = {
        cid: control.type === "checkbox" || control.type === "radio" ? followStrictly(cid) : follow(cid),
        start: control.selectionStart, end: control.selectionEnd,
        whole: control.selectionStart === null && wholeSelection(control),
        scrollTop: control.scrollTop, scrollLeft: control.scrollLeft
      };
      const sensitive = control.type === "password" || control.dataset.sensitive === "true";
      // Live text keeps one record; toggles may have several, and the newest decides.
      const outstanding = held.get(cid);
      // A held value goes where the sent control is now; any other edit where
      // this control is now.
      const target = outstanding ? locateControl((outstanding.held || outstanding.origin).cid, (outstanding.held || outstanding.origin).tree,
        message.tree, Boolean(outstanding.toggle)) : follow(cid);
      const acknowledged = outstanding && message.input_requests !== undefined && target !== null &&
        (message.input_requests[target] || 0) >= outstanding.message.request;
      const live = outstanding && message.input_requests !== undefined && !acknowledged;
      if (live || sensitive || (base !== undefined && draftValue(control) !== base)) {
        edits.push({ cid, target, base, value: draftValue(control), password: sensitive, live, acknowledged,
          reported: control.reportedValue?.() });
      }
    }
    // Plain action buttons are not input values. Retain their exact component
    // identity independently so a redraw cannot swallow the following Enter.
    if (!focus && active?.matches?.('button[data-component-type="button"]') && page.element?.contains(active)) {
      focus = { cid: followStrictly(active.dataset.cid), action: true };
    }
    // Table changes the server has not acknowledged, by the table's ID in the
    // incoming tree, oldest first so the newest selection and cursor decide.
    // The server acknowledges them in its callback order (input_requests).
    const tables = new Map();
    if (message.input_requests !== undefined) {
      for (const record of pending.values()) {
        if (!record.tableHold || record.message.page !== page.address) continue;
        const { cid, tree } = record.held || record.origin;
        const target = locateControl(cid, tree, message.tree, true);
        if (target === null || (message.input_requests[target] || 0) >= record.message.request) continue;
        const held = tables.get(target) || { cells: [] };
        const { event, payload } = record.message;
        if (event === "selection_change") held.selected = payload.rows;
        else if (event === "cursor_change") held.cursor = payload;
        else held.cells.push(payload);
        tables.set(target, held);
      }
    }
    return { edits, focus, pageFocus, tableFocus, menuState, menuReturnFocus, tables };
  }

  /** Disconnects the current observer set; callers decide whether to reset or discard it. */
  function disconnectLayoutObservers(page) {
    page?.layoutObservers?.forEach(observer => observer.disconnect());
  }

  /** Disposes current input listeners/timers without changing close or disconnect policy. */
  function disposeRenderInputs(page) {
    page?.inputDisposers?.forEach(dispose => dispose());
  }

  /**
   * Adopts accepted metadata, resets render registries, then retires old resources.
   * Observer and input arrays reset separately in their original order. Page closure
   * uses the same disposals without adopting metadata or resetting those arrays.
   * @param {Object} page Existing page and resource owner.
   * @param {Object} message Accepted render metadata and tree.
   * @returns {void}
   */
  function retireRender(page, message) {
    page.disconnected = false;
    page.deferredRender = null;
    page.selectHold = null;
    page.generation = message.generation;
    page.bindings = message.bindings || {};
    page.submissions = message.submissions || {};
    page.facilities = message.facilities || {};
    page.windowPresentation = message.window_presentation || {};
    page.resume = message.resume;
    page.tree = message.tree;
    if (page.hoveredComponents) {
      for (const cid of page.hoveredComponents) if (!findComponent(page.tree, cid)) page.hoveredComponents.delete(cid);
    }
    page.hoverElements = new Map();
    page.controls = new Map();
    page.unscrolledTableMinimum = false;
    page.contextMenus = new Map();
    page.popovers = new Map();
    page.tableFocusRequests = [];
    disconnectLayoutObservers(page);
    page.layoutObservers = [];
    disposeRenderInputs(page);
    page.inputDisposers = [];
  }

  const PICTURE_HOLD_MS = 1000; // the longest an old picture covers a new one

  /**
   * Swaps in a small picture page without a
   * blink: the old page stays painted on top, untouchable, until every image and
   * mask of the new one is loaded and has been drawn once underneath. Only bare
   * pages of composite images that do not scroll and show no menu are held;
   * opening a menu ends the hold (showContextMenu). A story is one live element
   * that moves to the new page at once, so the old page is cut open over it.
   * @param {Object} page Page whose element is being replaced.
   * @param {HTMLElement} next Replacement element, not yet in the document.
   * @returns {boolean} Whether next was installed here.
   */
  function swapBehindPicture(page, next) {
    const drawsImages = component => component.type === "composite"
      ? component.props.layers.some(layer => layer.kind === "image") : (component.children || []).some(drawsImages);
    if (!page.pictureHold && (page.tree.props.bare !== true || !drawsImages(page.tree))) return false;
    const old = page.element;
    const picture = element => element.classList.contains("webui-page-bare") && !element.hidden &&
      element.querySelector(".composite-image") && !element.querySelector(".webui-scroll");
    if (!page.pictureHold && (!picture(old) || !picture(next) || page.contextMenuPosition || pagesNode.children.length !== 1)) return false;
    if (page.pictureHold) {
      // Another render came first: keep the picture on screen, replace the page under it.
      old.replaceWith(next);
    } else {
      const box = old.getBoundingClientRect();
      const started = page.pictureHold = { element: old, box, end: () => {
        if (page.pictureHold !== started) return;
        window.clearTimeout(started.timer);
        page.pictureHold = null;
        old.remove();
        Object.assign(pagesNode.style, { width: "", margin: "", padding: "" });
      } };
      started.timer = window.setTimeout(started.end, PICTURE_HOLD_MS);
      // Keep each story's space once its element leaves, or the old picture shifts.
      const spaces = [...old.querySelectorAll(".webui-story-host")].map(host => [host, host.getBoundingClientRect()]);
      spaces.forEach(([host, { width, height }]) => Object.assign(host.style, { flex: "none", width: `${width}px`, height: `${height}px` }));
      // app.css drops the padding only while a bare page is the only child.
      Object.assign(pagesNode.style, { width: "100%", margin: "0", padding: "0" });
      old.before(next);
      Object.assign(old.style, { position: "fixed", left: `${box.left}px`, top: `${box.top}px`, width: `${box.width}px`,
        height: `${box.height}px`, zIndex: "1000", pointerEvents: "none" });
      old.inert = true;
      old.classList.add("webui-picture-held"); // app.css keeps the new page's theme on the window
      delete old.dataset.pageAddress;
    }
    const hold = page.pictureHold;
    const turn = hold.turn = {};
    // Before the next paint, when the new page's stories are in place.
    window.requestAnimationFrame(() => {
      if (hold.turn !== turn) return;
      const openings = [...next.querySelectorAll(".webui-story-host")].map(host => {
        const { left, top, width, height } = host.getBoundingClientRect();
        return `M${left - hold.box.left} ${top - hold.box.top}h${width}v${height}h${-width}Z`;
      });
      hold.element.style.clipPath = openings.length ? `path(evenodd, "M-99999-99999H99999V99999H-99999Z${openings.join("")}")` : "";
    });
    // Only the latest render may end the hold when its images are ready.
    const release = () => { if (hold.turn === turn) hold.end(); };
    const maskFiles = component => component.type === "composite"
      ? component.props.layers.flatMap(layer => layer.kind === "image" && layer.mask ? [layer.mask] : [])
      : (component.children || []).flatMap(maskFiles);
    // A mask is a CSS image with no element to wait on. Request it as CSS does
    // (cors), so both share one download.
    const masks = [...new Set(maskFiles(page.tree))].map(src => {
      const mask = document.createElement("img");
      mask.crossOrigin = "anonymous";
      mask.src = src;
      return mask;
    });
    Promise.allSettled([...next.querySelectorAll("img"), ...masks].map(image => typeof image.decode === "function" ? image.decode() : undefined))
      .then(() => window.requestAnimationFrame(() => window.requestAnimationFrame(release)));
    return true;
  }

  /**
   * Constructs/replaces the DOM under mechanical-blur suppression and opens menus.
   * @param {Object} page Page with accepted metadata and empty render registries.
   * @param {Object} message Accepted render envelope.
   * @param {Object} state Captured origin for menu focus restoration.
   * @returns {Array|undefined} Server-requested menu entry, retaining focus priority.
   */
  function installRender(page, message, state) {
    // A story's element outlives the page replacement; record what moving it loses.
    storyRenderers.capture(page);
    const { menuReturnFocus } = state;
    page.heldTables = state.tables;
    let next;
    try { next = render(page, message.tree); } finally { page.heldTables = null; }
    next.dataset.pageAddress = page.address;
    // Chrome blurs the old textarea during replacement, before focus is restored.
    // That redraw is not a user focus-out; suppress only this mechanical blur.
    const previousRestoringFocus = page.restoringFocus;
    page.restoringFocus = true;
    try {
      if (!page.element) pagesNode.append(next); else if (!swapBehindPicture(page, next)) page.element.replaceWith(next);
    } finally { page.restoringFocus = previousRestoringFocus; }
    page.element = next;
    storyRenderers.mount(page);
    const hoverElements = page.hoverElements;
    window.requestAnimationFrame(() => {
      if (page.hoverElements !== hoverElements) return;
      hoverElements?.forEach(({ element, leave }, cid) => {
        if (page.hoveredComponents?.has(cid)) leave();
      });
    });
    page.openPopovers?.forEach(cid => {
      const entry = page.popovers.get(cid);
      if (entry && !entry.trigger.disabled && !entry.group.closest("[hidden],[inert]")) entry.open();
      else page.openPopovers.delete(cid);
    });
    equalizeWidthGroups(page);
    tooltips.adopt(page);
    const requestedMenu = [...page.contextMenus.entries()].find(([, menu]) => menu.menuComponent?.props.open === true);
    if (requestedMenu) {
      const [key, menu] = requestedMenu;
      const [x, y] = menu.menuComponent.props.popup_position || [0, 0];
      showContextMenu(page, key, x, y, menuReturnFocus);
    } else if (page.contextMenuPosition) {
      const { key, x, y } = page.contextMenuPosition;
      const menu = page.contextMenus.get(key);
      if (menu && menu.menuComponent?.props.open === undefined) showContextMenu(page, key, x, y, menuReturnFocus);
      else page.contextMenuPosition = null;
    }
    trackPageGeometry(page, message.tree);
    trackWindowState(page, message.tree);
    return requestedMenu;
  }

  /**
   * Restores eligible drafts, menu/table/input/page focus and page facilities in order.
   * @param {Object} page Newly installed DOM and controls.
   * @param {Object} message Accepted acknowledgements for pending live text.
   * @param {Object} state Captured drafts and focus identities.
   * @param {Array|undefined} requestedMenu Server-requested menu with focus priority.
   * @returns {void}
   */
  function restoreRenderState(page, message, state, requestedMenu) {
    const { edits, focus, pageFocus, tableFocus, menuState } = state;
    page.bases = new Map([...page.controls].filter(([, control]) => control.dataset.sensitive !== "true")
      .map(([cid, control]) => [cid, controlValue(control)]));
    for (const edit of edits) {
      // An edit has no target when its control is gone or can no longer be
      // found (locateControl); it is then not restored anywhere.
      const control = edit.target !== null && page.controls.get(edit.target);
      // A numeric field reports a bound while its text still differs. A render
      // carrying that report back is an echo, not a server change, so the
      // text being typed is kept exactly as an unrelated render keeps it.
      const base = page.bases.get(edit.target);
      const unchanged = base === edit.base || (edit.reported !== undefined && base === edit.reported);
      if (!control || edit.acknowledged || (!edit.live && !edit.password && !unchanged)) continue;
      if (edit.live && (control.disabled || control.closest("[hidden],[inert]"))) continue;
      if (control.type === "checkbox") control.checked = edit.value;
      else if (control.restoreChoice) control.restoreChoice(edit.value);
      else control.value = edit.value;
      control.restoreReported?.(edit.reported);
    }
    // A refused record stays for replayRenderIntents, which reports it when its
    // control cannot be found; otherwise a gone control retires its record.
    // A held value follows its control from render to render, and its
    // acknowledgement is read where the control is now.
    discardPending(record => {
      if (!(record.liveText || record.toggle || record.tableHold) || record.message.page !== page.address) return false;
      const { cid, tree } = record.held || record.origin;
      const at = locateControl(cid, tree, page.tree, Boolean(record.toggle || record.tableHold));
      const present = at !== null && (record.tableHold ? findComponent(page.tree, at)?.type === "table" : page.controls.has(at));
      if (!present) return !record.replay;
      record.held = { cid: at, tree: page.tree };
      return (message.input_requests?.[at] || 0) >= record.message.request;
    });
    restoreMenuNavigation(page, menuState);
    // Scroll boxes, scrollable tables and menu lists are rebuilt too; put
    // each back where it was before the page is painted.
    glide.restore(page);
    // Resolve table focus by identities after replacement, never by a stale row index.
    if (!requestedMenu && !menuState?.focus) {
      const target = page.tableFocusRequests.at(-1) || tableFocus;
      if (target) {
        const wrapper = [...page.element.querySelectorAll(".webui-table-wrap")].find(element => element.dataset.cid === target.cid);
        const row = [...(wrapper?.querySelectorAll("tr[data-row-key]") || [])].find(element => element.dataset.rowKey === target.row);
        const cell = target.column && [...(row?.children || [])].find(element => element.dataset.columnKey === target.column);
        if (row && !wrapper.inert) {
          const focusable = cell?.querySelector("input,select") || row;
          if (!focusable.disabled) {
            // Restoring focus must not pull the list back to the row against the
            // wheel; a requested row focus still brings the row into view.
            focusable.focus({ preventScroll: true });
            if (page.tableFocusRequests.length) row.scrollIntoView?.({ block: "nearest" });
          }
        }
      }
    }
    // Menu restoration also covers triggers and plain action buttons, which do
    // not appear in the form-control map. Never refocus a now-closed menu input.
    const focused = !menuState?.focus && focus && (focus.action
      ? [...page.element.querySelectorAll('button[data-component-type="button"]')].find(button => button.dataset.cid === focus.cid)
      : page.controls.get(focus.cid));
    if (focused && !focused.disabled && !focused.closest("[hidden],[inert]") &&
        (!requestedMenu || focused.closest(".webui-context-menu"))) {
      page.restoringFocus = true;
      try {
        focused.focus({ preventScroll: true });
        if (Number.isInteger(focus.start)) focused.setSelectionRange(focus.start, focus.end);
        else if (focus.whole) focused.select();
        if (focused.tagName === "TEXTAREA") {
          focused.scrollTop = focus.scrollTop;
          focused.scrollLeft = focus.scrollLeft;
        }
      } finally { page.restoringFocus = false; }
    }
    // A number field that had focus and did not get it back never sees a
    // blur, so its restored typed text takes display precision here.
    const unfocused = focus && !focus.action && page.controls.get(focus.cid);
    if (unfocused && unfocused !== document.activeElement) unfocused.formatDisplay?.();
    // A pointer action can focus the keyboard-enabled page itself. Replacing
    // that root must not strand the next key on the document outside its handlers.
    // Menu and explicit server focus retain priority over this local restoration.
    const presentation = { ...page.windowProps?.presentation, ...page.facilities.presentation };
    if (pageFocus === page.element.dataset.cid && page.element.tabIndex === 0 &&
        !page.element.hidden && !page.element.inert && !presentation.hidden &&
        !requestedMenu && !menuState?.focus) {
      page.element.focus({ preventScroll: true });
    }
    applyFacilities(page);
    const scrollRoot = page.element;
    window.requestAnimationFrame(() => {
      if (page.element === scrollRoot) applyScrollRequests(page);
    });
  }

  /**
   * Revalidates retained intents only after the accepted tree and local state are ready.
   * Transport, scope checks and replay limits remain owned by emit and pending.
   * @param {Object} page Fully restored page and current server-declared scopes.
   * @returns {void}
   */
  function replayRenderIntents(page) {
    let lost = false;
    for (const [request, record] of pending) {
      if (record.message.page !== page.address) continue;
      // The control the user acted on, wherever it now is. A control that only
      // took its ID (an unkeyed sibling was inserted or removed before it) is
      // another control and never receives the retry.
      const target = locateControl(record.origin.cid, record.origin.tree, page.tree, true);
      const component = target === null ? undefined : findComponent(page.tree, target);
      if (record.tabSelection && !canRetryTab(page, component, record)) {
        dropPending(request);
        continue;
      }
      if (!record.replay) continue;
      dropPending(request);
      // A control relabelled since (a keyed Start that became Stop) is not the
      // one the user acted on either.
      const acted = findComponent(record.origin.tree, record.origin.cid);
      if (!component || component.type !== acted?.type || (component.props.label ?? null) !== (acted?.props.label ?? null)) {
        lost = true;
        continue;
      }
      const scope = page.submissions[component.cid] || [];
      if (component.props.disabled || component.props.hidden || JSON.stringify(scope) !== JSON.stringify(record.scope)) continue;
      let payload = record.message.payload;
      if (record.message.event === "widget_drop") {
        const source = findComponent(page.tree, payload.source);
        const ids = (component.children || []).map(child => child.cid);
        if (!component.props.drag_destination || !source?.props.drag_source || source.props.drag_source !== record.dragSourceKey ||
            source.props.disabled || source.props.hidden || JSON.stringify(ids) !== JSON.stringify(payload.allocations.map(child => child.cid))) continue;
        const element = [...page.element.querySelectorAll("[data-cid]")].find(child => child.dataset.cid === component.cid);
        if (!element || element.closest("[hidden],[inert]")) continue;
        // Retry the insertion intent, not old pixel measurements. A changed
        // child set/order retires the drop instead of moving a different item.
        let index = payload.allocations.findIndex(child => payload.y < child.y + child.height / 2);
        if (index < 0) index = ids.length;
        const allocations = widgetAllocations(element, component);
        const y = index < allocations.length ? Math.ceil(allocations[index].y + allocations[index].height / 2) - 1 :
          allocations.length ? allocations.at(-1).y + allocations.at(-1).height : 0;
        payload = { ...payload, y: widgetCoordinate(y), allocations };
      }
      emit(page, component, record.message.event, payload, record);
    }
    // The server never applied it, and no control here is certainly the one the
    // user acted on: say so instead of dropping it silently.
    if (lost) notify("The page changed before your action reached it, so it was not applied.", "error");
  }

  /**
   * Fails closed after a renderer throws once the old registries are retired: the mounted
   * DOM can no longer match the accepted bindings and controls, so it goes inert, sends
   * nothing (an unbound event is dropped, never a submission of null values) and the
   * error is reported. The next accepted render replaces it and restores interaction.
   * @param {Object} page Page whose replacement render did not complete.
   * @param {Error} error The thrown renderer error.
   * @returns {void}
   */
  function failRender(page, error) {
    disconnectLayoutObservers(page);
    disposeRenderInputs(page);
    page.layoutObservers = [];
    page.inputDisposers = [];
    page.bindings = {};
    page.submissions = {};
    page.controls = new Map();
    page.contextMenus = new Map();
    page.popovers = new Map();
    page.hoverElements = new Map();
    if (page.element) page.element.inert = true;
    notify(`Display update failed: ${error?.message || "renderer error"}`, "error");
    reportRenderFailure(page, error);
  }

  /**
   * Lists up to eight script positions (file.js:line:column) from an error's stack. The
   * engine's leading "Name: message" header is removed first when the stack starts with
   * the error's own text, so that header contributes no position. Lines that start with
   * "at" or contain "@" are read, and only the script's file name and numbers are kept:
   * no function name, URL, query or message text.
   * @param {Error} error The thrown renderer error.
   * @returns {Array<string>} Positions, innermost first.
   */
  function failureFrames(error) {
    const frames = [];
    let stack = String(error?.stack || "");
    let header = "";
    try {
      header = String(error);
    } catch (_headerError) {
      header = "";
    }
    if (header && stack.startsWith(header)) stack = stack.slice(header.length);
    for (const line of stack.split("\n")) {
      if (!/^\s*at\s|@/.test(line)) continue;
      const place = /(?:^|[/(@\s])([a-z0-9_]{1,48}\.js)(?:\?[^\s:)]*)?:(\d{1,7}):(\d{1,7})\)?\s*$/.exec(line);
      if (place) frames.push(`${place[1]}:${place[2]}:${place[3]}`);
      if (frames.length === 8) break;
    }
    return frames;
  }

  /**
   * Reports a renderer failure to the server so it is recorded outside the page. Only
   * the page address, generation, the error's class name and its script positions are
   * sent; never the error message, tree, values or tokens. The full error stays in this
   * browser's console. The server bounds how often a page is logged. Reporting is best
   * effort and never throws.
   * @param {Object} page Page whose replacement render did not complete.
   * @param {Error} error The thrown renderer error.
   * @returns {void}
   */
  function reportRenderFailure(page, error) {
    window.console?.error?.("WebUI render failed", error);
    if (!socket || socket.readyState !== WebSocket.OPEN || !page.address || !(page.generation > 0)) return;
    const named = typeof error?.name === "string" && /^[A-Za-z][A-Za-z0-9]{0,63}$/.test(error.name);
    const report = { type: "client_error", page: page.address, generation: page.generation,
      error: named ? error.name : "Error" };
    const frames = failureFrames(error);
    if (frames.length) report.frames = frames;
    try {
      socket.send(JSON.stringify(report));
    } catch (_sendError) {
      // The toast above already told the viewer; a closing socket has nowhere to report.
    }
  }

  /**
   * Coordinates admission, capture, retirement, installation, restoration and replay.
   * A renderer throw during installation fails closed; see failRender.
   * Native-presentation metadata travels with the accepted tree and its facilities.
   * @param {Object} message Server render envelope for an attached page.
   * @returns {void}
   */
  function acceptRender(message) {
    const page = pages.get(message.page);
    if (!page || !admitRender(page, message)) return;
    const state = captureRenderState(page, message);
    retireRender(page, message);
    let requestedMenu;
    try {
      requestedMenu = installRender(page, message, state);
    } catch (error) {
      failRender(page, error);
      return;
    }
    restoreRenderState(page, message, state, requestedMenu);
    replayRenderIntents(page);
  }

  /** Displays a literal, temporary status notice without interpreting message markup. */
  function notify(text, level = "info") {
    const message = node("div", `notification ${level}`, text);
    notifications.append(message);
    window.setTimeout(() => message.remove(), 5000);
  }

  /** Retires one page for explicit closure or an authoritative catalog removal. */
  function retirePage(address) {
    const page = pages.get(address);
    if (!page) return;
    page.trackedPointer?.finish({ type: "close" });
    discardPending(record => record.message.page === address);
    disconnectLayoutObservers(page);
    disposeRenderInputs(page);
    clearWheel(page);
    stopWindowGeometry(page);
    stopWindowState(page);
    storyRenderers.dispose(page);
    page.element?.remove();
    pages.delete(address);
    tooltips.refresh();
  }

  /**
   * Routes server envelopes, keeping page selection and modal routing within this window.
   * A stale-event retry requires matching request/page/control/event correlation; other
   * refusals do not replay user actions. The server still validates all routing authority.
   */
  function receive(event) {
    const message = JSON.parse(event.data);
    if (message.type === "hello" || message.type === "pages") {
      if (message.type === "hello" && message.limits) wireLimits = message.limits;
      statusNode.textContent = "Connected";
      statusNode.className = "visually-hidden";
      // Both hello and pages carry the complete registry descriptor list.
      const addresses = new Set(message.pages.map(descriptor => descriptor.address));
      for (const address of pages.keys()) if (!addresses.has(address)) retirePage(address);
      message.pages.forEach((descriptor) => {
        if (requestedPage && descriptor.address !== requestedPage &&
            !descriptor.modal_for?.includes(requestedPage)) return;
        if (descriptor.title && (!requestedPage || descriptor.address === requestedPage)) document.title = descriptor.title;
        const page = pages.get(descriptor.address) || { address: descriptor.address };
        pages.set(descriptor.address, page);
        // Opening or closing a modal announces the page list again. Resuming a
        // live attachment is refused by the core and must not reset its drafts.
        if (message.type === "pages" && page.attaching) return;
        page.attaching = true;
        socket.send(JSON.stringify({ type: "attach", page: descriptor.address, version: VERSION, resume: page.resume }));
      });
    } else if (message.type === "render") acceptRender(message);
    else if (message.type === "clear_sensitive") {
      discardPending(record => record.scope.some(cid => message.cids.includes(cid)));
      pages.forEach((page) => message.cids.forEach((cid) => {
        const control = page.controls?.get(cid); if (control) control.value = "";
        page.bases?.delete(cid);
      }));
    }
    else if (message.type === "page_closed") {
      retirePage(message.page);
    } else if (message.type === "refusal") {
      const refusedPage = pages.get(message.page);
      // A 2.54+ server names the generation it has delivered and sends no new
      // tree with the refusal. When this page already shows that tree, and no
      // hold is keeping a newer one aside, act now: the next render may never
      // come. Otherwise the render on its way replays the intent.
      const current = message.reason === "stale_generation" && Number.isInteger(message.generation) &&
        refusedPage && !refusedPage.deferredRender && refusedPage.generation >= message.generation;
      if (message.reason === "stale_generation" && message.event === "scrolled") {
        // The refused ID may name another control by now (followPageState), so
        // forget every measurement: each container reports again when it scrolls.
        refusedPage?.scrollMeasurements?.clear();
        // Measure again against the shown tree; the report skips an unchanged size.
        if (current) [...(refusedPage.element?.querySelectorAll("[data-cid]") || [])]
          .find(element => element.dataset.cid === message.cid)?.dispatchEvent(new Event("scroll"));
      }
      // The server never evaluated a stale geometry report, and its hidden
      // field is not replayed. Forget the value so the window is measured and
      // reported again: now when this page shows the delivered tree, otherwise
      // by the next poll or page hide. An evaluated refusal stays final.
      if (message.reason === "stale_generation" && Number.isInteger(message.request) &&
          message.request === refusedPage?.geometryRequest) {
        refusedPage.geometryRequest = null;
        refusedPage.lastGeometry = null;
        if (current) refusedPage.reportGeometry?.();
      }
      const record = pending.get(message.request);
      const matches = record && ["page", "cid", "event"].every(key => record.message[key] === message[key]);
      // A superseded/acknowledged edit no longer has retry authority or a
      // user-visible failure. Only a still-correlated intent may report staleness.
      if (message.reason === "stale_generation" && !matches) return;
      if (message.reason === "stale_generation" && matches &&
          (record.tabSelection ? Date.now() < record.tabSelection.deadline : record.attempt < STALE_REPLAY_LIMIT)) {
        record.replay = true;
        if (current) replayRenderIntents(refusedPage);
      } else {
        if (matches) dropPending(message.request);
        if (!(message.reason === "stale_generation" && message.event === "scrolled")) {
          notify(message.message || "Request refused", "error");
        }
      }
    }
  }

  /** Reconnects the authenticated same-origin socket with bounded backoff and clears old retries. */
  function connect() {
    const scheme = window.location.protocol === "https:" ? "wss:" : "ws:";
    socket = new WebSocket(`${scheme}//${window.location.host}/ws`);
    socket.addEventListener("open", () => { reconnectDelay = 250; });
    socket.addEventListener("message", receive);
    socket.addEventListener("close", () => {
      pages.forEach(page => {
        page.disconnected = true;
        page.attaching = false;
        page.deferredRender = null;
        page.splitDragging = page.columnDragging = page.editingCell = page.pointerActive = page.rowDragging = false;
        if (page.element) {
          page.element.inert = true;
          // Modal dialogs escape ancestor inertness in the browser top layer.
          page.element.querySelectorAll("dialog").forEach(dialog => { dialog.inert = true; });
        }
        disposeRenderInputs(page);
      });
      pages.forEach(page => page.trackedPointer?.finish({ type: "disconnect" }));
      discardPending(() => true);
      pages.forEach(clearWheel);
      statusNode.textContent = "Disconnected; reconnecting";
      statusNode.className = "connection-status";
      window.setTimeout(connect, reconnectDelay);
      reconnectDelay = Math.min(5000, reconnectDelay * 2);
    });
    socket.addEventListener("error", () => socket.close());
  }

  /** Flushes final observations without turning reload/navigation into page closure. */
  function leavingPages() {
    if (!socket || socket.readyState !== WebSocket.OPEN) return;
    pages.forEach((page) => {
      flushWheel(page);
      // End every hold: one left set defers the held tree again, and the last
      // geometry report is then skipped.
      page.selectHold = null;
      page.columnDragging = false;
      page.splitDragging = false;
      page.editingCell = false;
      page.pointerActive = false;
      page.rowDragging = false;
      if (page.deferredRender) { const deferred = page.deferredRender; page.deferredRender = null; acceptRender(deferred); }
      if (!Number.isInteger(page.generation)) return;
      page.reportGeometry?.();
    });
  }

  // Pagehide also fires on reload and history navigation. The socket's loss is
  // resumable; only the host's managed-window close signal owns page closure.
  window.addEventListener("pagehide", leavingPages);

  window.LichWebUI = Object.freeze({ VERSION, renderers, render });
  connect();
})();
