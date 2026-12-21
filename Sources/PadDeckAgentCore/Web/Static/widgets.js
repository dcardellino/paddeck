// The panel's widgets. Each returns { el, update?(state), tick?(now) }.
// Text from the Mac (session messages, calendar titles, track names) only ever goes into textContent.

import { icon } from './icons.js';

const SVG = 'http://www.w3.org/2000/svg';
export const HISTORY = 60;

// MARK: DOM helpers

export function h(tag, props = null, ...children) {
  const el = document.createElement(tag);
  if (props) {
    for (const [key, value] of Object.entries(props)) {
      if (value == null || value === false) continue;
      if (key === 'class') el.className = value;
      else if (key === 'text') el.textContent = value;
      else if (key.startsWith('on') && typeof value === 'function') el.addEventListener(key.slice(2), value);
      else el.setAttribute(key, value === true ? '' : String(value));
    }
  }
  append(el, children);
  return el;
}

function append(el, children) {
  for (const child of children.flat(Infinity)) {
    if (child == null || child === false || child === '') continue;
    el.append(child instanceof Node ? child : String(child));
  }
}

export function replace(el, ...children) {
  el.replaceChildren();
  append(el, children);
}

function svg(tag, attributes = {}) {
  const el = document.createElementNS(SVG, tag);
  for (const [key, value] of Object.entries(attributes)) el.setAttribute(key, String(value));
  return el;
}

const clamp01 = (value) => Math.min(1, Math.max(0, Number(value) || 0));
const percentWidth = (value) => `${(clamp01(value) * 100).toFixed(1)}%`;

// MARK: Formatting

const numberFormats = new Map();
function numberFormat(options) {
  const key = JSON.stringify(options);
  if (!numberFormats.has(key)) numberFormats.set(key, new Intl.NumberFormat(undefined, options));
  return numberFormats.get(key);
}
const timeFormat = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' });
const relativeFormat = new Intl.RelativeTimeFormat(undefined, { numeric: 'auto', style: 'short' });

function scaled(value, base, units, digits) {
  let amount = Math.max(0, Number(value) || 0);
  let unit = 0;
  while (amount >= base && unit < units.length - 1) {
    amount /= base;
    unit += 1;
  }
  const fraction = digits ?? (unit > 0 && amount < 10 ? 1 : 0);
  return `${numberFormat({ maximumFractionDigits: fraction, minimumFractionDigits: fraction }).format(amount)} ${units[unit]}`;
}

export const fmt = {
  percent: (value) => numberFormat({ style: 'percent', maximumFractionDigits: 0 }).format(clamp01(value)),
  number: (value, digits = 0) =>
    numberFormat({ maximumFractionDigits: digits, minimumFractionDigits: digits }).format(value),
  /// Storage, as Finder counts it.
  bytes: (value, digits) => scaled(value, 1000, ['B', 'KB', 'MB', 'GB', 'TB', 'PB'], digits),
  /// Memory, as Activity Monitor counts it.
  memory: (value, digits) => scaled(value, 1024, ['B', 'KB', 'MB', 'GB', 'TB'], digits),
  rate: (value) => `${scaled(value, 1000, ['B', 'KB', 'MB', 'GB'])}/s`,
  tokens: (value) => numberFormat({ notation: 'compact', maximumFractionDigits: 1 }).format(value),
  time: (value) => timeFormat.format(value),
  duration(seconds) {
    const total = Math.max(0, Math.floor(seconds));
    const days = Math.floor(total / 86400);
    const hours = Math.floor((total % 86400) / 3600);
    const minutes = Math.floor((total % 3600) / 60);
    if (days) return `${days}d ${hours}h`;
    if (hours) return `${hours}h ${minutes}m`;
    return `${minutes}m`;
  },
  clock(seconds) {
    const total = Math.max(0, Math.round(seconds));
    const minutes = Math.floor(total / 60);
    const rest = String(total % 60).padStart(2, '0');
    if (minutes >= 60) return `${Math.floor(minutes / 60)}:${String(minutes % 60).padStart(2, '0')}:${rest}`;
    return `${minutes}:${rest}`;
  },
  relative(timestamp) {
    const seconds = (timestamp - Date.now()) / 1000;
    if (Math.abs(seconds) < 45) return 'just now';
    if (Math.abs(seconds) < 3600) return relativeFormat.format(Math.round(seconds / 60), 'minute');
    if (Math.abs(seconds) < 86400) return relativeFormat.format(Math.round(seconds / 3600), 'hour');
    return relativeFormat.format(Math.round(seconds / 86400), 'day');
  },
};

const tokenTotal = (usage) => (usage ? usage.input + usage.output + usage.cacheRead + usage.cacheWrite : 0);

// MARK: Shared pieces

export const DECK_COLORS = {
  graphite: '#3A3F4B', blue: '#3B82F6', teal: '#14B8A6', green: '#22C55E', yellow: '#EAB308',
  orange: '#F97316', red: '#EF4444', pink: '#EC4899', purple: '#8B5CF6',
};

const TOPICS = {
  cpu: ['stats'], memory: ['stats'], gpu: ['stats'], network: ['stats'], disks: ['stats'], system: ['stats'],
  nowPlaying: ['media'], volume: ['media'], sessions: ['sessions'], aiUsage: ['sessions'], calendar: ['calendar'],
  mail: ['mail'],
};

/// The agent topics a set of widgets needs.
export function topicsFor(specs) {
  const topics = new Set();
  for (const spec of specs) for (const topic of TOPICS[spec.kind] ?? []) topics.add(topic);
  return topics;
}

function head(title, symbol, colorClass, ...trailing) {
  return h('div', { class: 'w-head' }, h('span', { class: `w-title ${colorClass}` }, icon(symbol), title),
    trailing.length ? h('span', { class: 'w-trailing' }, trailing) : null);
}

function waiting(state) {
  return state.connection === 'connected' ? 'Loading…' : 'Waiting for the Mac…';
}

function loadClass(value) {
  return value < 0.6 ? 'good' : value < 0.85 ? 'warn' : 'bad';
}

/// A filled line chart. `set` takes one array of values per series.
function sparkline(...colorClasses) {
  const el = svg('svg', { viewBox: '0 0 100 40', preserveAspectRatio: 'none', class: 'spark', 'aria-hidden': 'true' });
  el.append(svg('path', { class: 'spark-grid', d: 'M0 3H100M0 21H100M0 39H100' }));
  const series = colorClasses.map((colorClass) => {
    const area = svg('path', { class: `spark-area ${colorClass}` });
    const line = svg('path', { class: `spark-line ${colorClass}` });
    el.append(area, line);
    return { area, line };
  });
  return {
    el,
    set(values, max) {
      values.forEach((points, index) => {
        const recent = points.slice(-HISTORY);
        const step = 100 / (HISTORY - 1);
        const offset = HISTORY - recent.length;
        let d = '';
        recent.forEach((value, i) => {
          const x = (offset + i) * step;
          const y = 39 - Math.min(1, Math.max(0, value / max)) * 36;
          d += `${i ? 'L' : 'M'}${x.toFixed(2)} ${y.toFixed(2)}`;
        });
        series[index].line.setAttribute('d', d);
        series[index].area.setAttribute('d', recent.length > 1 ? `${d}L100 40L${(offset * step).toFixed(2)} 40Z` : '');
      });
    },
  };
}

let audioContext = null;

/// Called from a tap, so Safari lets the timer play its chime later.
export function unlockAudio() {
  try {
    audioContext ??= new (window.AudioContext || window.webkitAudioContext)();
    if (audioContext.state === 'suspended') audioContext.resume();
  } catch {
    audioContext = null;
  }
}

function chime() {
  if (!audioContext) return;
  const start = audioContext.currentTime + 0.05;
  [0, 0.28, 0.56].forEach((offset, index) => {
    const oscillator = audioContext.createOscillator();
    const gain = audioContext.createGain();
    oscillator.type = 'sine';
    oscillator.frequency.value = index === 2 ? 1046.5 : 880;
    gain.gain.setValueAtTime(0.0001, start + offset);
    gain.gain.exponentialRampToValueAtTime(0.3, start + offset + 0.02);
    gain.gain.exponentialRampToValueAtTime(0.0001, start + offset + 0.45);
    oscillator.connect(gain).connect(audioContext.destination);
    oscillator.start(start + offset);
    oscillator.stop(start + offset + 0.5);
  });
}

// MARK: Everyday

function clock() {
  const time = h('span', { class: 'clock-time' });
  const period = h('span', { class: 'clock-period' });
  const date = h('div', { class: 'clock-date' });
  const el = h('div', { class: 'card w-clock' }, h('div', { class: 'clock-row' }, time, period), date);
  const dateFormat = new Intl.DateTimeFormat(undefined, { weekday: 'long', day: 'numeric', month: 'long' });
  let shown = '';
  return {
    el,
    tick(now) {
      const parts = timeFormat.formatToParts(now);
      const text = parts.filter((part) => part.type !== 'dayPeriod').map((part) => part.value).join('').trim();
      if (text === shown) return;
      shown = text;
      time.textContent = text;
      period.textContent = parts.find((part) => part.type === 'dayPeriod')?.value ?? '';
      date.textContent = dateFormat.format(now);
    },
  };
}

function timer(spec, ctx) {
  const initial = Math.min(180, Math.max(1, Math.round(Number(spec.timerMinutes) || 25))) * 60;
  const model = { duration: initial, remaining: initial, endsAt: null, done: false, doneAt: 0 };
  const display = h('div', { class: 'timer-time' });
  const toggle = h('button', { class: 'round-button primary' });
  const reset = h('button', { class: 'round-button', 'aria-label': 'Reset' }, icon('arrow.clockwise'));
  const minus = h('button', { class: 'round-button', 'aria-label': 'One minute less' }, icon('minus'));
  const plus = h('button', { class: 'round-button', 'aria-label': 'One minute more' }, icon('plus'));
  const el = h('div', { class: 'card w-timer' }, head('Timer', 'timer', 'c-timer'),
    h('div', { class: 'timer-body' }, display, h('div', { class: 'timer-controls' }, minus, plus, reset, toggle)));
  let shownRunning = null;

  const left = (now) => (model.endsAt ? Math.max(0, (model.endsAt - now) / 1000) : model.remaining);
  function render(now = Date.now()) {
    display.textContent = fmt.clock(Math.ceil(left(now)));
    const running = model.endsAt !== null;
    if (running !== shownRunning) {
      shownRunning = running;
      replace(toggle, icon(running ? 'pause.fill' : 'play.fill'));
      toggle.setAttribute('aria-label', running ? 'Pause' : 'Start');
      minus.disabled = running;
      plus.disabled = running;
    }
    el.classList.toggle('running', running);
    el.classList.toggle('done', model.done);
  }
  function adjust(delta) {
    model.duration = Math.min(180 * 60, Math.max(60, model.duration + delta));
    model.remaining = model.duration;
    model.done = false;
    render();
  }
  toggle.addEventListener('click', () => {
    unlockAudio();
    if (model.done) {
      model.done = false;
      model.remaining = model.duration;
    }
    if (model.endsAt) {
      model.remaining = left(Date.now());
      model.endsAt = null;
    } else {
      if (model.remaining <= 0) model.remaining = model.duration;
      model.endsAt = Date.now() + model.remaining * 1000;
    }
    render();
  });
  reset.addEventListener('click', () => {
    model.endsAt = null;
    model.done = false;
    model.remaining = model.duration;
    render();
  });
  minus.addEventListener('click', () => adjust(-60));
  plus.addEventListener('click', () => adjust(60));
  render();
  return {
    el,
    // Running, paused, or done a moment ago: a reload (when PadDeck was updated) waits, it would lose that.
    busy: () => model.endsAt !== null
      || (model.done ? Date.now() - model.doneAt < 10 * 60 * 1000 : model.remaining < model.duration),
    tick(now) {
      if (model.endsAt && left(now) <= 0) {
        model.endsAt = null;
        model.remaining = 0;
        model.done = true;
        model.doneAt = now;
        chime();
        ctx.toast('The timer is done.');
      }
      render(now);
    },
  };
}

function calendar(spec, ctx) {
  const body = h('div', { class: 'cal-body' });
  const el = h('div', { class: 'card w-calendar' }, head('Calendar', 'calendar', 'c-calendar'), body);
  let last = null;
  let renderedAt = 0;
  // The calendars chosen in the Mac's screen editor ('mac:…' and 'google:…'), or all of them without a list: all of
  // the Mac's, and the Google calendars ticked in Google Calendar. (The Mac reads others when a widget chooses them.)
  const chosen = Array.isArray(spec.calendars) ? new Set(spec.calendars) : null;
  const showsMac = !chosen || [...chosen].some((id) => String(id).startsWith('mac:'));
  const showsGoogle = !chosen || [...chosen].some((id) => String(id).startsWith('google:'));
  const shows = (event) => (chosen ? [event.calendarID, ...(event.alsoIn ?? [])].some((id) => chosen.has(id))
    : !event.onlyIfChosen);

  function row(event, now) {
    const color = /^#[0-9a-f]{6}$/i.test(event.color ?? '') ? event.color : null;
    const bar = h('span', { class: 'cal-bar' });
    if (color) bar.style.background = color;
    const live = !event.isAllDay && event.start <= now && event.end > now;
    const when = event.isAllDay ? 'All day' : live ? `Now – ${fmt.time(event.end)}`
      : `${fmt.time(event.start)} – ${fmt.time(event.end)}`;
    return h('div', { class: `cal-event${live ? ' live' : ''}` }, bar,
      h('div', { class: 'cal-text' },
        h('div', { class: 'cal-title' }, event.title || 'Untitled event'),
        h('div', { class: 'cal-meta' }, when, event.location ? ` · ${event.location}` : '')));
  }

  function render(state, now = Date.now()) {
    renderedAt = now;
    const snapshot = state.calendar;
    if (!snapshot) {
      replace(body, h('div', { class: 'empty' }, waiting(state)));
      return;
    }
    if (chosen && !chosen.size) {
      replace(body, h('div', { class: 'empty' }, 'No calendars are chosen for this widget. Choose some on the Mac, in '
        + 'PadDeck’s screen editor.'));
      return;
    }
    if (!showsMac && !showsGoogle) {
      replace(body, h('div', { class: 'empty' }, 'The calendars chosen for this widget aren’t on the Mac or in Google.'));
      return;
    }
    // A source this widget doesn't show counts as not there.
    const google = showsGoogle ? (snapshot.google ?? 'notConnected') : 'notConnected';
    if (!showsMac && google === 'notConnected') {
      replace(body, h('div', { class: 'empty' }, 'Google isn’t connected. Connect it on the Mac, in PadDeck’s menu.'));
      return;
    }
    if (google !== 'notConnected' && (!showsMac || snapshot.access !== 'granted')) {
      // Google's calendars, without the Mac's.
      if (google === 'ok' && !snapshot.googleUpdated) {
        replace(body, h('div', { class: 'empty' }, 'Reading Google Calendar…'));
        return;
      }
      if (google !== 'ok' && !snapshot.events.some(shows)) {
        replace(body, h('div', { class: 'empty' }, h('p', null, googleTrouble(google, 'Google Calendar')),
          snapshot.googleProblem ? h('p', { class: 'small' }, snapshot.googleProblem) : null));
        return;
      }
      renderEvents(snapshot, now, google);
      return;
    }
    if (snapshot.access === 'notDetermined') {
      replace(body, h('div', { class: 'empty' }, h('p', null, 'Show the events from your Mac’s calendars here.'),
        h('button', {
          class: 'pill-button',
          onclick: () => {
            ctx.requestCalendarAccess();
            ctx.toast('Look at your Mac: macOS asks whether PadDeck may see your calendars.');
          },
        }, 'Show calendar')));
      return;
    }
    if (snapshot.access === 'denied') {
      replace(body, h('div', { class: 'empty' },
        'PadDeck may not see the Mac’s calendars. Allow it on the Mac in System Settings › Privacy & Security › Calendars.'));
      return;
    }
    if (snapshot.access !== 'granted') {
      replace(body, h('div', { class: 'empty' }, 'The Mac’s calendars aren’t available.'));
      return;
    }
    renderEvents(snapshot, now, google);
  }

  function renderEvents(snapshot, now, google) {
    const events = snapshot.events.filter((event) => event.end > now && shows(event))
      .sort((a, b) => (b.isAllDay - a.isAllDay) || (a.start - b.start));
    // Google's calendars connected but not read this time: say so under what's shown.
    const note = google !== 'notConnected' && google !== 'ok'
      ? h('div', { class: 'cal-note' }, googleTrouble(google, 'Google Calendar')) : null;
    // Connected to Google without the Mac's calendars: offer them too, unless this widget shows only Google's.
    const addMac = showsMac && google !== 'notConnected' && snapshot.access === 'notDetermined'
      ? h('button', {
        class: 'link-button cal-add',
        onclick: () => {
          ctx.requestCalendarAccess();
          ctx.toast('Look at your Mac: macOS asks whether PadDeck may see your calendars.');
        },
      }, 'Also show this Mac’s calendars') : null;
    if (!events.length) {
      replace(body, h('div', { class: 'empty' }, 'Nothing else today or tomorrow.'), note, addMac);
      return;
    }
    const tomorrow = new Date(now);
    tomorrow.setHours(24, 0, 0, 0);
    const today = events.filter((event) => event.start < tomorrow.getTime());
    const later = events.filter((event) => event.start >= tomorrow.getTime());
    replace(body,
      today.length ? h('div', { class: 'cal-group' }, h('div', { class: 'cal-day' }, 'Today'), today.map((e) => row(e, now))) : null,
      later.length ? h('div', { class: 'cal-group' }, h('div', { class: 'cal-day' }, 'Tomorrow'), later.map((e) => row(e, now))) : null,
      note, addMac);
  }

  return {
    el,
    update(state) {
      last = state;
      render(state);
    },
    tick(now) {
      if (last && now - renderedAt > 30000) render(last, now);
    },
  };
}

/// Why a Google service ('Gmail' or 'Google Calendar') shows nothing new, in a few words.
function googleTrouble(state, service) {
  switch (state) {
    case 'signInAgain': return 'Sign in to Google again on the Mac, in PadDeck’s menu.';
    case 'notAllowed': return `PadDeck isn’t allowed to read ${service === 'Gmail' ? 'Gmail' : 'your calendars'}. `
      + 'Connect Google again on the Mac.';
    case 'unavailable': return `${service} couldn’t be read just now.`;
    default: return 'Not connected.';
  }
}

// Gmail's inbox, read on the Mac: the unread count and the newest unread conversations. A tap opens one in Gmail on
// the Mac.
function mail(spec, ctx) {
  const count = h('span', { class: 'mail-count' });
  const body = h('div', { class: 'mail-body' });
  const el = h('div', { class: 'card w-mail' }, head('Mail', 'envelope', 'c-mail', count), body);
  let last = null;
  let renderedAt = 0;

  // As many conversations as fit the tile, none cut in half.
  function fit() {
    const list = body.querySelector('.mail-list');
    if (!list) return;
    const rows = [...list.children];
    for (const row of rows) row.hidden = false;
    const bottom = list.getBoundingClientRect().bottom + 1;
    const first = rows.findIndex((row) => row.getBoundingClientRect().bottom > bottom);
    // The first row stays, even when it doesn't fit whole.
    if (first > 0) for (const row of rows.slice(first)) row.hidden = true;
  }
  if (typeof ResizeObserver === 'function') new ResizeObserver(fit).observe(body);

  function note(text, detail) {
    replace(body, h('div', { class: 'empty' }, h('p', null, text), detail ? h('p', { class: 'small' }, detail) : null));
  }

  function row(message, now) {
    return h('button', {
      class: 'mail-row',
      type: 'button',
      onclick: async () => {
        const result = await ctx.perform({ openURL: { url: message.url } });
        if (result.ok) ctx.toast('Opened in Gmail on your Mac.');
        else ctx.toast(result.message || 'The Mac couldn’t open it.', 'error');
      },
    },
    h('span', { class: 'mail-from' }, message.from),
    h('span', { class: 'mail-time' }, moment(message.date, now)),
    h('span', { class: 'mail-subject' }, message.subject));
  }

  function render(state, now = Date.now()) {
    renderedAt = now;
    const snapshot = state.mail;
    count.textContent = '';
    if (!snapshot) return note(waiting(state));
    if (snapshot.state === 'notConnected') {
      return note('Connect Gmail on the Mac: PadDeck’s menu › Google › Connect…');
    }
    if (snapshot.state === 'signInAgain' || snapshot.state === 'notAllowed') {
      return note(googleTrouble(snapshot.state, 'Gmail'), snapshot.problem);
    }
    if (snapshot.unread == null) {
      return snapshot.state === 'unavailable' ? note(googleTrouble('unavailable', 'Gmail'), snapshot.problem)
        : note('Reading Gmail…');
    }
    if (snapshot.unread > 0) count.textContent = snapshot.unread > 999 ? '999+' : String(snapshot.unread);
    // Old mail, and why it's old.
    const foot = snapshot.state === 'unavailable'
      ? h('div', { class: 'mail-foot', title: snapshot.problem ?? '' },
        `Gmail couldn’t be read just now · last read ${fmt.relative(snapshot.updated)}`) : null;
    if (!snapshot.messages.length) {
      replace(body, h('div', { class: 'empty mail-zero' }, icon('checkmark'), 'No unread mail'), foot);
      return;
    }
    replace(body, h('div', { class: 'mail-list' }, snapshot.messages.map((message) => row(message, now))), foot);
    fit();
  }

  return {
    el,
    update(state) {
      last = state;
      render(state);
    },
    tick(now) {
      // Times like "14:32" become "Mon 14:32" after midnight.
      if (last && now - renderedAt > 60000) render(last, now);
    },
  };
}

// The weather comes straight from Open-Meteo: the iPad's location never goes through the Mac.
const weather = (() => {
  const listeners = new Set();
  const model = { data: null, error: null, loading: false, fetchedAt: 0 };
  const notify = () => listeners.forEach((listener) => listener());

  function place() {
    try {
      const saved = JSON.parse(localStorage.getItem('paddeck.weatherPlace') || 'null');
      return saved && Number.isFinite(saved.lat) && Number.isFinite(saved.lon) ? saved : null;
    } catch {
      return null;
    }
  }
  function fahrenheit() {
    const region = (navigator.language || '').split('-')[1]?.toUpperCase();
    return ['US', 'LR', 'MM', 'BS', 'BZ', 'KY', 'PW', 'FM', 'MH'].includes(region);
  }
  async function refresh(force = false) {
    const where = place();
    if (!where || model.loading) return;
    if (!force && model.data && Date.now() - model.fetchedAt < 15 * 60 * 1000) return;
    model.loading = true;
    notify();
    try {
      const url = new URL('https://api.open-meteo.com/v1/forecast');
      url.search = new URLSearchParams({
        latitude: where.lat.toFixed(2),
        longitude: where.lon.toFixed(2),
        current: 'temperature_2m,apparent_temperature,weather_code,is_day',
        daily: 'weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max',
        timezone: 'auto',
        forecast_days: '4',
        temperature_unit: fahrenheit() ? 'fahrenheit' : 'celsius',
      }).toString();
      const response = await fetch(url, { cache: 'no-store', referrerPolicy: 'no-referrer', credentials: 'omit' });
      if (!response.ok) throw new Error(String(response.status));
      model.data = await response.json();
      model.error = null;
      model.fetchedAt = Date.now();
    } catch {
      model.error = 'The weather service isn’t reachable right now.';
    }
    model.loading = false;
    notify();
  }
  function locate() {
    if (!navigator.geolocation) {
      model.error = 'This browser can’t share its location.';
      notify();
      return;
    }
    model.loading = true;
    model.error = null;
    notify();
    navigator.geolocation.getCurrentPosition((position) => {
      // About a kilometre: enough for the weather.
      const saved = {
        lat: Math.round(position.coords.latitude * 100) / 100,
        lon: Math.round(position.coords.longitude * 100) / 100,
      };
      localStorage.setItem('paddeck.weatherPlace', JSON.stringify(saved));
      model.loading = false;
      refresh(true);
    }, (error) => {
      model.loading = false;
      model.error = error.code === error.PERMISSION_DENIED
        ? 'Location access is off. Allow it for Safari in Settings › Privacy & Security › Location Services, then try again.'
        : 'The iPad couldn’t find its location.';
      notify();
    }, { maximumAge: 6 * 3600 * 1000, timeout: 20000 });
  }
  return { model, listeners, place, refresh, locate };
})();

function weatherInfo(code, isDay = true) {
  if (code === 0) return [isDay ? 'sun.max.fill' : 'moon.stars.fill', 'Clear'];
  if (code === 1) return [isDay ? 'sun.max.fill' : 'moon.stars.fill', 'Mostly clear'];
  if (code === 2) return [isDay ? 'cloud.sun.fill' : 'cloud.moon.fill', 'Partly cloudy'];
  if (code === 3) return ['cloud.fill', 'Cloudy'];
  if (code === 45 || code === 48) return ['cloud.fog.fill', 'Fog'];
  if (code >= 51 && code <= 57) return ['cloud.rain.fill', 'Drizzle'];
  if (code === 65 || code === 82) return ['cloud.heavyrain.fill', 'Heavy rain'];
  if (code === 66 || code === 67) return ['cloud.rain.fill', 'Freezing rain'];
  if (code >= 61 && code <= 63) return ['cloud.rain.fill', 'Rain'];
  if (code === 80 || code === 81) return ['cloud.rain.fill', 'Showers'];
  if ((code >= 71 && code <= 77) || code === 85 || code === 86) return ['cloud.snow.fill', 'Snow'];
  if (code >= 95) return ['cloud.bolt.fill', 'Thunderstorm'];
  return ['cloud.fill', 'Weather'];
}

function weatherWidget() {
  const body = h('div', { class: 'weather-body' });
  const el = h('div', { class: 'card w-weather' }, body);
  const dayFormat = new Intl.DateTimeFormat(undefined, { weekday: 'short' });
  const degrees = (value) => `${Math.round(value)}°`;

  function render() {
    const { data, error, loading } = weather.model;
    if (!weather.place()) {
      replace(body, h('div', { class: 'empty' }, h('p', null, 'The weather where this iPad is.'),
        h('button', { class: 'pill-button', onclick: () => weather.locate() }, loading ? 'Locating…' : 'Show weather'),
        error ? h('p', { class: 'small' }, error) : null));
      return;
    }
    if (!data) {
      replace(body, h('div', { class: 'empty' }, loading ? 'Loading the weather…' : error ?? 'Loading the weather…',
        error && !loading ? h('button', { class: 'pill-button', onclick: () => weather.refresh(true) }, 'Try again') : null));
      return;
    }
    const current = data.current ?? {};
    const daily = data.daily ?? {};
    const [symbol, condition] = weatherInfo(current.weather_code, current.is_day !== 0);
    const forecast = (daily.time ?? []).slice(1, 4).map((day, i) => {
      const [daySymbol] = weatherInfo(daily.weather_code?.[i + 1]);
      return h('div', { class: 'forecast-day' },
        h('span', { class: 'forecast-name' }, dayFormat.format(new Date(`${day}T12:00:00`))), icon(daySymbol),
        h('span', { class: 'forecast-temps' }, `${degrees(daily.temperature_2m_max?.[i + 1])} ${degrees(daily.temperature_2m_min?.[i + 1])}`));
    });
    replace(body,
      h('div', { class: 'weather-now' },
        h('span', { class: 'weather-icon' }, icon(symbol)),
        h('div', null,
          h('div', { class: 'weather-temp' }, degrees(current.temperature_2m)),
          h('div', { class: 'weather-condition' }, condition))),
      h('div', { class: 'weather-range' },
        `H ${degrees(daily.temperature_2m_max?.[0])} · L ${degrees(daily.temperature_2m_min?.[0])}`,
        Number.isFinite(daily.precipitation_probability_max?.[0]) && daily.precipitation_probability_max[0] >= 20
          ? ` · ${daily.precipitation_probability_max[0]}% rain` : ''),
      forecast.length ? h('div', { class: 'forecast' }, forecast) : null);
  }

  weather.listeners.add(render);
  render();
  weather.refresh();
  return {
    el,
    tick(now) {
      if (now % 60000 < 1000) weather.refresh();
    },
  };
}

// MARK: System

function cpu() {
  const value = h('div', { class: 'big-number' }, '—');
  const detail = h('div', { class: 'w-sub' });
  const chart = sparkline('c-cpu');
  const cores = h('div', { class: 'cores' });
  const el = h('div', { class: 'card w-cpu' }, head('CPU', 'cpu', 'c-cpu', detail), value, chart.el, cores);
  let bars = [];
  return {
    el,
    update(state) {
      const stats = state.stats?.cpu;
      if (!stats) return;
      value.textContent = fmt.percent(stats.usage);
      detail.textContent = `User ${fmt.percent(stats.user)} · Sys ${fmt.percent(stats.system)}`;
      chart.set([state.history.cpu], 1);
      if (bars.length !== stats.cores.length) {
        bars = stats.cores.map(() => h('span', { class: 'core' }, h('i')));
        replace(cores, bars);
      }
      stats.cores.forEach((usage, index) => {
        const bar = bars[index].firstChild;
        bar.style.height = percentWidth(usage);
        bar.className = loadClass(usage);
      });
    },
  };
}

function memory() {
  const value = h('div', { class: 'big-number' }, '—');
  const total = h('span', { class: 'w-sub' });
  const app = h('i', { class: 'seg-app' });
  const wired = h('i', { class: 'seg-wired' });
  const compressed = h('i', { class: 'seg-compressed' });
  const pressure = h('span', { class: 'badge' });
  const legend = h('div', { class: 'legend' });
  const el = h('div', { class: 'card w-memory' }, head('Memory', 'memorychip', 'c-memory', pressure),
    h('div', { class: 'value-row' }, value, total), h('div', { class: 'stack-bar' }, app, wired, compressed), legend);
  return {
    el,
    update(state) {
      const stats = state.stats?.memory;
      if (!stats) return;
      const all = stats.total || 1;
      value.textContent = fmt.memory(stats.used);
      total.textContent = `of ${fmt.memory(stats.total, 0)}`;
      app.style.width = percentWidth(stats.app / all);
      wired.style.width = percentWidth(stats.wired / all);
      compressed.style.width = percentWidth(stats.compressed / all);
      pressure.textContent = { normal: 'Normal', warning: 'Pressure', critical: 'Critical' }[stats.pressure] ?? '';
      pressure.className = `badge ${stats.pressure === 'normal' ? 'good' : stats.pressure === 'warning' ? 'warn' : 'bad'}`;
      replace(legend,
        h('span', null, h('i', { class: 'dot seg-app' }), `App ${fmt.memory(stats.app)}`),
        h('span', null, h('i', { class: 'dot seg-wired' }), `Wired ${fmt.memory(stats.wired)}`),
        h('span', null, h('i', { class: 'dot seg-compressed' }), `Compressed ${fmt.memory(stats.compressed)}`),
        stats.swapUsed > 0 ? h('span', null, `Swap ${fmt.memory(stats.swapUsed)}`) : null);
    },
  };
}

function gpu() {
  const value = h('div', { class: 'big-number' }, '—');
  const name = h('span', { class: 'w-sub' });
  const chart = sparkline('c-gpu');
  const el = h('div', { class: 'card w-gpu' }, head('GPU', 'gpu', 'c-gpu'), value, name, chart.el);
  return {
    el,
    update(state) {
      if (!state.stats) return;
      const stats = state.stats.gpu;
      value.textContent = stats ? fmt.percent(stats.usage) : '—';
      name.textContent = stats ? stats.name : 'No GPU data from this Mac.';
      chart.set([state.history.gpu], 1);
    },
  };
}

function network() {
  const down = h('span', { class: 'rate' }, '—');
  const up = h('span', { class: 'rate' }, '—');
  const name = h('span', { class: 'w-sub' });
  const totals = h('div', { class: 'w-foot' });
  const chart = sparkline('c-download', 'c-upload');
  const el = h('div', { class: 'card w-network' }, head('Network', 'network', 'c-download', name),
    h('div', { class: 'rates' },
      h('div', { class: 'rate-row c-download' }, icon('arrow.down'), down),
      h('div', { class: 'rate-row c-upload' }, icon('arrow.up'), up)),
    chart.el, totals);
  return {
    el,
    update(state) {
      const stats = state.stats?.network;
      if (!stats) return;
      down.textContent = fmt.rate(stats.receivedPerSecond);
      up.textContent = fmt.rate(stats.sentPerSecond);
      name.textContent = stats.interface ?? '';
      totals.textContent = `${fmt.bytes(stats.totalReceived)} down · ${fmt.bytes(stats.totalSent)} up`;
      const max = Math.max(64 * 1024, ...state.history.rx, ...state.history.tx);
      chart.set([state.history.rx, state.history.tx], max);
    },
  };
}

function disks() {
  const list = h('div', { class: 'disk-list' });
  const el = h('div', { class: 'card w-disks' }, head('Disks', 'internaldrive', 'c-disk'), list);
  let shownIDs = '';
  let rows = [];
  return {
    el,
    update(state) {
      const all = state.stats?.disks;
      if (!all) return;
      const sorted = [...all].sort((a, b) => (b.isInternal - a.isInternal) || a.name.localeCompare(b.name));
      const ids = sorted.map((disk) => disk.mountPoint).join('\n');
      if (ids !== shownIDs) {
        shownIDs = ids;
        rows = sorted.map(() => {
          const name = h('span', { class: 'disk-name' });
          const free = h('span', { class: 'disk-free' });
          const fill = h('i');
          return { el: h('div', { class: 'disk' }, h('div', { class: 'disk-top' }, name, free), h('div', { class: 'bar' }, fill)), name, free, fill };
        });
        replace(list, rows.length ? rows.map((row) => row.el) : h('div', { class: 'empty' }, 'No disks.'));
      }
      sorted.forEach((disk, index) => {
        const usage = disk.total ? (disk.total - Math.min(disk.available, disk.total)) / disk.total : 0;
        rows[index].name.textContent = disk.name;
        rows[index].free.textContent = `${fmt.bytes(disk.available)} free of ${fmt.bytes(disk.total, 0)}`;
        rows[index].fill.style.width = percentWidth(usage);
        rows[index].fill.className = usage > 0.9 ? 'bad' : usage > 0.8 ? 'warn' : '';
      });
    },
  };
}

function systemInfo() {
  const rows = h('div', { class: 'info-rows' });
  const el = h('div', { class: 'card w-system' }, head('This Mac', 'desktopcomputer', 'c-system'), rows);
  const thermal = { nominal: 'Normal', fair: 'Warm', serious: 'Hot', critical: 'Critical' };
  return {
    el,
    update(state) {
      const machine = state.welcome?.machine;
      const stats = state.stats;
      const line = (label, value, className) => (value ? h('div', { class: 'info-row' },
        h('span', { class: 'info-label' }, label), h('span', { class: `info-value ${className ?? ''}` }, value)) : null);
      const battery = stats?.battery;
      replace(rows,
        line('Chip', machine && `${machine.chip} · ${machine.cores} cores`),
        line('Memory', machine && fmt.memory(machine.memory, 0)),
        line('System', machine?.osVersion),
        line('Uptime', stats && fmt.duration(stats.uptime)),
        line('Load', stats?.loadAverage?.length ? stats.loadAverage.map((value) => fmt.number(value, 2)).join('  ') : null),
        line('Thermal', stats && thermal[stats.thermal], stats && stats.thermal !== 'nominal' ? 'warn' : ''),
        line('Battery', battery && `${fmt.percent(battery.level)}${battery.isCharging ? ', charging' : battery.isPluggedIn ? ', plugged in' : ''}`));
    },
  };
}

// MARK: Media

function nowPlaying(spec, ctx) {
  const image = h('img', { alt: '', draggable: 'false' });
  const art = h('div', { class: 'np-art' }, icon('music.note', 'icon np-placeholder'), image);
  const title = h('div', { class: 'np-title' });
  const artist = h('div', { class: 'np-artist' });
  const player = h('div', { class: 'np-player' });
  const fill = h('i');
  const elapsed = h('span');
  const remaining = h('span');
  const playButton = h('button', { class: 'media-button play', 'aria-label': 'Play or pause' }, icon('play.fill'));
  const media = (command) => ctx.perform({ media: { command } });
  const controls = h('div', { class: 'np-controls' },
    h('button', { class: 'media-button', 'aria-label': 'Previous track', onclick: () => media('previous') }, icon('backward.fill')),
    playButton,
    h('button', { class: 'media-button', 'aria-label': 'Next track', onclick: () => media('next') }, icon('forward.fill')));
  const el = h('div', { class: 'card w-now-playing' }, art,
    h('div', { class: 'np-info' }, player, title, artist,
      h('div', { class: 'np-progress' }, h('div', { class: 'bar' }, fill), h('div', { class: 'np-times' }, elapsed, remaining)),
      controls));
  let track = null;
  let receivedAt = 0;
  let playing = false;

  function setPlaying(value) {
    playing = value;
    replace(playButton, icon(value ? 'pause.fill' : 'play.fill'));
  }
  playButton.addEventListener('click', () => {
    setPlaying(!playing);
    media('playPause');
  });

  function progress(now) {
    if (!track || !track.duration) {
      fill.style.width = '0%';
      elapsed.textContent = '';
      remaining.textContent = '';
      return;
    }
    const position = Math.min(track.duration,
      (track.elapsed ?? 0) + (track.isPlaying ? Math.max(0, now - receivedAt) / 1000 : 0));
    fill.style.width = percentWidth(position / track.duration);
    elapsed.textContent = fmt.clock(position);
    remaining.textContent = `-${fmt.clock(track.duration - position)}`;
  }

  return {
    el,
    update(state) {
      track = state.nowPlaying;
      receivedAt = state.nowPlayingAt;
      el.classList.toggle('idle', !track);
      if (!track) {
        title.textContent = 'Nothing playing';
        artist.textContent = state.connection === 'connected' ? 'Start something in Music or Spotify.' : '';
        player.textContent = '';
        image.removeAttribute('src');
        art.classList.remove('has-art');
        setPlaying(false);
        progress(Date.now());
        return;
      }
      title.textContent = track.title;
      artist.textContent = [track.artist, track.album].filter(Boolean).join(' — ');
      player.textContent = track.player;
      if (state.artworkURL) {
        if (image.getAttribute('src') !== state.artworkURL) image.src = state.artworkURL;
        art.classList.add('has-art');
      } else {
        image.removeAttribute('src');
        art.classList.remove('has-art');
      }
      setPlaying(track.isPlaying);
      progress(Date.now());
    },
    tick(now) {
      if (track?.isPlaying) progress(now);
    },
  };
}

function volume(spec, ctx) {
  const speaker = h('button', { class: 'icon-button', 'aria-label': 'Mute' });
  const slider = h('input', { type: 'range', min: '0', max: '100', step: '1', class: 'slider', 'aria-label': 'Volume' });
  const level = h('span', { class: 'volume-level' });
  const mic = h('button', { class: 'icon-button', 'aria-label': 'Microphone' });
  const device = h('div', { class: 'w-sub volume-device' });
  const el = h('div', { class: 'card w-volume no-swipe' },
    h('div', { class: 'volume-row' }, speaker, slider, level, mic), device);
  let holdUntil = 0;
  let lastSent = 0;
  let pending = null;

  function showLevel(value) {
    slider.value = String(value);
    slider.style.setProperty('--value', `${value}%`);
    level.textContent = `${value}%`;
  }
  function sendLevel() {
    pending = null;
    lastSent = Date.now();
    ctx.perform({ volume: { command: { set: { level: Number(slider.value) / 100 } } } });
  }
  slider.addEventListener('input', () => {
    holdUntil = Date.now() + 1500;
    showLevel(Number(slider.value));
    if (Date.now() - lastSent > 120) sendLevel();
    else if (!pending) pending = setTimeout(sendLevel, 120);
  });
  slider.addEventListener('change', () => {
    holdUntil = Date.now() + 1500;
    clearTimeout(pending);
    sendLevel();
  });
  speaker.addEventListener('click', () => ctx.perform({ volume: { command: { toggleMute: {} } } }));
  mic.addEventListener('click', () => ctx.perform({ toggleMicMute: {} }));

  return {
    el,
    update(state) {
      const audio = state.audio;
      el.classList.toggle('unavailable', !audio);
      if (!audio) {
        replace(speaker, icon('speaker.fill'));
        replace(mic, icon('mic.fill'));
        slider.disabled = true;
        device.textContent = waiting(state);
        return;
      }
      const value = Math.round(clamp01(audio.outputVolume ?? 0) * 100);
      if (Date.now() > holdUntil) showLevel(value);
      slider.disabled = audio.outputVolume == null;
      const symbol = audio.outputMuted ? 'speaker.slash.fill'
        : value < 34 ? 'speaker.wave.1.fill' : value < 67 ? 'speaker.wave.2.fill' : 'speaker.wave.3.fill';
      replace(speaker, icon(symbol));
      speaker.classList.toggle('muted', audio.outputMuted);
      mic.hidden = audio.inputMuted == null;
      replace(mic, icon(audio.inputMuted ? 'mic.slash.fill' : 'mic.fill'));
      mic.classList.toggle('muted', audio.inputMuted === true);
      device.textContent = audio.outputVolume == null && audio.outputDevice
        ? `${audio.outputDevice} has no volume control` : audio.outputDevice ?? '';
    },
  };
}

// MARK: Deck

function deckButton(spec, ctx) {
  const config = spec.button ?? {};
  const el = h('button', { class: 'deck-button', 'aria-label': config.title ?? 'Button' },
    h('span', { class: 'deck-icon' }, icon(config.icon ?? 'square.fill')),
    h('span', { class: 'deck-title' }, config.title ?? ''));
  el.style.setProperty('--tint', DECK_COLORS[config.color] ?? DECK_COLORS.graphite);
  let resetTimer = null;
  el.addEventListener('click', async () => {
    if (!config.action) return;
    clearTimeout(resetTimer);
    el.classList.remove('ok', 'failed');
    el.classList.add('busy');
    const result = await ctx.perform(config.action);
    el.classList.remove('busy');
    el.classList.add(result.ok ? 'ok' : 'failed');
    resetTimer = setTimeout(() => el.classList.remove('ok', 'failed'), 900);
    if (!result.ok) ctx.toast(result.message || `“${config.title}” didn’t work.`, 'error');
  });
  return { el };
}

// MARK: AI

const SESSION_STATES = {
  needsPermission: { label: 'Needs you', className: 'attention', order: 0 },
  working: { label: 'Working', className: 'working', order: 1 },
  waitingForInput: { label: 'Your turn', className: 'waiting', order: 2 },
  idle: { label: 'Idle', className: 'idle', order: 3 },
  ended: { label: 'Ended', className: 'ended', order: 4 },
};
const TOOL_NAMES = { claudeCode: 'Claude Code', codex: 'Codex' };

function sessions() {
  const usage = h('span', { class: 'w-sub' });
  const list = h('div', { class: 'session-list scroll' });
  const el = h('div', { class: 'card w-sessions' }, head('AI sessions', 'sparkles', 'c-ai', usage), list);
  let last = null;
  let renderedAt = 0;

  function row(session) {
    const status = SESSION_STATES[session.state] ?? SESSION_STATES.idle;
    const activity = session.state === 'working' && session.currentTool ? `Running ${session.currentTool}`
      : session.lastMessage || session.lastPrompt || '';
    const meta = [TOOL_NAMES[session.tool] ?? session.tool, session.model,
      session.tokens ? `${fmt.tokens(tokenTotal(session.tokens))} tokens` : null, fmt.relative(session.updatedAt)];
    return h('div', { class: `session ${status.className}` },
      h('span', { class: 'status-dot' }),
      h('div', { class: 'session-text' },
        h('div', { class: 'session-top' },
          h('span', { class: 'session-project' }, session.project || session.cwd),
          h('span', { class: 'session-state' }, status.label)),
        activity ? h('div', { class: 'session-activity' }, activity) : null,
        h('div', { class: 'session-meta' }, meta.filter(Boolean).join(' · '))));
  }

  function render(state) {
    renderedAt = Date.now();
    const snapshot = state.sessions;
    if (!snapshot) {
      usage.textContent = '';
      replace(list, h('div', { class: 'empty' }, waiting(state)));
      return;
    }
    usage.textContent = snapshot.usageToday ? `${fmt.tokens(tokenTotal(snapshot.usageToday))} tokens today` : '';
    const open = snapshot.sessions.filter((session) => session.state !== 'ended')
      .sort((a, b) => ((SESSION_STATES[a.state]?.order ?? 9) - (SESSION_STATES[b.state]?.order ?? 9)) || (b.updatedAt - a.updatedAt));
    if (open.length) {
      replace(list, open.map(row));
    } else if (!snapshot.hooksInstalled) {
      replace(list, h('div', { class: 'empty' },
        h('p', null, 'Connect Claude Code on the Mac: choose “Install Hooks” in PadDeck’s menu, or run'),
        h('code', null, 'paddeck-agent hooks install')));
    } else {
      replace(list, h('div', { class: 'empty' }, 'No coding sessions right now. Start Claude Code in a terminal and it shows up here.'));
    }
  }

  return {
    el,
    update(state) {
      last = state;
      render(state);
    },
    tick(now) {
      if (last?.sessions && now - renderedAt > 30000) render(last);
    },
  };
}

// How much of their plans the coding agents have used, as each last reported it: the numbers Claude Code's
// /usage and Codex's /status show.

const PLAN_NAMES = {
  free: 'Free', go: 'Go', plus: 'Plus', pro: 'Pro', prolite: 'Pro Lite', promax: 'Pro Max', max: 'Max', team: 'Team',
  business: 'Business', enterprise: 'Enterprise', edu: 'Edu',
};
/// Windows are named the way Codex's own status does it: by length, give or take 5 %.
const WINDOW_NAMES = [[300, '5-hour'], [1440, 'Daily'], [10080, 'Weekly'], [43200, 'Monthly']];
/// A tool not heard from in over a week has nothing current to show: every window has started over.
const USAGE_STALE_AFTER = 8 * 86400 * 1000;
const dayTimeFormat = new Intl.DateTimeFormat(undefined, { weekday: 'short', hour: 'numeric', minute: '2-digit' });
const shortDateFormat = new Intl.DateTimeFormat(undefined, { day: 'numeric', month: 'short' });

const sameDay = (a, b) => new Date(a).toDateString() === new Date(b).toDateString();

/// A time today, a weekday and time within six days, a date beyond that.
function moment(timestamp, now) {
  if (sameDay(timestamp, now)) return fmt.time(timestamp);
  return Math.abs(timestamp - now) < 6 * 86400000 ? dayTimeFormat.format(timestamp) : shortDateFormat.format(timestamp);
}

/// "5-hour limit", "Weekly limit · Opus", "Monthly spend limit".
function limitName(limit) {
  const minutes = limit.windowMinutes;
  const known = minutes > 0 && WINDOW_NAMES.find(([length]) => Math.abs(minutes - length) <= length * 0.05);
  let span = '';
  if (known) span = known[1];
  else if (minutes > 0 && minutes % 1440 === 0) span = `${minutes / 1440}-day`;
  else if (minutes > 0 && minutes % 60 === 0) span = `${minutes / 60}-hour`;
  else if (minutes > 0) span = `${minutes}-minute`;
  const kind = limit.name || 'limit';
  const name = span ? `${span} ${kind}` : kind.charAt(0).toUpperCase() + kind.slice(1);
  return limit.model ? `${name} · ${limit.model}` : name;
}

const dollars = (value) => numberFormat({ style: 'currency', currency: 'USD' }).format(value);

function resetText(resetsAt, now) {
  if (resetsAt == null) return '';
  const seconds = (resetsAt - now) / 1000;
  if (seconds <= 0) return `Started over ${sameDay(resetsAt, now) ? 'at ' : ''}${moment(resetsAt, now)}`;
  if (seconds < 86400) return `Resets in ${fmt.duration(seconds)} · ${fmt.time(resetsAt)}`;
  return `Resets ${moment(resetsAt, now)}`;
}

function usageClass(percent) {
  return percent >= 90 ? 'bad' : percent >= 75 ? 'warn' : '';
}

/// A clock time rather than "5 min ago": Safari words relative times in the iPad's language, the panel in English.
function asOf(timestamp, now) {
  return `as of ${moment(timestamp, now)}`;
}

function aiUsage() {
  const list = h('div', { class: 'usage-list' });
  const el = h('div', { class: 'card w-usage' }, head('AI usage', 'gauge.with.needle', 'c-ai'), list);
  let last = null;
  let renderedMinute = 0;
  let shown = '';

  // How much fits depends on the tile and on what's reported (one tool or two, two limits or three), so the widget
  // measures: tighter spacing first, then no reset lines. Whatever still doesn't fit scrolls.
  function fit() {
    el.classList.remove('compact', 'tight');
    for (const level of ['compact', 'tight']) {
      if (list.scrollHeight <= list.clientHeight + 1) break;
      el.classList.add(level);
    }
  }
  if (typeof ResizeObserver === 'function') new ResizeObserver(fit).observe(list);

  function limitRow(limit, now) {
    const over = limit.resetsAt != null && limit.resetsAt <= now;
    const percent = Math.max(0, Number(limit.usedPercent) || 0);
    const level = over ? '' : usageClass(percent);
    const fill = h('i', { class: level });
    fill.style.width = over ? '0%' : `${Math.min(100, percent).toFixed(1)}%`;
    return h('div', { class: `limit${over ? ' over' : ''}` },
      h('div', { class: 'limit-top' },
        h('span', { class: 'limit-name' }, limitName(limit)),
        h('span', { class: `limit-value ${level}` }, over ? 'New window' : `${fmt.number(percent)} %`)),
      h('div', { class: 'bar' }, fill),
      h('div', { class: 'limit-foot' }, [
        limit.spentUSD != null && limit.limitUSD != null ? `${dollars(limit.spentUSD)} of ${dollars(limit.limitUSD)}` : '',
        resetText(limit.resetsAt, now),
      ].filter(Boolean).join(' · ')));
  }

  function toolSection(usage, now) {
    const plan = usage.plan ? PLAN_NAMES[usage.plan.toLowerCase()] ?? usage.plan : null;
    const meta = [plan, asOf(usage.updatedAt, now)].filter(Boolean).join(' · ');
    const limits = [...usage.limits].sort((a, b) => (a.windowMinutes ?? Infinity) - (b.windowMinutes ?? Infinity));
    return h('section', { class: `usage-tool usage-${usage.tool}` },
      h('div', { class: 'usage-tool-head' },
        h('span', { class: 'usage-tool-name' }, TOOL_NAMES[usage.tool] ?? usage.tool),
        h('span', { class: 'usage-tool-meta' }, meta)),
      limits.length ? limits.map((limit) => limitRow(limit, now))
        : h('div', { class: 'usage-note' }, 'No plan limits reported. Claude Code shows them for Pro, Max and Ultra plans.'));
  }

  /// Stands in for Claude Code while only Codex reports, so the layout stays put and says what to do.
  function claudePlaceholder(installed) {
    return h('section', { class: 'usage-tool usage-claudeCode' },
      h('div', { class: 'usage-tool-head' }, h('span', { class: 'usage-tool-name' }, 'Claude Code')),
      installed ? h('div', { class: 'usage-note' }, 'Shows up after Claude Code’s next reply.')
        : h('div', { class: 'usage-note' }, 'To see its usage, choose “Install Hooks” in PadDeck’s menu on the Mac, or run ',
          h('code', null, 'paddeck-agent hooks install'), '.'));
  }

  function render(state) {
    const snapshot = state.sessions;
    const now = Date.now();
    renderedMinute = Math.floor(now / 60000);
    // Sessions updates come with every hook event; only rebuild when something shown here changed.
    const key = JSON.stringify([renderedMinute, snapshot ? [snapshot.usage, snapshot.statusLineInstalled] : waiting(state)]);
    if (key === shown) return;
    shown = key;
    show(snapshot, state, now);
    fit();
  }

  function show(snapshot, state, now) {
    if (!snapshot) return replace(list, h('div', { class: 'empty' }, waiting(state)));
    const reports = (snapshot.usage ?? []).filter((usage) => now - usage.updatedAt < USAGE_STALE_AFTER)
      .sort((a, b) => (a.tool === 'claudeCode' ? -1 : 0) - (b.tool === 'claudeCode' ? -1 : 0));
    if (!reports.length) {
      return replace(list, snapshot.statusLineInstalled
        ? h('div', { class: 'empty' }, 'Claude Code’s usage shows up after its next reply.')
        : h('div', { class: 'empty' },
          h('p', null, 'See Claude Code’s plan usage here: choose “Install Hooks” in PadDeck’s menu on the Mac, or run'),
          h('code', null, 'paddeck-agent hooks install')));
    }
    const sections = reports.map((usage) => toolSection(usage, now));
    if (!reports.some((usage) => usage.tool === 'claudeCode')) sections.unshift(claudePlaceholder(snapshot.statusLineInstalled));
    const scrolled = list.scrollTop;
    replace(list, sections);
    list.scrollTop = scrolled;
  }

  return {
    el,
    update(state) {
      last = state;
      render(state);
    },
    tick(now) {
      // Keeps "resets in" and "as of" current.
      if (last?.sessions && Math.floor(now / 60000) !== renderedMinute) render(last);
    },
  };
}

// MARK: Factory

const FACTORIES = {
  clock, timer, calendar, mail, weather: weatherWidget,
  cpu, memory, gpu, network, disks, system: systemInfo,
  nowPlaying, volume, button: deckButton, sessions, aiUsage,
};

export function createWidget(spec, ctx) {
  const make = FACTORIES[spec.kind];
  if (!make) return { el: h('div', { class: 'card empty' }, `Unknown widget “${spec.kind}”`) };
  return make(spec, ctx);
}
