// The PadDeck web panel: pairs with the Mac agent, keeps a WebSocket open and renders the pages.

import { icon } from './icons.js';
import { HISTORY, createWidget, fmt, h, replace, topicsFor, unlockAudio } from './widgets.js';

const PROTOCOL_VERSION = 1;
const APP_VERSION = '0.1.0';
const root = document.getElementById('app');

// MARK: Storage and device

const saved = {
  get(key, fallback = null) {
    try {
      return localStorage.getItem(`paddeck.${key}`) ?? fallback;
    } catch {
      return fallback;
    }
  },
  set(key, value) {
    try {
      if (value == null) localStorage.removeItem(`paddeck.${key}`);
      else localStorage.setItem(`paddeck.${key}`, String(value));
    } catch {
      // Storage is full or blocked; settings then last for this visit only.
    }
  },
};

const token = () => saved.get('token');
const isStandalone = () => navigator.standalone === true || matchMedia('(display-mode: standalone)').matches;

function deviceModel() {
  const agent = navigator.userAgent;
  // iPadOS Safari presents itself as a Mac; touch gives it away.
  if (/iPad/.test(agent) || (/Macintosh/.test(agent) && navigator.maxTouchPoints > 1)) return 'iPad';
  if (/iPhone/.test(agent)) return 'iPhone';
  if (/Android/.test(agent)) return 'Android';
  if (/Macintosh/.test(agent)) return 'Mac';
  return 'Browser';
}

const deviceName = () => saved.get('name') || deviceModel();

function systemVersion() {
  const version = navigator.userAgent.match(/Version\/([\d.]+)/);
  return version ? `Safari ${version[1]}` : 'Web';
}

function normalizeCode(text) {
  return String(text ?? '').toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 8);
}

function formatCode(text) {
  const code = normalizeCode(text);
  return code.length > 4 ? `${code.slice(0, 4)}-${code.slice(4)}` : code;
}

// MARK: State

const state = {
  connection: 'connecting',
  welcome: null,
  stats: null,
  history: { cpu: [], gpu: [], rx: [], tx: [] },
  nowPlaying: null,
  nowPlayingAt: 0,
  artworkURL: null,
  audio: null,
  sessions: null,
  calendar: null,
};
const TOPIC_OF = {
  stats: 'stats', nowPlaying: 'media', audio: 'media', sessions: 'sessions', calendar: 'calendar', mail: 'mail',
};

let layout = null;
/// The ETag of the screens shown, to tell whether the Mac's changed.
let layoutTag = null;
let layoutRefresh = null;
let pageIndex = 0;
const pages = [];
let panel = null;
let artworkCache = null;
const answered = new Set();

// MARK: Connection

let socket = null;
let lastHeard = 0;
let reconnectDelay = 1000;
let reconnectTimer = null;
let subscribedKey = '';
let nextActionID = 1;
const pendingActions = new Map();

function connect() {
  clearTimeout(reconnectTimer);
  if (!token() || !panel) return;
  if (socket && (socket.readyState === WebSocket.OPEN || socket.readyState === WebSocket.CONNECTING)) return;
  setConnection('connecting');
  const ws = new WebSocket(`wss://${location.host}/ws?token=${encodeURIComponent(token())}`);
  socket = ws;
  ws.onopen = () => {
    lastHeard = Date.now();
    subscribedKey = '';
    sendHello();
  };
  ws.onmessage = (event) => {
    lastHeard = Date.now();
    let message;
    try {
      message = JSON.parse(event.data);
    } catch {
      return;
    }
    handle(message);
  };
  ws.onclose = () => {
    if (socket !== ws) return;
    socket = null;
    disconnected();
  };
}

function dropSocket() {
  if (!socket) return;
  const ws = socket;
  socket = null;
  ws.onclose = null;
  ws.onmessage = null;
  try {
    ws.close();
  } catch {
    // Already closed.
  }
}

async function disconnected() {
  for (const resolve of pendingActions.values()) resolve({ ok: false, message: 'The connection to the Mac dropped.' });
  pendingActions.clear();
  setConnection('offline');
  // The socket can't say why it was refused, so ask whether this iPad is still paired.
  try {
    const response = await fetch('/api/session', { headers: { Authorization: `Bearer ${token()}` }, cache: 'no-store' });
    if (response.status === 401) {
      forgetPairing();
      showPairing({ notice: 'This iPad was unpaired on the Mac. Pair it again with a new code.' });
      return;
    }
  } catch {
    // The Mac is asleep, off or on another network.
  }
  scheduleReconnect();
}

function scheduleReconnect() {
  clearTimeout(reconnectTimer);
  reconnectTimer = setTimeout(connect, reconnectDelay);
  reconnectDelay = Math.min(15000, reconnectDelay * 2);
}

function send(message) {
  if (socket?.readyState === WebSocket.OPEN) socket.send(JSON.stringify(message));
}

function sendHello() {
  send({
    hello: {
      _0: {
        deviceID: saved.get('device', ''),
        deviceName: deviceName(),
        model: deviceModel(),
        systemVersion: systemVersion(),
        appVersion: `web ${APP_VERSION}`,
        protocolVersion: PROTOCOL_VERSION,
      },
    },
  });
}

function perform(action) {
  return new Promise((resolve) => {
    if (socket?.readyState !== WebSocket.OPEN || !state.welcome) {
      resolve({ ok: false, message: 'Not connected to the Mac.' });
      return;
    }
    const id = nextActionID++;
    const timeout = setTimeout(() => {
      pendingActions.delete(id);
      resolve({ ok: false, message: 'The Mac didn’t answer.' });
    }, 10000);
    pendingActions.set(id, (result) => {
      clearTimeout(timeout);
      pendingActions.delete(id);
      resolve(result);
    });
    send({ perform: { _0: { id, action } } });
  });
}

// Pings keep the agent from closing a quiet connection, and show when the network silently dropped it.
setInterval(() => {
  if (socket?.readyState !== WebSocket.OPEN) return;
  if (Date.now() - lastHeard > 25000) {
    dropSocket();
    disconnected();
    return;
  }
  send({ ping: { _0: Date.now() } });
}, 10000);

function handle(message) {
  const [type] = Object.keys(message);
  const payload = message[type] ?? {};
  const value = payload._0;
  switch (type) {
    case 'welcome':
      state.welcome = value;
      reconnectDelay = 1000;
      saved.set('agentName', value.agentName);
      setConnection('connected');
      subscribe(true);
      // The screens may have changed while this iPad was away.
      if (value.layoutTag && value.layoutTag !== layoutTag) refreshLayout(value.layoutTag);
      // And PadDeck itself, with this page's files.
      checkForUpdate(value.panelTag);
      break;
    case 'stats':
      state.stats = value;
      pushHistory('cpu', value.cpu.usage);
      pushHistory('gpu', value.gpu?.usage ?? 0);
      pushHistory('rx', value.network.receivedPerSecond);
      pushHistory('tx', value.network.sentPerSecond);
      break;
    case 'nowPlaying':
      state.nowPlaying = value ?? null;
      state.nowPlayingAt = Date.now();
      state.artworkURL = artworkFor(value);
      break;
    case 'audio':
      state.audio = value;
      break;
    case 'sessions':
      state.sessions = value;
      for (const id of answered) if (!value.permissions.some((request) => request.id === id)) answered.delete(id);
      renderPrompt();
      break;
    case 'calendar':
      state.calendar = value;
      break;
    case 'mail':
      state.mail = value;
      break;
    case 'actionResult':
      pendingActions.get(value.id)?.(value);
      return;
    case 'notice':
      toast(value.text, value.level === 'error' ? 'error' : 'info');
      return;
    case 'goodbye':
      if (payload.reason) toast(payload.reason, 'error');
      return;
    case 'layoutChanged':
      refreshLayout(payload.tag);
      return;
    default:
      return;
  }
  updateWidgets(TOPIC_OF[type]);
}

function pushHistory(key, value) {
  const list = state.history[key];
  list.push(Number(value) || 0);
  if (list.length > HISTORY) list.shift();
}

function artworkFor(track) {
  if (!track) return null;
  if (typeof track.artwork === 'string' && /^[A-Za-z0-9+/=]+$/.test(track.artwork)) {
    artworkCache = { id: track.artworkID, url: `data:image/jpeg;base64,${track.artwork}` };
  }
  if (typeof track.artworkURL === 'string' && /^https:\/\//i.test(track.artworkURL)) return track.artworkURL;
  return artworkCache && artworkCache.id === track.artworkID ? artworkCache.url : null;
}

function wantedTopics() {
  const topics = new Set(pages[pageIndex]?.topics ?? []);
  if (saved.get('approvals', '1') === '1') topics.add('approvals');
  return [...topics].sort();
}

function subscribe(force = false) {
  const topics = wantedTopics();
  const key = topics.join(',');
  if (!force && key === subscribedKey) return;
  subscribedKey = key;
  send({ subscribe: { topics } });
}

function setConnection(value) {
  state.connection = value;
  if (!panel) return;
  panel.root.classList.toggle('offline', value !== 'connected');
  const name = state.welcome?.agentName ?? saved.get('agentName') ?? 'Mac';
  panel.name.textContent = name;
  panel.status.textContent = value === 'connected' ? '' : value === 'connecting' ? 'Connecting…' : 'Not reachable, retrying…';
  panel.dot.className = `status-dot ${value === 'connected' ? 'good' : value === 'connecting' ? 'warn' : 'bad'}`;
  updateWidgets('connection');
}

// MARK: Updates

/// The version of the panel's files this page came with: the Mac writes it into the page.
const PANEL_TAG = document.querySelector('meta[name="paddeck-panel"]')?.content || null;
let pendingUpdate = null;
let updateTimer = null;

/// Gets the version of the panel's files the Mac serves. When it's another one (PadDeck was updated on the Mac), the
/// page reloads to match, as soon as that loses nothing.
function checkForUpdate(tag) {
  pendingUpdate = tag && PANEL_TAG && tag !== PANEL_TAG && !reloadedRecently(tag) ? tag : null;
  reloadWhenQuiet();
}

function reloadWhenQuiet() {
  clearTimeout(updateTimer);
  // Only while the Mac answers: without it, the reload would bring back the old files the iPad keeps.
  if (!pendingUpdate || state.connection !== 'connected') return;
  if (isBusy()) {
    updateTimer = setTimeout(reloadWhenQuiet, 3000);
    return;
  }
  try {
    sessionStorage.setItem('paddeck.reloaded', `${pendingUpdate} ${Date.now()}`);
  } catch {
    return;
  }
  location.reload();
}

/// Whether this page reloaded for that version a moment ago, and didn't get it: it doesn't try again right away.
function reloadedRecently(tag) {
  try {
    const [last, at] = (sessionStorage.getItem('paddeck.reloaded') ?? '').split(' ');
    return last === tag && Date.now() - Number(at) < 10 * 60 * 1000;
  } catch {
    return true;
  }
}

/// Whether reloading now would lose something: a permission prompt or the settings on screen, typing, or a
/// widget's state, like a running timer.
function isBusy() {
  if (shownPrompt || (panel && !panel.sheetLayer.hidden)) return true;
  if (document.activeElement?.matches?.('input, textarea, select')) return true;
  return pages.some((page) => page?.widgets.some((widget) => widget.busy?.()));
}

// MARK: Pairing

function forgetPairing() {
  dropSocket();
  clearTimeout(reconnectTimer);
  saved.set('token', null);
  saved.set('device', null);
  state.welcome = null;
  panel = null;
}

function showPairing({ code = '', error = '', notice = '', busy = false } = {}) {
  forgetPairing();
  const codeInput = h('input', {
    class: 'code-input', autocomplete: 'off', autocapitalize: 'characters', autocorrect: 'off', spellcheck: 'false',
    maxlength: '9', placeholder: 'ABCD-EFGH', 'aria-label': 'Pairing code', enterkeyhint: 'go',
  });
  codeInput.value = formatCode(code);
  codeInput.addEventListener('input', () => {
    codeInput.value = formatCode(codeInput.value);
  });
  const nameInput = h('input', {
    class: 'text-input', maxlength: '60', placeholder: deviceModel(), 'aria-label': 'Name of this iPad', autocomplete: 'off',
  });
  nameInput.value = saved.get('name') ?? '';
  const submit = h('button', { class: 'primary-button', type: 'submit' }, busy ? 'Pairing…' : 'Pair');
  submit.disabled = busy;
  const errorText = h('p', { class: 'error', role: 'alert' }, error);
  const form = h('form', {
    class: 'pair-form',
    onsubmit: (event) => {
      event.preventDefault();
      saved.set('name', nameInput.value.trim() || null);
      pair(codeInput.value);
    },
  }, h('label', { class: 'field-label' }, 'Code from the Mac'), codeInput,
  h('label', { class: 'field-label' }, 'Name of this iPad'), nameInput, submit, errorText);

  replace(root, h('main', { class: 'pairing' },
    h('img', { class: 'app-icon', src: '/icon-180.png', alt: '' }),
    h('h1', null, 'Pair with your Mac'),
    h('p', { class: 'lead' }, 'On the Mac, choose “Pair an iPad…” in PadDeck’s menu, or run ',
      h('code', null, 'paddeck-agent --pair'), '. Then enter the code it shows.'),
    notice ? h('p', { class: 'notice' }, notice) : null,
    form));
  if (!busy && !code) setTimeout(() => codeInput.focus(), 50);
}

async function pair(text) {
  const code = normalizeCode(text);
  if (code.length !== 8) {
    showPairing({ code, error: 'The code has 8 letters and digits, like ABCD-EFGH.' });
    return;
  }
  showPairing({ code, busy: true });
  try {
    const response = await fetch('/api/pair', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ code, name: deviceName(), model: deviceModel() }),
      cache: 'no-store',
    });
    const body = await response.json().catch(() => ({}));
    if (!response.ok || !body.token) {
      showPairing({ code, error: body.error ?? `Pairing didn’t work (${response.status}).` });
      return;
    }
    saved.set('token', body.token);
    saved.set('device', body.deviceID);
    saved.set('agentName', body.agentName);
    saved.set('homeTip', null);
    // The claim lets a Home Screen copy of this page, which has storage of its own, pick up the pairing.
    location.replace(`/?claim=${encodeURIComponent(body.claim)}`);
  } catch {
    showPairing({ code, error: 'The Mac isn’t reachable. Check that it’s awake and on the same network.' });
  }
}

async function redeemClaim(claim) {
  try {
    const response = await fetch('/api/claim', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ claim }),
      cache: 'no-store',
    });
    const body = await response.json().catch(() => ({}));
    if (!response.ok || !body.token) return body.error ?? 'This link doesn’t work anymore.';
    saved.set('token', body.token);
    saved.set('device', body.deviceID);
    saved.set('agentName', body.agentName);
    return null;
  } catch {
    return 'The Mac isn’t reachable. Check that it’s awake and on the same network.';
  }
}

// MARK: Panel

function showPanel() {
  const name = h('span', { class: 'mac-name' });
  const status = h('span', { class: 'connection-text' });
  const dot = h('span', { class: 'status-dot warn' });
  const tabs = h('nav', { class: 'tabs', role: 'tablist' });
  const settingsButton = h('button', { class: 'icon-button', 'aria-label': 'Settings', onclick: openSettings },
    icon('slider.horizontal.3'));
  const stage = h('div', { class: 'stage' });
  const promptLayer = h('div', { class: 'prompt-layer', hidden: true });
  const sheetLayer = h('div', { class: 'sheet-layer', hidden: true });
  const toasts = h('div', { class: 'toasts', 'aria-live': 'polite' });
  const tip = homeScreenTip();
  const rootElement = h('div', { class: 'panel offline' },
    h('header', { class: 'topbar' }, h('div', { class: 'bar-left' }, dot, name, status), tabs,
      h('div', { class: 'bar-right' }, settingsButton)),
    stage, tip, promptLayer, sheetLayer, toasts);
  panel = { root: rootElement, name, status, dot, tabs, stage, promptLayer, sheetLayer, toasts };
  pages.length = 0;
  renderTabs();
  replace(root, rootElement);
  enableSwipe(stage);
  setConnection('connecting');
  showPage(Math.min(Number(saved.get('page', '0')) || 0, layout.pages.length - 1));
}

const widgetContext = {
  perform,
  toast: (text, kind) => toast(text, kind),
  requestCalendarAccess: () => send({ requestCalendarAccess: {} }),
};

function renderTabs() {
  replace(panel.tabs, layout.pages.map((page, index) =>
    h('button', { class: 'tab', role: 'tab', onclick: () => showPage(index) }, page.name)));
}

/// A widget's settings without its spots: widgets that match can be moved instead of made again.
const widgetKey = (spec) => JSON.stringify({ ...spec, frame: undefined, portrait: undefined });

/// `spare` holds widgets from the screens before a change, to reuse where their settings match.
function buildPage(index, spare) {
  const spec = layout.pages[index];
  const element = h('section', { class: 'page', role: 'tabpanel', 'aria-label': spec.name });
  const widgets = [];
  const tiles = [];
  for (const widgetSpec of spec.widgets) {
    const reused = spare?.get(widgetKey(widgetSpec))?.shift();
    const widget = reused?.widget ?? createWidget(widgetSpec, widgetContext);
    const tile = reused?.tile ?? h('div', { class: `tile k-${widgetSpec.kind}` }, widget.el);
    const [x, y, w, hgt] = widgetSpec.frame;
    const [px, py, pw, ph] = widgetSpec.portrait ?? widgetSpec.frame;
    for (const [name, value] of Object.entries({ lc: x + 1, lr: y + 1, lw: w, lh: hgt, pc: px + 1, pr: py + 1, pw, ph })) {
      tile.style.setProperty(`--${name}`, String(value));
    }
    element.append(tile);
    widgets.push(widget);
    tiles.push(tile);
  }
  panel.stage.append(element);
  return { element, widgets, tiles, topics: topicsFor(spec.widgets) };
}

/// Fetches the screens again after the Mac said they changed, and swaps them in without reloading the page.
function refreshLayout(tag) {
  if (!layout || !panel || (tag && tag === layoutTag)) return;
  if (layoutRefresh) {
    layoutRefresh.again = true;
    return;
  }
  layoutRefresh = { again: false };
  loadLayout()
    .then(({ loaded, tag: newTag }) => {
      if (newTag !== layoutTag) applyLayout(loaded, newTag);
    })
    .catch(() => {
      // Keeps the screens it has; the next change or reconnect tries again.
    })
    .finally(() => {
      const again = layoutRefresh?.again;
      layoutRefresh = null;
      if (again) refreshLayout();
    });
}

/// Puts new screens in place, on the same page if it's still there. Widgets whose settings didn't change keep
/// running (a timer keeps counting) and only move to their new spots.
function applyLayout(next, tag) {
  const shownName = layout.pages[pageIndex]?.name;
  const spare = new Map();
  pages.forEach((page, index) => {
    if (!page) return;
    page.element.remove();
    layout.pages[index].widgets.forEach((spec, i) => {
      const key = widgetKey(spec);
      if (!spare.has(key)) spare.set(key, []);
      spare.get(key).push({ widget: page.widgets[i], tile: page.tiles[i] });
    });
  });
  layout = next;
  layoutTag = tag;
  pages.length = 0;
  renderTabs();
  if (spare.size) layout.pages.forEach((_, index) => { pages[index] = buildPage(index, spare); });
  const named = layout.pages.findIndex((page) => page.name === shownName);
  showPage(named >= 0 ? named : Math.min(pageIndex, layout.pages.length - 1));
}

function showPage(index) {
  if (!layout || !panel) return;
  const count = layout.pages.length;
  pageIndex = ((index % count) + count) % count;
  saved.set('page', pageIndex);
  pages[pageIndex] ??= buildPage(pageIndex);
  pages.forEach((page, i) => page && page.element.classList.toggle('current', i === pageIndex));
  [...panel.tabs.children].forEach((tab, i) => {
    tab.classList.toggle('current', i === pageIndex);
    tab.setAttribute('aria-selected', String(i === pageIndex));
  });
  for (const widget of pages[pageIndex].widgets) {
    widget.update?.(state);
    widget.tick?.(Date.now());
  }
  subscribe();
}

function updateWidgets(topic) {
  const page = pages[pageIndex];
  if (!page) return;
  if (topic && topic !== 'connection' && !page.topics.has(topic)) return;
  for (const widget of page.widgets) widget.update?.(state);
}

setInterval(() => {
  const now = Date.now();
  for (const page of pages) if (page) for (const widget of page.widgets) widget.tick?.(now);
  tickPrompt(now);
}, 1000);

function enableSwipe(element) {
  let start = null;
  element.addEventListener('touchstart', (event) => {
    const target = event.target;
    if (event.touches.length !== 1 || target.closest('input, .no-swipe, .scroll')) {
      start = null;
      return;
    }
    start = { x: event.touches[0].clientX, y: event.touches[0].clientY, at: Date.now() };
  }, { passive: true });
  element.addEventListener('touchend', (event) => {
    if (!start) return;
    const touch = event.changedTouches[0];
    const dx = touch.clientX - start.x;
    const dy = touch.clientY - start.y;
    if (Math.abs(dx) > 80 && Math.abs(dy) < 60 && Date.now() - start.at < 700) showPage(pageIndex + (dx < 0 ? 1 : -1));
    start = null;
  }, { passive: true });
}

function homeScreenTip() {
  if (isStandalone() || saved.get('homeTip') === 'done' || deviceModel() !== 'iPad') return null;
  const tip = h('div', { class: 'home-tip' },
    icon('plus.app'),
    h('span', null, 'Add PadDeck to your Home Screen to open it full screen: tap ', icon('square.and.arrow.up', 'icon inline'),
      ' Share, then “Add to Home Screen”. It stays paired.'),
    h('button', {
      class: 'icon-button small',
      'aria-label': 'Hide',
      onclick: () => {
        saved.set('homeTip', 'done');
        tip.remove();
      },
    }, icon('xmark')));
  return tip;
}

// MARK: Permission prompts

let shownPrompt = null;
let promptTimer = null;

function openPrompts() {
  if (saved.get('approvals', '1') !== '1') return [];
  return (state.sessions?.permissions ?? []).filter((request) => !answered.has(request.id));
}

function renderPrompt() {
  if (!panel) return;
  const requests = openPrompts();
  const request = requests[0];
  if (!request) {
    shownPrompt = null;
    panel.promptLayer.hidden = true;
    panel.promptLayer.replaceChildren();
    return;
  }
  if (shownPrompt?.id === request.id && shownPrompt.count === requests.length) return;
  shownPrompt = { id: request.id, count: requests.length };
  const detail = request.detail
    ? h('details', { class: 'prompt-detail' }, h('summary', null, 'Details'), h('pre', null, request.detail)) : null;
  promptTimer = h('p', { class: 'prompt-timer' });
  const answer = (title, behavior, className) => h('button', {
    class: `answer ${className}`,
    'data-behavior': behavior,
    onclick: () => decide(request, behavior),
  }, title);
  const tool = { claudeCode: 'Claude Code', codex: 'Codex' }[request.tool] ?? request.tool;
  replace(panel.promptLayer, h('div', { class: 'prompt', role: 'alertdialog', 'aria-modal': 'true', 'aria-label': `Allow ${request.toolName}?` },
    h('div', { class: 'prompt-head' }, h('span', { class: 'c-ai' }, icon('sparkles')), h('span', null, `${tool} · ${request.project}`),
      requests.length > 1 ? h('span', { class: 'prompt-count' }, `1 of ${requests.length}`) : null),
    h('h2', null, `Allow ${request.toolName}?`),
    h('pre', { class: 'prompt-summary scroll' }, request.summary),
    detail,
    promptTimer,
    h('div', { class: 'answers' }, answer('Deny', 'deny', 'deny'), answer('Ask on Mac', 'askOnMac', 'neutral'),
      answer('Allow', 'allow', 'allow'))));
  panel.promptLayer.hidden = false;
  tickPrompt(Date.now());
}

function tickPrompt(now) {
  if (!shownPrompt || !promptTimer) return;
  const request = (state.sessions?.permissions ?? []).find((item) => item.id === shownPrompt.id);
  if (!request) return;
  const remaining = (request.expiresAt - now) / 1000;
  promptTimer.textContent = remaining > 0
    ? `If you don’t answer within ${fmt.clock(remaining)}, the Mac’s terminal asks instead.`
    : 'The Mac’s terminal is asking now.';
}

function decide(request, behavior) {
  answered.add(request.id);
  send({ decide: { _0: { requestID: request.id, behavior } } });
  renderPrompt();
}

// MARK: Settings

function openSettings() {
  const welcome = state.welcome;
  const machine = welcome?.machine;
  const capabilities = welcome?.capabilities;
  const nameInput = h('input', { class: 'text-input', maxlength: '60', placeholder: deviceModel(), autocomplete: 'off' });
  nameInput.value = saved.get('name') ?? '';
  nameInput.addEventListener('change', () => {
    saved.set('name', nameInput.value.trim() || null);
    sendHello();
  });
  const toggle = (key, label, hint, onChange) => {
    const input = h('input', { type: 'checkbox', class: 'switch' });
    input.checked = saved.get(key, '1') === '1';
    input.addEventListener('change', () => {
      saved.set(key, input.checked ? '1' : '0');
      onChange?.();
    });
    return h('label', { class: 'setting-row' }, h('span', null, h('span', { class: 'setting-label' }, label),
      hint ? h('span', { class: 'setting-hint' }, hint) : null), input);
  };
  const warnings = [];
  if (capabilities && !capabilities.accessibility) {
    warnings.push('Key-combination buttons need Accessibility access for PadDeck on the Mac: System Settings › Privacy & Security › Accessibility.');
  }
  if (capabilities && !capabilities.claudeHooks) {
    warnings.push('Claude Code sessions show up once the hooks are installed on the Mac (“Install Hooks” in PadDeck’s menu).');
  }
  const close = () => {
    panel.sheetLayer.hidden = true;
    panel.sheetLayer.replaceChildren();
  };
  const unpair = h('button', {
    class: 'danger-button',
    onclick: async () => {
      if (!confirm('Unpair this iPad? You need a new code from the Mac to pair it again.')) return;
      try {
        await fetch('/api/unpair', { method: 'POST', headers: { Authorization: `Bearer ${token()}`, 'Content-Type': 'application/json' }, body: '{}' });
      } catch {
        // Forget it here anyway; the Mac keeps the entry until it's removed there.
      }
      forgetPairing();
      showPairing({ notice: 'This iPad is no longer paired.' });
    },
  }, icon('rectangle.portrait.and.arrow.right'), 'Unpair this iPad');

  replace(panel.sheetLayer, h('div', { class: 'sheet', role: 'dialog', 'aria-modal': 'true', 'aria-label': 'Settings' },
    h('div', { class: 'sheet-head' }, h('h2', null, 'Settings'),
      h('button', { class: 'icon-button', 'aria-label': 'Close', onclick: close }, icon('xmark'))),
    h('div', { class: 'sheet-body scroll' },
      h('section', { class: 'group' },
        h('h3', null, 'Mac'),
        h('div', { class: 'info-row' }, h('span', { class: 'info-label' }, 'Name'), h('span', { class: 'info-value' }, welcome?.agentName ?? saved.get('agentName') ?? '—')),
        machine ? h('div', { class: 'info-row' }, h('span', { class: 'info-label' }, 'Model'), h('span', { class: 'info-value' }, `${machine.chip} · ${machine.osVersion}`)) : null,
        h('div', { class: 'info-row' }, h('span', { class: 'info-label' }, 'Status'), h('span', { class: 'info-value' }, state.connection === 'connected' ? 'Connected' : 'Not connected')),
        welcome ? h('div', { class: 'info-row' }, h('span', { class: 'info-label' }, 'Agent'), h('span', { class: 'info-value' }, `PadDeck ${welcome.agentVersion}`)) : null,
        warnings.map((text) => h('p', { class: 'warning' }, icon('exclamationmark.triangle'), text))),
      h('section', { class: 'group' },
        h('h3', null, 'This iPad'),
        h('label', { class: 'field-label' }, 'Name shown on the Mac'), nameInput,
        toggle('awake', 'Keep the screen on', 'While PadDeck is open.', updateWakeLock),
        toggle('approvals', 'Answer permission prompts', 'Claude Code asks here before it runs tools.', () => {
          subscribe();
          shownPrompt = null;
          renderPrompt();
        })),
      isStandalone() ? null : h('section', { class: 'group' }, h('h3', null, 'Home Screen'),
        h('p', { class: 'setting-hint' }, 'Tap Share, then “Add to Home Screen”, to open PadDeck full screen. It stays paired.')),
      h('section', { class: 'group' }, unpair))));
  panel.sheetLayer.hidden = false;
  panel.sheetLayer.onclick = (event) => {
    if (event.target === panel.sheetLayer) close();
  };
}

// MARK: Toasts

function toast(text, kind = 'info') {
  if (!panel || !text) return;
  const item = h('div', { class: `toast ${kind}` }, kind === 'error' ? icon('exclamationmark.triangle') : null, h('span', null, text));
  panel.toasts.append(item);
  while (panel.toasts.children.length > 3) panel.toasts.firstChild.remove();
  setTimeout(() => {
    item.classList.add('leaving');
    setTimeout(() => item.remove(), 400);
  }, kind === 'error' ? 5000 : 3500);
}

// MARK: Screen and lifecycle

let wakeLock = null;

async function updateWakeLock() {
  const wanted = saved.get('awake', '1') === '1' && document.visibilityState === 'visible' && panel;
  if (wanted && !wakeLock && 'wakeLock' in navigator) {
    try {
      wakeLock = await navigator.wakeLock.request('screen');
      wakeLock.addEventListener('release', () => {
        wakeLock = null;
      });
    } catch {
      wakeLock = null;
    }
  } else if (!wanted && wakeLock) {
    wakeLock.release().catch(() => {});
    wakeLock = null;
  }
}

document.addEventListener('visibilitychange', () => {
  updateWakeLock();
  if (document.visibilityState === 'visible' && panel) {
    reconnectDelay = 1000;
    if (socket?.readyState === WebSocket.OPEN) send({ ping: { _0: Date.now() } });
    else connect();
  }
});

document.addEventListener('pointerdown', () => {
  unlockAudio();
  updateWakeLock();
}, { once: true });

async function loadLayout() {
  const response = await fetch('/layout.json', { cache: 'no-cache' });
  if (!response.ok) throw new Error(`layout.json: ${response.status}`);
  const loaded = await response.json();
  if (!Array.isArray(loaded.pages) || !loaded.pages.length) throw new Error('layout.json has no pages');
  return { loaded, tag: response.headers.get('ETag') };
}

async function boot() {
  if ('serviceWorker' in navigator) navigator.serviceWorker.register('/sw.js').catch(() => {});
  const params = new URLSearchParams(location.search);
  const claim = params.get('claim');
  if (location.hash.startsWith('#pair=')) {
    const code = decodeURIComponent(location.hash.slice(6));
    history.replaceState(null, '', location.pathname + location.search);
    await pair(code);
    return;
  }
  if (!token() && claim) {
    const problem = await redeemClaim(claim);
    if (problem) {
      showPairing({ notice: problem });
      return;
    }
  }
  if (!token()) {
    showPairing();
    return;
  }
  // A Home Screen copy keeps its start address; the claim in it was used once and isn't needed anymore.
  if (claim && isStandalone()) history.replaceState(null, '', '/');
  try {
    ({ loaded: layout, tag: layoutTag } = await loadLayout());
  } catch (error) {
    replace(root, h('main', { class: 'pairing' }, h('h1', null, 'PadDeck couldn’t start'), h('p', { class: 'lead' }, String(error.message ?? error)),
      h('button', { class: 'primary-button', onclick: () => location.reload() }, 'Try again')));
    return;
  }
  showPanel();
  connect();
  updateWakeLock();
}

boot();
