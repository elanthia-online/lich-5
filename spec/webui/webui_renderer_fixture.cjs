// Shared dependency-free DOM/socket fixture for the shipped renderer.
const { browserAssets } = require("./webui_assets_fixture.cjs");
const vm = require("node:vm");

/**
 * Runs the shipped renderer against deterministic DOM/socket doubles.
 * Tests explicitly drain animation frames and deliver server envelopes; dimensions
 * are fixture values, so this helper cannot establish browser layout or OS geometry.
 * @param {string|null} target Requested page address, or null for the page selector.
 * @returns {Object} Recorded messages, synthetic DOM, and frame/delivery controls.
 */
function fixture(target) {
  class Element {
    constructor(tag) {
      if (['button', 'input', 'select', 'textarea'].includes(tag)) this.disabled = false;
      this.tagName = tag; this.children = []; this.dataset = {}; this.style = {
        setProperty(name, value) { this[name] = value; },
        removeProperty(name) { const old = this[name] || ''; delete this[name]; return old; },
        getPropertyValue(name) { return this[name] || ''; }
      };
      const classes = new Set();
      this.classList = {
        add: (...names) => names.forEach(name => classes.add(name)),
        toggle: (name, force) => { if (force ?? !classes.has(name)) classes.add(name); else classes.delete(name); },
        contains: name => classes.has(name) || String(this.className || '').split(' ').includes(name)
      };
      this.listeners = {}; this.isConnected = true; this.attributes = {};
      this.clientWidth = 340; this.clientHeight = 144; this.scrollWidth = 340; this.scrollHeight = 144;
    }
    append(...children) { children.forEach(child => { child.parent = this; this.children.push(child); }); }
    replaceChildren(...children) { this.children.forEach(child => { child.isConnected = false; }); this.children = []; this.append(...children); }
    focus() { document.activeElement = this; }
    closest() { return null; }
    contains(target) { return this === target || this.children.some(child => child.contains?.(target)); }
    click() { this.listeners.click?.({}); }
    getClientRects() { return this.hidden ? [] : [this.getBoundingClientRect()]; }
    // Only the selectors the picture-hold swap uses are matched by class or tag.
    matchesPictureSelector(selector) {
      if (selector === 'img') return this.tagName === 'img';
      return ['.composite-image', '.webui-scroll', '.webui-story-host'].includes(selector) && this.classList.contains(selector.slice(1));
    }
    querySelector(selector) {
      if (selector === '.composite-image' || selector === '.webui-scroll') return this.querySelectorAll(selector)[0] || null;
      const cid = selector.match(/^\[data-cid="(.*)"\]$/)?.[1];
      for (const child of this.children) {
        if (child.dataset.cid === cid) return child;
        const nested = child.querySelector?.(selector);
        if (nested) return nested;
      }
      return null;
    }
    // Width-group layout uses this selector after each render; other DOM layout
    // checks use jsdom rather than this dependency-free fixture's synthetic geometry.
    querySelectorAll(selector) {
      return this.children.flatMap(child => [
        ...(selector === '[data-width-groups]' && child.dataset.widthGroups ? [child] : []),
        ...(child.matchesPictureSelector?.(selector) ? [child] : []),
        ...(selector === 'dialog[open]' && child.tagName === 'dialog' && child.open ? [child] : []),
        ...(child.querySelectorAll?.(selector) || [])
      ]);
    }
    setAttribute(name, value) { this.attributes[name] = value; }
    setPointerCapture() {}
    getBoundingClientRect() { return { left: 0, top: 0, width: this.clientWidth, height: this.clientHeight }; }
    addEventListener(name, callback) {
      // Several element handlers may share an event; call each in registration order.
      const prior = this.listeners[name];
      this.listeners[name] = prior ? event => { prior(event); callback(event); } : callback;
    }
    remove() { if (this.parent) this.parent.children = this.parent.children.filter(child => child !== this); }
    before(next) { const parent = this.parent; if (parent) { next.parent = parent; parent.children.splice(parent.children.indexOf(this), 0, next); } }
    replaceWith(next) { const parent = this.parent; if (parent) { this.remove(); parent.append(next); } }
    showModal() { this.open = true; }
  }
  const elements = Object.fromEntries(['pages', 'status', 'notifications', 'announcer'].map(id => [id, new Element('div')]));
  const documentEvents = {}, documentListeners = {};
  const document = { title: '', activeElement: null, body: new Element('body'), createElement: tag => new Element(tag),
    documentElement: new Element('html'),
    getElementById: id => elements[id],
    querySelectorAll: selector => elements.pages.querySelectorAll(selector),
    addEventListener(name, callback) {
      // Several document handlers may share an event; call each in registration order.
      (documentListeners[name] ||= []).push(callback);
      documentEvents[name] ||= event => documentListeners[name].forEach(listener => listener(event));
    } };
  const sent = [], resized = [], listeners = {}, windowEvents = {}, windowListeners = {};
  let timer = 0;
  const frames = [];
  class WebSocket {
    static OPEN = 1;
    readyState = 1;
    addEventListener(name, callback) { listeners[name] = callback; }
    send(raw) { sent.push(JSON.parse(raw)); }
  }
  const window = { location: { protocol: 'http:', host: '127.0.0.1', search: target === null ? '' : `?page=${target}` },
    innerWidth: 800, innerHeight: 600, outerWidth: 800, outerHeight: 630, screenX: 0, screenY: 0,
    requestAnimationFrame: work => frames.push(work), resizeTo: (...size) => resized.push(size), setTimeout: () => ++timer, clearTimeout() {},
    setInterval: () => ++timer, clearInterval() {},
    addEventListener(name, callback) {
      (windowListeners[name] ||= []).push(callback);
      windowEvents[name] ||= event => windowListeners[name].forEach(listener => listener(event));
    },
    getComputedStyle: element => ({ visibility: element.style.visibility || 'visible' }),
    removeEventListener(name, callback) {
      windowListeners[name] = (windowListeners[name] || []).filter(listener => listener !== callback);
    } };
  const context = vm.createContext({ window, document, WebSocket, URL, URLSearchParams,
    CSS: { escape: value => value }, queueMicrotask: work => work() });
  for (const asset of browserAssets()) vm.runInContext(asset.source, context, { filename: asset.name });
  return { document, documentEvents, elements, sent, resized, windowEvents, window,
    frame: () => { frames.splice(0).forEach(work => work()); },
    receive: message => listeners.message({ data: JSON.stringify(message) }) };
}

module.exports = { fixture };
