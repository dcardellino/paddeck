// Line icons for the SF Symbol names the layouts use, drawn on a 24 × 24 grid.
// Built with DOM calls only: nothing here is parsed from strings.

const SVG = 'http://www.w3.org/2000/svg';

const S = (d) => ['path', { d }];
const F = (d) => ['path', { d, fill: 'currentColor', stroke: 'none' }];
const C = (cx, cy, r, filled = false) =>
  ['circle', filled ? { cx, cy, r, fill: 'currentColor', stroke: 'none' } : { cx, cy, r }];
const R = (x, y, width, height, rx, filled = false) =>
  ['rect', filled ? { x, y, width, height, rx, fill: 'currentColor', stroke: 'none' } : { x, y, width, height, rx }];

const speaker = F('M3 9h4l5-4v14l-5-4H3z');
const mic = [R(9, 2.5, 6, 11, 3, true), S('M5.5 11a6.5 6.5 0 0 0 13 0'), S('M12 17.5V21')];
const cloud = F('M7 18.5a4.75 4.75 0 0 1-.48-9.48A6.25 6.25 0 0 1 18.6 9.6a4.45 4.45 0 0 1-.6 8.9z');
const highCloud = F('M7 14.5a4.5 4.5 0 0 1-.45-8.98A6 6 0 0 1 18.5 6a4.25 4.25 0 0 1-.5 8.5z');
const moon = F('M20 14.6A8.5 8.5 0 0 1 9.4 4a8.5 8.5 0 1 0 10.6 10.6z');

const ICONS = {
  'play.fill': [F('M7 4.5v15l13-7.5z')],
  'pause.fill': [F('M6 5h4.5v14H6z'), F('M13.5 5H18v14h-4.5z')],
  'playpause.fill': [F('M2.5 6.5v11l8-5.5z'), F('M14 6h3v12h-3z'), F('M19 6h3v12h-3z')],
  'backward.fill': [F('M11.5 6v12L3 12z'), F('M21 6v12l-8.5-6z')],
  'forward.fill': [F('M3 6v12l8.5-6z'), F('M12.5 6v12l8.5-6z')],
  'speaker.fill': [speaker],
  'speaker.wave.1.fill': [speaker, S('M15.5 9.5a3.5 3.5 0 0 1 0 5')],
  'speaker.wave.2.fill': [speaker, S('M15.5 9.5a3.5 3.5 0 0 1 0 5'), S('M18 7a7 7 0 0 1 0 10')],
  'speaker.wave.3.fill': [speaker, S('M15 9.5a3.5 3.5 0 0 1 0 5'), S('M17.5 7a7 7 0 0 1 0 10'),
    S('M20 4.5a10.5 10.5 0 0 1 0 15')],
  'speaker.slash.fill': [speaker, S('M16 9.5l5 5'), S('M21 9.5l-5 5')],
  'mic.fill': mic,
  'mic.slash.fill': [...mic, S('M3.5 3.5l17 17')],
  'terminal.fill': [R(2.5, 4, 19, 16, 3), S('M7 9.5l3 2.5-3 2.5'), S('M12.5 15H17')],
  'lock.fill': [R(4.5, 10.5, 15, 11, 2.5, true), S('M8 10.5v-3a4 4 0 0 1 8 0v3')],
  'camera.viewfinder': [S('M3 8V5a2 2 0 0 1 2-2h3'), S('M16 3h3a2 2 0 0 1 2 2v3'), S('M21 16v3a2 2 0 0 1-2 2h-3'),
    S('M8 21H5a2 2 0 0 1-2-2v-3'), C(12, 12, 3.5)],
  'rectangle.3.group': [R(2.5, 4, 8, 7, 1.5), R(13.5, 4, 8, 7, 1.5), R(2.5, 13, 19, 7, 1.5)],
  'magnifyingglass': [C(10.5, 10.5, 6.5), S('M15.5 15.5L21 21')],
  'moon.fill': [moon],
  'safari.fill': [C(12, 12, 9.5), F('M16 8l-2.5 5.5L8 16l2.5-5.5z')],
  'folder.fill': [F('M3 6.5A2.5 2.5 0 0 1 5.5 4h4l2 2.5h7A2.5 2.5 0 0 1 21 9v8.5a2.5 2.5 0 0 1-2.5 2.5h-13A2.5 2.5 0 0 1 3 17.5z')],
  'music.note': [C(8, 18, 3.2, true), S('M11 18V3.5'), S('M11 3.5c1.5 3 6.5 3.5 6.5 8')],
  'square.stack.3d.up.fill': [F('M12 3l9 4.5-9 4.5-9-4.5z'), S('M3 12l9 4.5 9-4.5'), S('M3 16.5L12 21l9-4.5')],
  'chevron.left.forwardslash.chevron.right': [S('M8 7l-5 5 5 5'), S('M16 7l5 5-5 5'), S('M14 4l-4 16')],
  'escape': [S('M4.5 4.5h6'), S('M4.5 4.5v6'), S('M4.5 4.5l7.5 7.5'), S('M13 4.06A8 8 0 1 1 4.06 13')],
  'slider.horizontal.3': [S('M4 7h9'), S('M19 7h1'), C(16, 7, 2.5), S('M4 17h1'), S('M11 17h9'), C(8, 17, 2.5)],
  'gauge.with.needle': [S('M5.6 18.4A9 9 0 1 1 18.4 18.4'), S('M12 12l4.5-4.5'), C(12, 12, 1.8, true)],
  'sparkles': [F('M11 2.5l1.9 5.6 5.6 1.9-5.6 1.9L11 17.5l-1.9-5.6L3.5 10l5.6-1.9z'),
    F('M18.5 14l.95 2.55L22 17.5l-2.55.95L18.5 21l-.95-2.55L15 17.5l2.55-.95z')],
  'xmark': [S('M6 6l12 12'), S('M18 6L6 18')],
  'checkmark': [S('M5 12.5l4.5 4.5L19 7')],
  'calendar': [R(3, 5, 18, 16, 2.5), S('M3 10h18'), S('M8 3v4'), S('M16 3v4')],
  'envelope': [R(3, 5, 18, 14, 2.5), S('M3.6 7.6l8.4 5.8 8.4-5.8')],
  'envelope.fill': [F('M5.5 5h13A2.5 2.5 0 0 1 21 7.5v.3l-9 5.6-9-5.6v-.3A2.5 2.5 0 0 1 5.5 5z'),
    F('M3 10.2l9 5.6 9-5.6v6.3a2.5 2.5 0 0 1-2.5 2.5h-13A2.5 2.5 0 0 1 3 16.5z')],
  'timer': [C(12, 13.5, 7.5), S('M12 13.5v-4'), S('M10 2.5h4'), S('M18.5 6.5L20 5')],
  'clock': [C(12, 12, 9), S('M12 7v5l3 2')],
  'cpu': [R(6, 6, 12, 12, 2), R(9.5, 9.5, 5, 5, 1),
    S('M9 2.5V6M15 2.5V6M9 18v3.5M15 18v3.5M2.5 9H6M2.5 15H6M18 9h3.5M18 15h3.5')],
  'memorychip': [R(3, 6, 18, 11, 2), S('M7.5 10v3M12 10v3M16.5 10v3'), S('M7 17v3M12 17v3M17 17v3')],
  'gpu': [R(3, 3, 18, 18, 3), S('M3 9h18M3 15h18M9 3v18M15 3v18')],
  'arrow.down': [S('M12 4v15'), S('M6 13l6 6 6-6')],
  'arrow.up': [S('M12 20V5'), S('M6 11l6-6 6 6')],
  'network': [C(12, 12, 9), S('M3 12h18'), S('M12 3c3.5 4.5 3.5 13.5 0 18c-3.5-4.5-3.5-13.5 0-18z')],
  'internaldrive': [R(2.5, 7, 19, 10, 2.5), C(17, 12, 1.1, true), S('M6 12h6')],
  'desktopcomputer': [R(2.5, 3.5, 19, 13, 2), S('M8 21h8'), S('M12 16.5V21')],
  'battery': [R(2, 7, 18, 10, 2.5), S('M22.5 10.5v3')],
  'thermometer': [S('M10 13.5V5a2 2 0 0 1 4 0v8.5a4 4 0 1 1-4 0z'), S('M12 10v6')],
  'wifi.slash': [S('M2 8.5a15 15 0 0 1 20 0'), S('M5.5 12a10 10 0 0 1 13 0'), S('M9 15.5a5 5 0 0 1 6 0'),
    C(12, 19, 1.2, true), S('M3 3l18 18')],
  'arrow.clockwise': [S('M20 12a8 8 0 1 1-2.35-5.65'), S('M20 4v5h-5')],
  'plus': [S('M12 5v14'), S('M5 12h14')],
  'minus': [S('M5 12h14')],
  'link': [S('M10 14a4.5 4.5 0 0 0 6.4 0l3-3a4.5 4.5 0 0 0-6.4-6.4l-1 1'),
    S('M14 10a4.5 4.5 0 0 0-6.4 0l-3 3a4.5 4.5 0 0 0 6.4 6.4l1-1')],
  'exclamationmark.triangle': [S('M12 3.5L21.5 20h-19z'), S('M12 10v4.5'), C(12, 17.3, 1, true)],
  'rectangle.portrait.and.arrow.right': [S('M14 4H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h8'), S('M10 12h11'),
    S('M17 8l4 4-4 4')],
  'square.and.arrow.up': [S('M12 3v12'), S('M8 7l4-4 4 4'), S('M5 11v8a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-8')],
  'plus.app': [R(3.5, 3.5, 17, 17, 4), S('M12 8v8M8 12h8')],
  'checkmark.shield': [S('M12 2.5l8 3v6c0 5-3.5 8.5-8 10-4.5-1.5-8-5-8-10v-6z'), S('M8.5 12l2.5 2.5 4.5-5')],
  'sun.max.fill': [C(12, 12, 4.5, true),
    S('M12 2v2.5M12 19.5V22M2 12h2.5M19.5 12H22M4.9 4.9l1.8 1.8M17.3 17.3l1.8 1.8M4.9 19.1l1.8-1.8M17.3 6.7l1.8-1.8')],
  'moon.stars.fill': [moon, F('M18 3l.6 1.6L20 5l-1.4.6L18 7l-.6-1.4L16 5l1.4-.4z')],
  'cloud.fill': [cloud],
  'cloud.sun.fill': [C(8.5, 8, 3, true), S('M8.5 2v1.5M3.5 8H2M4.6 4.1l1 1M12.4 4.1l-1 1'),
    F('M9.5 20.5a4 4 0 0 1-.4-7.98A5.5 5.5 0 0 1 19.8 13a3.75 3.75 0 0 1-.3 7.5z')],
  'cloud.moon.fill': [F('M13 6.6A4.5 4.5 0 0 1 7.4 1 4.5 4.5 0 1 0 13 6.6z'),
    F('M9.5 20.5a4 4 0 0 1-.4-7.98A5.5 5.5 0 0 1 19.8 13a3.75 3.75 0 0 1-.3 7.5z')],
  'cloud.rain.fill': [highCloud, S('M8 17.5l-1 3M12 17.5l-1 3M16 17.5l-1 3')],
  'cloud.heavyrain.fill': [highCloud, S('M7 17l-1.5 4.5M11 17l-1.5 4.5M15 17l-1.5 4.5M19 17l-1.5 4.5')],
  'cloud.snow.fill': [highCloud, C(8, 18.5, 1.1, true), C(12, 20.5, 1.1, true), C(16, 18.5, 1.1, true),
    C(10, 22, .9, true), C(14, 22, .9, true)],
  'cloud.bolt.fill': [highCloud, F('M12.5 15l-3.5 4.5h2.5l-1 3.5 4-5h-2.5l1.2-3z')],
  'cloud.fog.fill': [highCloud, S('M4 18h16M6.5 21h11')],
  'square.fill': [R(4, 4, 16, 16, 4, true)],
};

/// An `<svg>` for an SF Symbol name; unknown names get a rounded square.
export function icon(name, className = 'icon') {
  const svg = document.createElementNS(SVG, 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('class', className);
  svg.setAttribute('aria-hidden', 'true');
  svg.setAttribute('fill', 'none');
  svg.setAttribute('stroke', 'currentColor');
  svg.setAttribute('stroke-width', '1.9');
  svg.setAttribute('stroke-linecap', 'round');
  svg.setAttribute('stroke-linejoin', 'round');
  for (const [tag, attributes] of ICONS[name] ?? ICONS['square.fill']) {
    const element = document.createElementNS(SVG, tag);
    for (const [key, value] of Object.entries(attributes)) element.setAttribute(key, String(value));
    svg.append(element);
  }
  return svg;
}

export function hasIcon(name) {
  return name in ICONS;
}
