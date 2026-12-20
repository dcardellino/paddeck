// The setup page, served over plain HTTP. It never sees a secret: the pairing code stays in the address's
// fragment, which browsers don't send. Once the iPad trusts the Mac's certificate, it moves on to the HTTPS panel.

const main = document.getElementById('setup');
const code = String(decodeURIComponent(location.hash.slice(1))).toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 8);
let info = null;
let hosts = [];
let checking = false;
let showingSteps = false;

function h(tag, props = null, ...children) {
  const el = document.createElement(tag);
  for (const [key, value] of Object.entries(props ?? {})) {
    if (value == null || value === false) continue;
    if (key === 'class') el.className = value;
    else if (key.startsWith('on')) el.addEventListener(key.slice(2), value);
    else el.setAttribute(key, String(value));
  }
  for (const child of children.flat()) {
    if (child == null || child === false) continue;
    el.append(child instanceof Node ? child : String(child));
  }
  return el;
}

function show(...children) {
  main.replaceChildren(...children.flat().filter(Boolean));
}

const isAppleTouch = /iPad|iPhone/.test(navigator.userAgent)
  || (/Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1);

async function probe(host) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 3500);
  try {
    const response = await fetch(`https://${host}:${info.port}/api/ping`, { cache: 'no-store', signal: controller.signal });
    return response.ok;
  } catch {
    return false;
  } finally {
    clearTimeout(timer);
  }
}

async function check() {
  if (checking || !info) return;
  checking = true;
  const results = await Promise.all(hosts.map(probe));
  checking = false;
  const index = results.indexOf(true);
  if (index >= 0) {
    show(h('img', { class: 'app-icon', src: '/icon-180.png', alt: '' }), h('h1', null, 'Opening PadDeck…'));
    location.replace(`https://${hosts[index]}:${info.port}/${code ? `#pair=${code}` : ''}`);
    return;
  }
  if (!showingSteps) showSteps();
}

function showSteps() {
  showingSteps = true;
  const steps = isAppleTouch ? [
    ['Download the certificate', 'Safari asks whether to allow a configuration profile: tap Allow, then Close.',
      h('a', { class: 'primary-button', href: '/PadDeck.mobileconfig' }, 'Download')],
    ['Install it', 'Open the Settings app and tap “Profile Downloaded” near the top (or General › VPN & Device Management), then Install.'],
    ['Turn on trust', `In Settings › General › About › Certificate Trust Settings, turn on “${info.certificate}”.`],
    ['Come back here', 'This page notices by itself and opens PadDeck.'],
  ] : [
    ['Download the certificate', 'Open it and mark it as trusted for websites (on a Mac: in Keychain Access, set “When using this certificate” to Always Trust).',
      h('a', { class: 'primary-button', href: '/PadDeck.cer' }, 'Download')],
    ['Come back here', 'This page notices by itself and opens PadDeck. You may need to restart the browser.'],
  ];
  show(
    h('img', { class: 'app-icon', src: '/icon-180.png', alt: '' }),
    h('h1', null, 'Trust your Mac'),
    h('p', { class: 'lead' }, `PadDeck talks to “${info.name}” over HTTPS. The Mac made its own certificate for that, and this device needs to trust it once.`),
    h('ol', { class: 'steps' }, steps.map(([title, text, extra]) => h('li', null, h('strong', null, title), h('p', null, text, extra ? h('br') : null, extra)))),
    h('p', { class: 'fine' }, 'To make sure it’s your Mac’s certificate, compare its SHA-256 fingerprint (in the profile, under More Details) with the one PadDeck shows on the Mac:'),
    h('p', { class: 'fingerprint' }, info.fingerprint),
    h('p', { class: 'fine' }, 'The certificate only works for addresses on your local network (names ending in .local and private IP addresses), so it can’t be used to read your traffic with other websites.'),
    h('div', { class: 'checking' }, h('span', { class: 'spinner' }), 'Waiting for the certificate…'),
    h('button', { class: 'pill-button', onclick: () => check() }, 'Check again'),
  );
}

async function start() {
  try {
    const response = await fetch('/setup.json', { cache: 'no-store' });
    if (!response.ok) throw new Error(String(response.status));
    info = await response.json();
  } catch {
    show(h('h1', null, 'PadDeck isn’t answering'), h('p', { class: 'lead' }, 'Check that PadDeck is running on the Mac, then reload this page.'));
    return;
  }
  hosts = [...new Set([...(info.hosts ?? []), location.hostname].filter(Boolean))];
  show(h('img', { class: 'app-icon', src: '/icon-180.png', alt: '' }), h('h1', null, 'Setting up PadDeck'),
    h('div', { class: 'checking' }, h('span', { class: 'spinner' }), `Connecting to “${info.name}”…`));
  await check();
  setInterval(check, 4000);
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'visible') check();
  });
}

start();
