// Vandaag in Groningen - toont wat er vandaag (en de komende dagen) te doen is in de stad Groningen.
// Gegevens: data/events.json, elke twee uur ververst door de verzamelaar (GitHub Actions).
// Verhoog APP_VERSION en VERSION in sw.js bij elke wijziging van de app-bestanden.
export const APP_VERSION = '1.1.1';

const CATS = [
  ['muziek', 'Muziek'], ['theater', 'Theater'], ['comedy', 'Comedy'], ['film', 'Film'],
  ['sport', 'Sport'], ['lezing', 'Lezingen'], ['uitgaan', 'Uitgaan'], ['evenement', 'Markt & events'],
  ['expo', 'Exposities'], ['workshop', 'Workshops'], ['familie', 'Familie'], ['actief', 'Zelf actief'],
  ['sale', 'Winkelen'], ['overig', 'Overig'],
];
const CAT_LABEL = Object.fromEntries(CATS);
const AVAIL = {
  available: ['a-available', 'Kaarten beschikbaar'],
  limited: ['a-limited', 'Laatste kaarten'],
  walkin: ['a-walkin', 'Vrij toegankelijk'],
  unknown: ['a-unknown', 'Check beschikbaarheid'],
};
const SOON_MS = 60 * 60 * 1000; // 'Nu en zo meteen': al bezig of begint binnen een uur
const ALLDAY_PREVIEW = 5; // 'Hele dag': eerst zoveel tonen, de rest achter een knop
const ICON_EXT = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 17 17 7M8 7h9v9" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
const ICON_NEXT = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 6 6 6-6 6" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
const WEEKDAYS = ['zondag', 'maandag', 'dinsdag', 'woensdag', 'donderdag', 'vrijdag', 'zaterdag'];
const MONTHS = ['januari', 'februari', 'maart', 'april', 'mei', 'juni', 'juli', 'augustus', 'september', 'oktober', 'november', 'december'];
const PARTS_TODAY = ['Vanochtend', 'Vanmiddag', 'Vanavond', 'Vannacht'];
const PARTS = ['Ochtend', 'Middag', 'Avond', 'Nacht'];
const JOINABLE = ['evenement', 'expo', 'sale', 'actief', 'uitgaan'];
const STALE_MS = 20 * 60 * 1000;

const state = {
  data: null,
  events: [],
  day: null,
  cat: 'alles',
  q: '',
  showUnknown: localStorage.getItem('gv.showUnknown') === '1', // standaard alleen gecontroleerde beschikbaarheid
  open: new Set(),
  alldayAll: false,
  fetchedAt: 0,
  loading: false,
  offline: false,
};

const $ = (s) => document.querySelector(s);
const pad = (n) => String(n).padStart(2, '0');
const dayKey = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
const hhmm = (d) => `${pad(d.getHours())}:${pad(d.getMinutes())}`;
const keyToDate = (k) => { const [y, m, d] = k.split('-').map(Number); return new Date(y, m - 1, d); };
const addDays = (k, n) => { const d = keyToDate(k); d.setDate(d.getDate() + n); return dayKey(d); };
const todayKey = () => dayKey(new Date());
const cap = (s) => s.charAt(0).toUpperCase() + s.slice(1);
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const safeUrl = (u) => (typeof u === 'string' && /^https?:\/\//i.test(u) ? u : '');
const shortDay = (k) => { const d = keyToDate(k); return `${WEEKDAYS[d.getDay()].slice(0, 2)} ${d.getDate()}`; };
const shortDate = (k) => { const d = keyToDate(k); return `${d.getDate()} ${MONTHS[d.getMonth()].slice(0, 3)}`; };
const mapsUrl = (e) => `https://maps.apple.com/?q=${encodeURIComponent([e.venue, e.address, 'Groningen'].filter(Boolean).join(', '))}`;

// ---------------------------------------------------------------------------
// gegevens
// ---------------------------------------------------------------------------
function prepare(e) {
  const allDay = !!e.allDay;
  const p = { ...e, allDay };
  if (allDay) {
    p.startKey = e.start;
    p.endKey = e.end || e.start;
  } else {
    p.startD = new Date(e.start);
    p.endD = e.end ? new Date(e.end) : null;
    p.startKey = dayKey(p.startD);
    p.endKey = p.endD && p.endD - p.startD >= 20 * 3600e3 ? dayKey(p.endD) : p.startKey;
  }
  p.multi = !allDay && p.endKey !== p.startKey;
  p.sessions = (e.sessions || []).map((s) => ({ ...s, d: new Date(s.start) })).filter((s) => !isNaN(s.d));
  p.text = [e.title, e.venue, e.subcategory, e.description, CAT_LABEL[e.category]].filter(Boolean).join(' ').toLowerCase();
  p.norm = (e.title || '').toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/[^a-z0-9]+/g, ' ').trim();
  return p;
}

async function load() {
  if (state.loading) return;
  state.loading = true;
  $('#refresh').classList.add('spin');
  try {
    const res = await fetch(`data/events.json?t=${Date.now()}`, { cache: 'no-store' });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const data = await res.json();
    state.offline = res.headers.get('x-gv-offline') === '1';
    state.data = data;
    state.events = (data.events || []).map(prepare).filter((e) => e.startKey);
    state.fetchedAt = Date.now();
    const days = dayList();
    if (!state.day || !days.includes(state.day) || state.day < todayKey()) state.day = todayKey();
  } catch (err) {
    console.warn('Agenda niet geladen', err);
    state.offline = true;
    if (!state.data) {
      setDayHeader(todayKey());
      $('#status').textContent = 'Geen verbinding: de agenda kon niet worden geladen.';
      $('#status').classList.add('warn');
      $('#list').innerHTML = `<div class="empty"><strong>Geen agenda beschikbaar</strong>Controleer je internetverbinding en tik op het ververs-icoon.</div>`;
    }
  } finally {
    state.loading = false;
    $('#refresh').classList.remove('spin');
    if (state.data) render();
  }
}

function dayList() {
  const first = todayKey();
  const last = state.data && state.data.to && state.data.to > first ? state.data.to : addDays(first, 6);
  const out = [];
  for (let k = first, i = 0; k <= last && i < 14; k = addDays(k, 1), i++) out.push(k);
  return out;
}

// Openingstijden als "10.00-17.00" of "11:00 - 22:00": is het vandaag al gesloten?
// Loopt de sluitingstijd over middernacht (22.00-02.00), dan telt het als nog open.
function closedForToday(hours, now) {
  const m = /(\d{1,2})[.:](\d{2})\s*(?:-|–|—|tot)\s*(\d{1,2})[.:](\d{2})/.exec(hours || '');
  if (!m) return false;
  const open = +m[1] * 60 + +m[2];
  const close = +m[3] * 60 + +m[4];
  if (close <= open) return false;
  const d = new Date(now);
  return d.getHours() * 60 + d.getMinutes() >= close;
}

// Wat is er op dag D (nog) te doen? Geeft per evenement een weergave-object of null.
function view(e, D, now, isToday) {
  if (!(e.startKey <= D && D <= e.endKey)) return null;
  if (e.allDay || e.multi) {
    if (isToday && e.allDay && closedForToday(e.hours, now)) return null;
    return { e, kind: 'allday' };
  }
  if (e.sessions.length) {
    let ss = e.sessions.filter((s) => dayKey(s.d) === D);
    if (isToday) ss = ss.filter((s) => s.d.getTime() >= now - 10 * 60e3);
    if (!ss.length) return null;
    return { e, kind: 'timed', when: ss[0].d, sessions: ss };
  }
  const v = { e, kind: 'timed', when: e.startD };
  if (isToday && e.startD.getTime() < now - 15 * 60e3) {
    const joinable = e.endD && e.endD.getTime() > now && (e.availability === 'walkin' || JOINABLE.includes(e.category));
    if (!joinable) return null;
    v.running = true;
  }
  return v;
}

function viewsFor(D) {
  const now = Date.now();
  const isToday = D === todayKey();
  const q = state.q.trim().toLowerCase();
  const out = [];
  out.hiddenUnknown = []; // te doen, maar beschikbaarheid niet te controleren (standaard verborgen)
  for (const e of state.events) {
    if (q && !q.split(/\s+/).every((w) => e.text.includes(w))) continue;
    const v = view(e, D, now, isToday);
    if (!v) continue;
    if (!state.showUnknown && e.availability === 'unknown') out.hiddenUnknown.push(v);
    else out.push(v);
  }
  // Staat iets die dag ook met tijden in de lijst (via een andere bron), laat dan het dagitem weg.
  const timed = new Map();
  for (const v of out) {
    if (v.kind !== 'timed') continue;
    if (!timed.has(v.e.norm)) timed.set(v.e.norm, new Set());
    timed.get(v.e.norm).add(v.e.source);
  }
  const dup = (v) => v.kind === 'allday' && timed.has(v.e.norm) && [...timed.get(v.e.norm)].some((s) => s !== v.e.source);
  const res = out.filter((v) => !dup(v));
  res.hiddenUnknown = out.hiddenUnknown.filter((v) => !dup(v));
  return res;
}

function setShowUnknown(on) {
  state.showUnknown = on;
  localStorage.setItem('gv.showUnknown', on ? '1' : '0');
  $('#opt-unknown').checked = on;
  render();
}

// ---------------------------------------------------------------------------
// weergave
// ---------------------------------------------------------------------------
function render() {
  const D = state.day || todayKey();
  const isToday = D === todayKey();
  const all = viewsFor(D);
  const counts = {};
  for (const v of all) counts[v.e.category] = (counts[v.e.category] || 0) + 1;
  const views = state.cat === 'alles' ? all : all.filter((v) => v.e.category === state.cat);

  // kop: grote titel Vandaag / Morgen / weekdag, de datum erboven
  setDayHeader(D);
  const gen = state.data.generatedAt ? new Date(state.data.generatedAt) : null;
  const ageH = gen ? (Date.now() - gen) / 3600e3 : 99;
  let status = `${all.length} ${all.length === 1 ? 'ding' : 'dingen'} te doen`;
  if (gen) status += dayKey(gen) === todayKey() ? ` · bijgewerkt ${hhmm(gen)}` : ` · stand van ${shortDate(dayKey(gen))} ${hhmm(gen)}`;
  if (state.offline) status += ' · offline';
  $('#status').textContent = status;
  $('#status').classList.toggle('warn', ageH > 4 || state.offline);

  // dagen
  $('#days').innerHTML = dayList().map((k, i) => {
    const label = i === 0 ? 'Vandaag' : i === 1 ? 'Morgen' : cap(shortDay(k));
    return `<button class="tab" type="button" data-day="${k}" aria-pressed="${k === D}">${label}</button>`;
  }).join('');

  // categorieen (alleen die vandaag iets hebben)
  const catChips = [`<button class="chip" type="button" data-cat="alles" aria-pressed="${state.cat === 'alles'}">Alles<span class="n">${all.length}</span></button>`]
    .concat(CATS.filter(([id]) => counts[id] || state.cat === id).map(([id, label]) =>
      `<button class="chip" type="button" data-cat="${id}" aria-pressed="${state.cat === id}">${esc(label)}<span class="n">${counts[id] || 0}</span></button>`));
  $('#cats').innerHTML = catChips.join('');

  const hidden = state.cat === 'alles' ? all.hiddenUnknown : all.hiddenUnknown.filter((v) => v.e.category === state.cat);
  let html = renderList(views, isToday) || emptyState(isToday);
  if (hidden.length) {
    const n = hidden.length;
    html += `<div class="show-unknown"><button type="button" data-show-unknown>Toon ook ${n} ${n === 1 ? 'ding' : 'dingen'} waarvan de beschikbaarheid niet te controleren was</button></div>`;
  }
  $('#list').innerHTML = html;
  renderSources();
}

function setDayHeader(D) {
  const d = keyToDate(D);
  const today = todayKey();
  const rel = D === today ? 'Vandaag' : D === addDays(today, 1) ? 'Morgen' : cap(WEEKDAYS[d.getDay()]);
  const wd = D === today || D === addDays(today, 1) ? `${WEEKDAYS[d.getDay()]} ` : '';
  $('#day-title').textContent = rel;
  $('#day-sub').textContent = `Groningen · ${wd}${d.getDate()} ${MONTHS[d.getMonth()]}`;
  document.title = `${rel} in Groningen`;
}

// Indeling (ontwerp A): Nu en zo meteen, dagdelen, films (samengevat), Zelf actief, Hele dag.
function renderList(views, isToday) {
  const parts = isToday ? PARTS_TODAY : PARTS;
  const showActive = state.cat === 'actief';
  const now = Date.now();
  const soon = [];
  const groups = [[], [], [], []];
  const films = [];
  const active = [];
  const allday = [];
  for (const v of views) {
    if (v.kind === 'allday') { allday.push(v); continue; }
    if (v.e.category === 'film') { films.push(v); continue; }
    if (v.e.category === 'actief') { active.push(v); continue; }
    if (v.running || (isToday && v.when.getTime() - now <= SOON_MS)) { soon.push(v); continue; }
    const h = v.when.getHours();
    groups[h < 6 ? 3 : h < 12 ? 0 : h < 18 ? 1 : 2].push(v);
  }
  const byTime = (a, b) => a.when - b.when || a.e.title.localeCompare(b.e.title, 'nl');
  let html = '';
  if (soon.length) html += section('Nu en zo meteen', soon.sort(byTime).map(card).join(''), soon.length);
  groups.forEach((g, i) => { if (g.length) html += section(parts[i], g.sort(byTime).map(card).join(''), g.length); });

  if (films.length) {
    films.sort(byTime);
    if (state.cat === 'alles' && !state.q) {
      const n = films.length;
      const venues = [...new Set(films.map((v) => v.e.venue).filter(Boolean))];
      html += `<section class="group"><button class="summary-card" type="button" data-cat="film">
        <span><strong>${n} ${n === 1 ? 'film' : 'films'}${isToday ? ' vandaag' : ''}</strong>
        <span class="sub">${esc(venues.slice(0, 3).join(', '))} · eerstvolgende ${hhmm(films[0].when)}</span></span>${ICON_NEXT}</button></section>`;
    } else {
      html += section('In de bioscoop', films.map(filmRow).join(''), films.length);
    }
  }
  if (active.length) {
    active.sort(byTime);
    html += section('Zelf actief', active.map(showActive || active.length <= 4 ? card : filmRow).join(''), active.length);
  }
  if (allday.length) {
    const order = (c) => { const i = CATS.findIndex(([id]) => id === c); return i < 0 ? 99 : i; };
    allday.sort((a, b) => order(a.e.category) - order(b.e.category) || a.e.title.localeCompare(b.e.title, 'nl'));
    const collapse = state.cat === 'alles' && !state.q && !state.alldayAll && allday.length > ALLDAY_PREVIEW + 1;
    let inner = (collapse ? allday.slice(0, ALLDAY_PREVIEW) : allday).map(card).join('');
    if (collapse) inner += `<button class="all-btn" type="button" data-allday-all>Alle ${allday.length} tonen</button>`;
    html += section('Hele dag', inner, allday.length);
  }
  return html;
}

function section(title, inner, n) {
  return `<section class="group"><h2><span class="t">${esc(title)}</span><span class="n">${n}</span></h2><div>${inner}</div></section>`;
}

function tags(e) {
  const [cls, label] = AVAIL[e.availability] || AVAIL.unknown;
  let text = label;
  if (e.availability === 'available' && e.free) text = 'Gratis, aanmelden open';
  if (e.availability === 'walkin' && e.free) text = 'Gratis, vrij toegankelijk';
  let html = `<span class="avail ${cls}">${esc(text)}</span>`;
  if (e.discovered) html += `<span class="tag-ai" title="Gevonden door de AI-zoekstap; check de site">AI-tip</span>`;
  return html;
}

// plek · soort · prijs (de soort alleen als die iets toevoegt)
function metaLine(e) {
  const kind = e.subcategory || (state.cat === 'alles' ? CAT_LABEL[e.category] : '');
  const price = e.price ? String(e.price).replace(/€\s+/g, '€\u00a0') : ''; // '€' en bedrag niet over twee regels
  return [e.venue, kind, price].filter(Boolean).map(esc).join(' · ');
}

function timeCell(v) {
  const e = v.e;
  if (v.kind === 'allday') {
    const m = /(\d{1,2})[.:](\d{2})\s*(?:-|–|—|tot)\s*(\d{1,2})[.:](\d{2})/.exec(e.hours || '');
    if (m) return `<div class="ev-time allday">${pad(m[1])}:${m[2]}<small>tot ${pad(m[3])}:${m[4]}</small></div>`;
    if (e.hours) return `<div class="ev-time allday">${esc(e.hours)}</div>`;
    if (e.multi && e.startD) return `<div class="ev-time allday">${hhmm(e.startD)}</div>`;
    return `<div class="ev-time allday">Hele dag</div>`;
  }
  if (v.running) return `<div class="ev-time now">Nu<small>tot ${hhmm(e.endD)}</small></div>`;
  const end = !v.sessions && e.endD && e.endKey === e.startKey ? `<small>tot ${hhmm(e.endD)}</small>` : '';
  return `<div class="ev-time">${hhmm(v.when)}${end}</div>`;
}

function card(v) {
  const e = v.e;
  const id = esc(e.id);
  const open = state.open.has(e.id);
  const meta = metaLine(e);
  const ticket = safeUrl(e.ticketUrl);
  const info = safeUrl(e.url);
  let cta = '';
  if (ticket) cta = `<a class="cta" href="${esc(ticket)}" target="_blank" rel="noopener">${e.free ? 'Aanmelden' : 'Tickets'}${ICON_EXT}</a>`;
  else if (info) cta = `<a class="cta" href="${esc(info)}" target="_blank" rel="noopener">Info${ICON_EXT}</a>`;
  // meerdere tijden op een dag: meteen zichtbaar, elke tijd linkt naar de kaartverkoop
  const times = v.sessions && v.sessions.length > 1 ? timesHtml(v.sessions, e) : '';
  return `<article class="ev${open ? ' open' : ''}" data-id="${id}">
    ${timeCell(v)}
    <div class="ev-body">
      <h3>${esc(e.title)}</h3>${meta ? `<p class="meta">${meta}</p>` : ''}${times}
      <div class="ev-foot"><span class="tags">${tags(e)}</span>${cta}</div>
      <div class="more">${open ? details(v) : ''}</div>
    </div>
  </article>`;
}

function details(v) {
  const e = v.e;
  const parts = [];
  if (e.description) parts.push(`<p>${esc(e.description)}</p>`);
  if (e.availabilityNote) parts.push(`<p class="small">${esc(e.availabilityNote)}</p>`);
  if (e.allDay && (e.startKey !== e.endKey)) parts.push(`<p class="small">Loopt van ${shortDate(e.startKey)} t/m ${shortDate(e.endKey)}${e.hours ? ' · ' + esc(e.hours) : ''}</p>`);
  if (e.multi && e.startD && e.endD) parts.push(`<p class="small">${shortDate(e.startKey)} ${hhmm(e.startD)} t/m ${shortDate(e.endKey)} ${hhmm(e.endD)}</p>`);
  const img = safeUrl(e.image);
  if (img) parts.push(`<img class="img" src="${esc(img)}" alt="" loading="lazy" referrerpolicy="no-referrer">`);
  const links = [];
  if (safeUrl(e.url)) links.push(`<a href="${esc(e.url)}" target="_blank" rel="noopener">Meer info${ICON_EXT}</a>`);
  if (e.venue) links.push(`<a href="${esc(mapsUrl(e))}" target="_blank" rel="noopener">Route${ICON_EXT}</a>`);
  if (navigator.share) links.push(`<a href="#" data-share="${esc(e.id)}">Delen</a>`);
  if (links.length) parts.push(`<div class="links">${links.join('')}</div>`);
  const src = (e.sources || [e.source]).map((s) => sourceName(s)).join(', ');
  let small = `Bron: ${esc(src)}`;
  if (e.stale) small += ' · bron tijdelijk niet bereikbaar, gegevens van eerder';
  if (e.discovered) small += ' · gevonden door de AI-zoekstap, controleer de details op de site';
  parts.push(`<p class="small">${small}</p>`);
  return parts.join('');
}

function timesHtml(sessions, e) {
  return `<div class="times">${sessions.map((s) => {
    const url = safeUrl(s.ticketUrl) || safeUrl(e.ticketUrl) || safeUrl(e.url);
    const label = s.label ? `<small>${esc(s.label)}</small>` : '';
    const cls = s.availability === 'limited' ? ' class="limited"' : '';
    return url ? `<a${cls} href="${esc(url)}" target="_blank" rel="noopener">${hhmm(s.d)}${label}</a>` : `<span>${hhmm(s.d)}${label}</span>`;
  }).join('')}</div>`;
}

function filmRow(v) {
  const e = v.e;
  const meta = [e.venue, e.subcategory].filter(Boolean).map(esc).join(' · ');
  const sessions = v.sessions || [{ d: v.when, ticketUrl: e.ticketUrl }];
  // al begonnen en nog bezig: 'Nu, tot ...' in plaats van de begintijd
  const times = v.running && e.endD ? `<div class="times"><span>Nu<small>tot ${hhmm(e.endD)}</small></span></div>` : timesHtml(sessions, e);
  // niet (zeker) beschikbaar, bijv. Pathé via Biosagenda: zelfde label als bij de andere kaarten
  const avail = e.availability === 'available' ? '' : `<div class="row-avail">${tags(e)}</div>`;
  return `<div class="row"><h3>${esc(e.title)}</h3>${meta ? `<p class="meta">${meta}</p>` : ''}${avail}${times}</div>`;
}

function emptyState(isToday) {
  if (state.q) return `<div class="empty"><strong>Niets gevonden</strong>Geen resultaten voor “${esc(state.q)}” op deze dag.</div>`;
  if (state.cat !== 'alles') return `<div class="empty"><strong>Niets in deze categorie</strong>Kies een andere categorie of dag.</div>`;
  return `<div class="empty"><strong>${isToday ? 'Er staat (nog) niets meer op de agenda voor vandaag' : 'Nog niets bekend voor deze dag'}</strong>Kijk bij morgen of een andere dag.</div>`;
}

function sourceName(id) {
  const s = (state.data.sources || []).find((x) => x.id === id);
  if (id === 'ontdekt') return 'AI-zoekstap';
  return s && s.name ? s.name : id;
}

function renderSources() {
  const list = state.data.sources || [];
  const ok = list.filter((s) => s.ok).length;
  $('#sources-sum').textContent = `Bronnen: ${ok} van ${list.length} bijgewerkt`;
  $('#sources-list').innerHTML = list.map((s) => {
    const right = s.ok ? `${s.count} items` : `<span class="bad">niet bereikbaar${s.carriedOver ? ' (gegevens van eerder)' : ''}</span>`;
    const name = safeUrl(s.url) ? `<a href="${esc(s.url)}" target="_blank" rel="noopener">${esc(s.name || s.id)}</a>` : esc(s.name || s.id);
    return `<li><span>${name}</span><span>${right}</span></li>`;
  }).join('');
}

// ---------------------------------------------------------------------------
// bediening
// ---------------------------------------------------------------------------
function bind() {
  $('#days').addEventListener('click', (ev) => {
    const b = ev.target.closest('[data-day]');
    if (!b) return;
    state.day = b.dataset.day;
    state.alldayAll = false;
    render();
    window.scrollTo({ top: 0 });
  });
  const pickCat = (ev) => {
    const b = ev.target.closest('[data-cat]');
    if (!b) return false;
    state.cat = b.dataset.cat;
    render();
    const bar = $('#bar');
    if (bar.getBoundingClientRect().top <= 1) window.scrollTo({ top: $('#top').offsetHeight });
    const chip = document.querySelector(`#cats [data-cat="${state.cat}"]`);
    if (chip) chip.scrollIntoView({ block: 'nearest', inline: 'center' });
    return true;
  };
  $('#cats').addEventListener('click', pickCat);
  $('#list').addEventListener('click', (ev) => {
    if (ev.target.closest('[data-show-unknown]')) { setShowUnknown(true); return; }
    if (ev.target.closest('[data-allday-all]')) { state.alldayAll = true; render(); return; }
    if (pickCat(ev)) return;
    const share = ev.target.closest('[data-share]');
    if (share) {
      ev.preventDefault();
      const e = state.events.find((x) => x.id === share.dataset.share);
      if (e && navigator.share) navigator.share({ title: e.title, text: `${e.title} – ${e.venue || 'Groningen'}`, url: safeUrl(e.url) || safeUrl(e.ticketUrl) || location.href }).catch(() => {});
      return;
    }
    if (ev.target.closest('a, button')) return;
    const art = ev.target.closest('.ev');
    if (!art) return;
    const id = art.dataset.id;
    if (state.open.has(id)) state.open.delete(id); else state.open.add(id);
    const D = state.day || todayKey();
    const v = viewsFor(D).find((x) => x.e.id === id);
    art.classList.toggle('open', state.open.has(id));
    art.querySelector('.more').innerHTML = state.open.has(id) && v ? details(v) : '';
  });
  let t;
  $('#q').addEventListener('input', (ev) => {
    clearTimeout(t);
    t = setTimeout(() => { state.q = ev.target.value; render(); }, 150);
  });
  // zoeken: het zoekveld zit achter de knop met het vergrootglas
  $('#search-btn').addEventListener('click', () => {
    const box = $('#search');
    const open = box.hidden;
    box.hidden = !open;
    $('#search-btn').setAttribute('aria-expanded', String(open));
    if (open) { $('#q').focus(); return; }
    if (state.q) { $('#q').value = ''; state.q = ''; render(); }
  });
  $('#refresh').addEventListener('click', () => load());
  const opt = $('#opt-unknown');
  opt.checked = state.showUnknown;
  opt.addEventListener('change', () => setShowUnknown(opt.checked));
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState !== 'visible') return;
    if (state.day && state.day < todayKey()) state.day = todayKey();
    if (Date.now() - state.fetchedAt > STALE_MS) load(); else if (state.data) render();
  });
  // elke minuut opnieuw tekenen zodat begonnen voorstellingen van 'vandaag' verdwijnen
  setInterval(() => { if (document.visibilityState === 'visible' && state.data) render(); }, 60 * 1000);
  $('#update-btn').addEventListener('click', () => location.reload());
}

function registerServiceWorker() {
  if (!('serviceWorker' in navigator)) return;
  const local = ['localhost', '127.0.0.1'].includes(location.hostname);
  if (local && !/[?&]sw=1/.test(location.search)) return; // tijdens ontwikkelen geen cache
  const hadController = !!navigator.serviceWorker.controller;
  navigator.serviceWorker.register('sw.js').catch((e) => console.warn('Service worker niet geregistreerd', e));
  navigator.serviceWorker.addEventListener('controllerchange', () => {
    if (hadController) $('#update-banner').hidden = false;
  });
}

$('#app-version').textContent = `Versie ${APP_VERSION}.`;
bind();
load();
registerServiceWorker();
