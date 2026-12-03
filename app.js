'use strict';

// Data is pre-built by scripts/build_data.py into data/index.json + data/tiles/<i>_<j>.json.
// Categories (labels, emoji, minimum stop length) come from categories.json, shared with the build.

const WALK_M_PER_MIN = 80;            // ~4.8 km/h
const PAGE_SIZE = 25;                 // chargers listed at a time ("Show more" adds another page)

// Charger speed bands (UK convention). `max` is exclusive.
const SPEED_BANDS = [
  { key: 'slow',  label: 'Slow',        range: 'under 7 kW', max: 7 },
  { key: 'fast',  label: 'Fast',        range: '7–22 kW',    max: 25 },
  { key: 'rapid', label: 'Rapid',       range: '25–99 kW',   max: 100 },
  { key: 'ultra', label: 'Ultra-rapid', range: '100 kW+',    max: Infinity },
  { key: 'unknown', label: 'Unknown',   range: 'speed not recorded' },
];
// One-hue scale, faster = stronger. Checked with the data-viz palette validator (ordinal mode)
// against the actual map backgrounds: Light grey #ececec and Dark grey #444448.
const SPEED_COLOURS = {
  light: { slow: '#519ced', fast: '#2370cd', rapid: '#1757ac', ultra: '#0e3d7e', unknown: '#8a8f96' },
  dark:  { slow: '#338ced', fast: '#6aabf1', rapid: '#9dc8f7', ultra: '#cce3fd', unknown: '#a3a8ae' },
};
// Connector filter groups; names must match the build's connector names (scripts/build_data.py, scripts/ocm.py).
const CONNECTOR_GROUPS = [
  { key: 'type2',   label: 'Type 2',     names: ['Type 2', 'Type 2 (tethered)'] },
  { key: 'ccs',     label: 'CCS',        names: ['CCS', 'CCS1'] },
  { key: 'chademo', label: 'CHAdeMO',    names: ['CHAdeMO'] },
  { key: 'tesla',   label: 'Tesla',      names: ['Tesla', 'NACS'] },
  { key: 'plug',    label: '3-pin plug', names: ['3-pin plug'] },
];

// ---------------------------------------------------------------------------
// Live availability (Cloudflare Worker in worker/, fed by operators' open data)
// ---------------------------------------------------------------------------
const LIVE_API = 'https://charge-and-explore-status.charge-and-explore.workers.dev';
const LIVE_FEEDS = [
  { feed: 'mfg',      match: /\bmfg\b|motor fuel|ev ?power/i },
  { feed: 'clenergy', match: /clenergy/i },
];
// Chargers clearly labelled as another network never borrow a feed's status, even when they sit at the
// same site (e.g. GeniePoint in a Morrisons car park next to MFG's chargers on the Morrisons forecourt).
const OTHER_NETWORKS = /geniepoint|equans|tesla|instavolt|gridserve|ionity|osprey|bp ?pulse|shell|ubitricity|pod ?point|char\.?gy|source london|connected kerb|be\.?ev|believ|fastned|evyve|zapgo|blink|chargepoint|swarco|chargeplace|allego|evolt|raw charging|sainsbury|tesco|esb|mer\b|wattif|vend ?electric|liberty charge|first bus|roam/i;
const LIVE_REFRESH_MS = 60 * 1000;
const liveCache = new Map();            // feed -> { at, promise }

function loadLiveFeed(feed) {
  const hit = liveCache.get(feed);
  if (hit && Date.now() - hit.at < LIVE_REFRESH_MS) return hit.promise;
  const promise = fetchJson(`${LIVE_API}/status/${feed}`)
    .then((d) => d.locations.map(([lat, lon, free, inUse, down, unknown, updated]) =>
      ({ lat, lon, free, inUse, down, unknown, updated, operator: d.operator })))
    .catch(() => []);                    // live data is a bonus; never break the page over it
  liveCache.set(feed, { at: Date.now(), promise });
  return promise;
}

/**
 * Find live status for chargers. A charger gets a feed's status when its operator/name names that
 * network (nearest feed site within 150 m; sources map sites slightly differently), or when it names
 * no network at all (within 60 m). Chargers labelled as a different network get none.
 */
async function attachLive(chargers) {
  const feeds = await Promise.all(LIVE_FEEDS.map(async (f) => ({ ...f, sites: await loadLiveFeed(f.feed) })));
  for (const ch of chargers) {
    const label = `${ch.op || ''} ${ch.name || ''}`;
    let best = null, bestD = Infinity;
    for (const f of feeds) {
      const named = f.match.test(label);
      if (!named && OTHER_NETWORKS.test(label)) continue;
      const limit = named ? 150 : 60;
      for (const s of f.sites) {
        if (Math.abs(s.lat - ch.lat) > 0.002 || Math.abs(s.lon - ch.lon) > 0.003) continue; // quick reject
        const d = haversine(ch, s);
        if (d <= limit && d < bestD) { best = s; bestD = d; }
      }
    }
    ch.live = best;
  }
}

function ago(ms) {
  const mins = Math.round((Date.now() - ms) / 60000);
  if (mins < 1) return 'just now';
  if (mins < 60) return `${mins} min ago`;
  const h = Math.round(mins / 60);
  return h < 48 ? `${h} h ago` : `${Math.round(h / 24)} days ago`;
}

function liveTag(l) {
  if (!l) return '';
  const total = l.free + l.inUse + l.down + l.unknown;
  const stale = !l.updated || Date.now() - l.updated > 3 * 3600 * 1000;
  const cls = stale ? 'live-stale' : l.free > 0 ? 'live-free' : l.inUse > 0 ? 'live-busy' : 'live-down';
  const text = l.free > 0 ? `${l.free} of ${total} free` : l.inUse > 0 ? `All ${total} in use` : 'Out of order';
  const title = [`Live from ${l.operator}`, l.inUse ? `${l.inUse} in use` : null, l.down ? `${l.down} out of order` : null,
    l.updated ? `updated ${ago(l.updated)}` : null, stale ? 'may be out of date' : null].filter(Boolean).join(' · ');
  return `<span class="tag ${cls}" title="${escapeHtml(title)}"><span class="live-dot" aria-hidden="true"></span>`
    + `<strong>${text}</strong>${l.updated ? ` · ${ago(l.updated)}` : ''}</span>`;
}

function speedBand(kw) {
  if (!kw) return 'unknown';
  return SPEED_BANDS.find((b) => b.max !== undefined && kw < b.max).key;
}

/**
 * Apply the speed and connector filters together. Returns the connectors you could use and the
 * fastest of them (that's the speed shown and coloured), or null if the charger doesn't qualify.
 */
function matchCharger(ch, speeds, groups) {
  // Older data builds had a connector-name list ('sk') without per-connector power.
  const cx = ch.cx || (ch.sk || []).map((n) => [n, null]);
  let usable = cx;
  if (groups.size) {
    const names = new Set(CONNECTOR_GROUPS.filter((g) => groups.has(g.key)).flatMap((g) => g.names));
    usable = cx.filter(([n]) => names.has(n));
    if (!usable.length) return null;
  }
  // A connector without its own power figure is assumed to run at the site's top speed.
  const kws = usable.map(([, kw]) => kw ?? ch.kw).filter(Boolean);
  const effKw = kws.length ? Math.max(...kws) : (groups.size ? null : ch.kw || null);
  const band = speedBand(effKw);
  return speeds.has(band) ? { usable, effKw, band } : null;
}

let CATEGORIES = [];                  // all categories, index = category id used in tiles
let ACTIVITIES = [];                  // categories offered as activities (not facilities)
let INDEX = null;                     // data/index.json
const tileCache = new Map();          // tile key -> Promise<chargers[]>

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------
const $ = (id) => document.getElementById(id);

function haversine(a, b) {
  const R = 6371000, rad = Math.PI / 180;
  const dLat = (b.lat - a.lat) * rad, dLon = (b.lon - a.lon) * rad;
  const s = Math.sin(dLat / 2) ** 2 + Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(s));
}

function escapeHtml(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

/** Longest one-way walk that leaves time to actually do something (max must match MAX_WALK_M in the build). */
function walkRadiusMeters(dwellMin) {
  const walkMin = Math.min(15, Math.max(4, dwellMin * 0.2));
  return Math.round(walkMin * WALK_M_PER_MIN);
}

const walkMins = (m) => Math.max(1, Math.round(m / WALK_M_PER_MIN));

// ---------------------------------------------------------------------------
// Data loading
// ---------------------------------------------------------------------------
async function fetchJson(url, options) {
  const res = await fetch(url, options);
  if (!res.ok) throw new Error(`${url}: HTTP ${res.status}`);
  return res.json();
}

async function loadMeta() {
  // 'no-cache' = always check with the server for a newer copy (small files, so cheap).
  const cats = await fetchJson('categories.json', { cache: 'no-cache' });
  CATEGORIES = cats.categories;
  ACTIVITIES = CATEGORIES.filter((c) => !c.facility);
  try {
    INDEX = await fetchJson('data/index.json', { cache: 'no-cache' });
  } catch {
    INDEX = null;
  }
}

function loadTile(key) {
  if (!tileCache.has(key)) {
    // ?v=<build time> so a new weekly build never mixes with cached tiles from the last one.
    const p = fetchJson(`data/tiles/${key}.json?v=${encodeURIComponent(INDEX.built)}`).then((tile) => {
      const places = tile.places.map(([lat, lon, ci, name, oh]) => ({ lat, lon, cat: CATEGORIES[ci], name, hours: parseWeek(oh) }));
      return tile.chargers.map((c) => ({
        ...c,
        nearby: c.near.map(([pi, dist]) => ({ ...places[pi], dist })),
      }));
    });
    p.catch(() => tileCache.delete(key)); // allow retry after a network error
    tileCache.set(key, p);
  }
  return tileCache.get(key);
}

/** All chargers within `radius` metres of `origin`, loading only the tiles that overlap. */
async function chargersNear(origin, radius) {
  const deg = INDEX.tileDeg;
  const dLat = radius / 111320;
  const dLon = radius / (111320 * Math.cos(origin.lat * Math.PI / 180));
  const keys = [];
  for (let i = Math.floor((origin.lat - dLat) / deg); i <= Math.floor((origin.lat + dLat) / deg); i++) {
    for (let j = Math.floor((origin.lon - dLon) / deg); j <= Math.floor((origin.lon + dLon) / deg); j++) {
      if (INDEX.tiles[`${i}_${j}`]) keys.push(`${i}_${j}`);
    }
  }
  const tiles = await Promise.all(keys.map(loadTile));
  return tiles.flat()
    .map((c) => ({ ...c, distFromYou: haversine(origin, c) }))
    .filter((c) => c.distFromYou <= radius);
}

async function geocode(query) {
  // UK postcodes: postcodes.io is fast and exact.
  const pc = query.replace(/\s+/g, '').toUpperCase();
  if (/^[A-Z]{1,2}\d[A-Z\d]?\d[A-Z]{2}$/.test(pc)) {
    try {
      const r = await fetchJson(`https://api.postcodes.io/postcodes/${pc}`);
      if (r.result) return { lat: r.result.latitude, lon: r.result.longitude };
    } catch { /* fall through to Nominatim */ }
  }
  const url = `https://nominatim.openstreetmap.org/search?format=jsonv2&limit=1&countrycodes=gb&q=${encodeURIComponent(query)}`;
  const data = await fetchJson(url);
  if (!data.length) throw new Error(`Couldn't find "${query}" in the UK`);
  return { lat: parseFloat(data[0].lat), lon: parseFloat(data[0].lon) };
}

// ---------------------------------------------------------------------------
// Journeys
// ---------------------------------------------------------------------------
// Free OSRM driving-route servers (no key). Tried in order.
const ROUTERS = [
  'https://routing.openstreetmap.de/routed-car/route/v1/driving',
  'https://router.project-osrm.org/route/v1/driving',
];
const ROUTE_SAMPLE_M = 400;           // check chargers against a point every ~400 m of the route

/** Driving route as { coords: [[lat, lon], …], distM, durS }. */
async function getRoute(a, b) {
  let lastErr;
  for (const base of ROUTERS) {
    try {
      const r = await fetchJson(`${base}/${a.lon},${a.lat};${b.lon},${b.lat}?overview=full&geometries=geojson`);
      if (r.code !== 'Ok' || !r.routes?.length) throw new Error(r.message || 'no route');
      const rt = r.routes[0];
      return { coords: rt.geometry.coordinates.map(([lon, lat]) => [lat, lon]), distM: rt.distance, durS: rt.duration };
    } catch (e) {
      lastErr = e;
    }
  }
  throw new Error(`Couldn't plan a driving route between those places (${lastErr.message}).`);
}

/** Points roughly every ROUTE_SAMPLE_M along the route, each with its distance from the start. */
function sampleRoute(coords) {
  const out = [{ lat: coords[0][0], lon: coords[0][1], m: 0 }];
  let total = 0, sinceLast = 0;
  for (let i = 1; i < coords.length; i++) {
    const a = { lat: coords[i - 1][0], lon: coords[i - 1][1] };
    const b = { lat: coords[i][0], lon: coords[i][1] };
    const d = haversine(a, b);
    total += d;
    sinceLast += d;
    if (sinceLast >= ROUTE_SAMPLE_M || i === coords.length - 1) {
      out.push({ ...b, m: total });
      sinceLast = 0;
    }
  }
  return out;
}

/** Chargers within `corridorM` of the route, each with offRouteM and alongM (distance into the journey). */
async function chargersAlongRoute(samples, corridorM) {
  const deg = INDEX.tileDeg;
  const pad = corridorM / 111320 * 1.7; // generous in longitude at UK latitudes
  const keys = new Set();
  for (const s of samples) {
    for (let i = Math.floor((s.lat - pad) / deg); i <= Math.floor((s.lat + pad) / deg); i++) {
      for (let j = Math.floor((s.lon - pad) / deg); j <= Math.floor((s.lon + pad) / deg); j++) {
        if (INDEX.tiles[`${i}_${j}`]) keys.add(`${i}_${j}`);
      }
    }
  }
  const tiles = await Promise.all([...keys].map(loadTile));

  // Bucket route samples on a grid so each charger only checks the route points near it.
  const CELL = 0.05; // degrees (~5.5 km north-south)
  const cellKey = (lat, lon) => `${Math.floor(lat / CELL)}:${Math.floor(lon / CELL)}`;
  const grid = new Map();
  for (const s of samples) {
    const k = cellKey(s.lat, s.lon);
    if (!grid.has(k)) grid.set(k, []);
    grid.get(k).push(s);
  }
  const reach = Math.ceil(corridorM / 111320 / CELL * 1.7) + 1;

  const out = [];
  for (const c of tiles.flat()) {
    const ci = Math.floor(c.lat / CELL), cj = Math.floor(c.lon / CELL);
    let best = null, bestD = Infinity;
    for (let di = -reach; di <= reach; di++) {
      for (let dj = -reach; dj <= reach; dj++) {
        for (const s of grid.get(`${ci + di}:${cj + dj}`) || []) {
          const d = haversine(c, s);
          if (d < bestD) { bestD = d; best = s; }
        }
      }
    }
    if (best && bestD <= corridorM) out.push({ ...c, offRouteM: bestD, alongM: best.m });
  }
  return out;
}

function formatDuration(s) {
  const mins = Math.round(s / 60);
  if (mins < 60) return `${mins} min`;
  const h = Math.floor(mins / 60), m = mins % 60;
  return m ? `${h} h ${m} min` : `${h} h`;
}

// ---------------------------------------------------------------------------
// Ranking
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// Opening hours (from OpenStreetMap, turned into a weekly timetable by scripts/opening_hours.py)
// Times are minutes since Monday 00:00, UK time.
// ---------------------------------------------------------------------------
const DAY_MIN = 1440;

/** "420-1080|…" (7 days, Monday first) -> [[ [420, 1080] ], …]; null when hours aren't known. */
function parseWeek(text) {
  if (!text) return null;
  const days = text.split('|');
  if (days.length !== 7) return null;
  return days.map((d) => (d ? d.split(',').map((r) => r.split('-').map(Number)) : []));
}

/** Now in UK time, as minutes since Monday 00:00 (the hours are UK local time, whatever the device clock says). */
function ukNow() {
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-GB', {
    timeZone: 'Europe/London', weekday: 'short', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
  }).formatToParts(new Date()).map((x) => [x.type, x.value]));
  const day = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].indexOf(parts.weekday);
  return day * DAY_MIN + Number(parts.hour) * 60 + Number(parts.minute);
}

/** Minutes a place is open between `from` and `from + len` (the window may run past midnight or Sunday). */
function openMinutes(week, from, len) {
  let total = 0;
  for (let d = Math.floor(from / DAY_MIN); d <= Math.floor((from + len) / DAY_MIN); d++) {
    for (const [a, b] of week[((d % 7) + 7) % 7]) {
      const lo = Math.max(from, d * DAY_MIN + a), hi = Math.min(from + len, d * DAY_MIN + b);
      if (hi > lo) total += hi - lo;
    }
  }
  return total;
}

/** If open at `at`, when it next closes (following opening past midnight); Infinity if it never does. */
function closingTime(week, at) {
  let t = at;
  for (let guard = 0; guard < 8; guard++) {
    const d = Math.floor(t / DAY_MIN), m = t - d * DAY_MIN;
    const span = week[((d % 7) + 7) % 7].find(([a, b]) => a <= m && m < b);
    if (!span) return t === at ? null : t;
    t = d * DAY_MIN + span[1];
    if (span[1] < DAY_MIN) return t;
  }
  return Infinity;
}

/** Next opening time after `at`, within a week. */
function openingTime(week, at) {
  for (let d = Math.floor(at / DAY_MIN); d <= Math.floor(at / DAY_MIN) + 7; d++) {
    for (const [a] of week[((d % 7) + 7) % 7]) {
      if (d * DAY_MIN + a >= at) return d * DAY_MIN + a;
    }
  }
  return null;
}

const clock = (t) => {
  const m = ((t % DAY_MIN) + DAY_MIN) % DAY_MIN;
  return `${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;
};

/**
 * Can you use this place during a stop from `arrival` for `dwell` minutes? A place counts if it's open for
 * at least the first half-hour's worth of the stop (or the whole stop, if shorter). Unknown hours count.
 * label: "open till 18:00", "closes soon (17:30)", "opens 10:00", "open 24 hours"; soon: closes during the stop.
 */
function hoursDuringStop(week, arrival, dwell) {
  if (!week) return { known: false, usable: true, label: '' };
  const need = Math.min(dwell, 30);
  const usable = openMinutes(week, arrival, dwell) >= need;
  const closes = closingTime(week, arrival);
  if (closes === Infinity) return { known: true, usable, label: 'open 24 hours' };
  if (closes != null) {
    const soon = closes < arrival + dwell;
    return { known: true, usable, soon, label: soon ? `closes ${clock(closes)}` : `open till ${clock(closes)}` };
  }
  const opens = openingTime(week, arrival);
  return { known: true, usable, label: usable && opens != null ? `opens ${clock(opens)}` : 'closed' };
}

/**
 * Each charger needs `detourM`: how far out of your way it is (distance from you, or there-and-back
 * off the route). `detourScale` sets how hard detours are penalised.
 */
function rankChargers(chargers, opts) {
  const { walkM, dwell, selectedKeys, speeds, groups, needToilets, detourScale } = opts;
  const scored = [];

  for (const ch of chargers) {
    const m = matchCharger(ch, speeds, groups);
    if (!m) continue;

    const nearby = ch.nearby.filter((p) => p.dist <= walkM).sort((a, b) => a.dist - b.dist);
    const hasToilets = ch.wc || nearby.some((p) => p.cat.key === 'toilets');
    if (needToilets && !hasToilets) continue;

    // When you'd be there: now near a place; on a journey, now plus the drive to this charger.
    const arrival = (opts.now ?? ukNow()) + Math.round(ch.arrivalOffsetMin || 0);
    let closedLeftOut = 0;
    const activities = nearby
      .filter((p) => selectedKeys.has(p.cat.key))
      .map((p) => ({ ...p, hrs: hoursDuringStop(p.hours, arrival, dwell) }))
      .filter((p) => p.hrs.usable || (closedLeftOut++, false));
    if (!activities.length) continue;

    // Closer places count more, named places count more, a mix of categories counts more,
    // activities that don't suit the stop length count less, with diminishing returns per category.
    const perCat = {};
    let score = 0;
    for (const p of activities) {
      const n = (perCat[p.cat.key] = (perCat[p.cat.key] || 0) + 1);
      const closeness = 1 - p.dist / walkM;
      const fit = dwell >= p.cat.minDwell ? 1 : 0.35;
      const known = p.hrs.known ? 1 : 0.9; // a place known to be open beats one with unknown hours
      score += (0.4 + closeness) * (p.name ? 1 : 0.5) * fit * known / Math.sqrt(n);
    }
    score *= 1 + 0.25 * (Object.keys(perCat).length - 1);
    score /= 1 + ch.detourM / detourScale;
    // How much charge you'd get in the stop matters too: a slow charger on a short stop adds little range.
    // Full credit at 20 kWh or more (~70 miles); unknown speed gets a middling score.
    const kwh = m.effKw ? m.effKw * dwell / 60 : null;
    score *= kwh == null ? 0.8 : 0.55 + 0.45 * Math.min(1, kwh / 20);

    scored.push({ ...ch, ...m, activities, perCat, hasToilets, score, closedLeftOut, arrival });
  }

  return scored.sort((a, b) => b.score - a.score);
}

// ---------------------------------------------------------------------------
// Map + UI
// ---------------------------------------------------------------------------
// The map loads asynchronously: Google Maps when configured, otherwise the free Esri map (see mapview.js).
let mapView = null;
// Which colour scale the dots use depends on how dark the map underneath is.
const colours = () => SPEED_COLOURS[mapView?.isDark() ? 'dark' : 'light'];
const routeColour = () => (mapView?.isDark() ? '#e2e8f0' : '#334155');

let mode = 'near';                    // 'near' = around a place, 'route' = along a journey
let currentOrigin = null;             // near mode: where you are
let fromPoint = null;                 // route mode: start, when set from "My location"
let lastRoute = null;                 // route mode: { coords, distM, durS }
let results = [];                     // every matching charger, in the current sort order
let shownCount = 0;                   // how many are listed (and drawn as numbered pins) so far
let activeIndex = -1;                 // the result whose card/pin is selected
let pins = [];                        // "you" / start / end markers currently shown
let lastWalkM = 0;
let lastDwell = 0;

function renderLegend() {
  if (!mapView) return;
  const c = colours();
  mapView.setLegend(SPEED_BANDS.map((b) =>
    `<span title="${b.range}"><span class="swatch" style="background:${c[b.key]}"></span>${b.label}</span>`).join(''));
}

/** Draw everything currently shown onto the map (after a style change, or when a fallback map replaces it). */
function redrawMap() {
  if (!mapView) return;
  mapView.setRoute(lastRoute ? lastRoute.coords : null, routeColour());
  mapView.setPins(pins);
  renderMap();
  if (activeIndex >= 0 && results[activeIndex]) showFocus(results[activeIndex]);
}

function attachMapView(view) {
  mapView = view;
  document.body.dataset.map = view.provider;
  mapView.onStyleChange(() => {
    renderLegend();
    if ($('speeds').children.length) renderSpeedChips(true);
    redrawMap();
    if (results.length) renderResults(lastDwell, false); // card colours follow the map's scale
  });
  renderLegend();
  if ($('speeds').children.length) renderSpeedChips(true);
  redrawMap();
}

createMapView($('map'), (fallback) => {
  attachMapView(fallback);
  if (results.length) renderResults(lastDwell, true);
}).then(attachMapView);

const STOP_LABELS = { 20: '20 min stop', 45: '45 min stop', 90: '1½ hour stop', 180: '3+ hour stop' };

function renderChips() {
  $('activities').innerHTML = ACTIVITIES.map((c, i) => `
    <label class="chip"><input type="checkbox" value="${c.key}" ${i < 2 ? 'checked' : ''}>
    <span>${c.emoji} ${escapeHtml(c.label)}</span></label>`).join('');
  renderSpeedChips(false);
  $('connectors').innerHTML = CONNECTOR_GROUPS.map((g) => `
    <label class="chip"><input type="checkbox" value="${g.key}"><span>${escapeHtml(g.label)}</span></label>`).join('');
}

/** Speed chips carry the same colour swatches as the map. keepState = keep current ticks (on a map-style change). */
function renderSpeedChips(keepState) {
  const ticked = keepState ? checkedValues('speeds') : new Set(SPEED_BANDS.map((b) => b.key));
  const c = colours();
  $('speeds').innerHTML = SPEED_BANDS.map((b) => `
    <label class="chip" title="${b.range}"><input type="checkbox" value="${b.key}" ${ticked.has(b.key) ? 'checked' : ''}>
    <span><span class="swatch" style="background:${c[b.key]}"></span>${b.label}</span></label>`).join('');
}

const checkedValues = (id) => new Set([...document.querySelectorAll(`#${id} input:checked`)].map((el) => el.value));
function setSpeeds(keys) {
  document.querySelectorAll('#speeds input').forEach((el) => { el.checked = keys.has(el.value); });
}

/** kind: true = error, 'loading' = in progress, otherwise a plain note. */
function setStatus(msg, kind) {
  $('status').textContent = msg;
  $('status').className = kind === true ? 'error' : (kind || '');
}

/** Filters badge: how many filters differ from the defaults for this mode, and what they are. */
function updateFilterBadge() {
  const defaults = mode === 'route' ? JOURNEY_SPEEDS : new Set(SPEED_BANDS.map((b) => b.key));
  const sp = checkedValues('speeds');
  const cx = checkedValues('connectors');
  const sameSpeeds = sp.size === defaults.size && [...defaults].every((k) => sp.has(k));
  const parts = [];
  if (!sameSpeeds) parts.push(SPEED_BANDS.filter((b) => sp.has(b.key)).map((b) => b.label).join(', ') || 'No speeds');
  if (cx.size) parts.push(CONNECTOR_GROUPS.filter((g) => cx.has(g.key)).map((g) => g.label).join(', '));
  if ($('toilets').checked) parts.push('Toilets');
  if (mode === 'near' && $('radius').value !== '10000') parts.push(`Within ${+$('radius').value / 1000} km`);
  if (mode === 'route' && $('corridor').value !== '3000') parts.push(`${+$('corridor').value / 1000} km detour`);
  $('filter-count').hidden = !parts.length;
  $('filter-count').textContent = parts.length;
  $('filter-hint').textContent = parts.length ? parts.join(' · ') : (mode === 'route' ? 'Rapid & ultra-rapid' : 'All speeds & connectors');
}

const chargerTitle = (ch) => ch.name || 'EV charger';

/** Dark or light text, whichever reads on a marker colour. */
function inkFor(hex) {
  const n = parseInt(hex.slice(1), 16);
  const lin = [n >> 16, (n >> 8) & 255, n & 255].map((v) => {
    v /= 255;
    return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2] > 0.3 ? '#0b1a33' : '#ffffff';
}

/** Listed results are numbered pins (matching the cards); the rest are small dots. Colour = speed. */
function renderMap() {
  if (!mapView) return;
  const c = colours();
  mapView.setResults(results.map((ch, i) => {
    const fill = c[ch.band];
    const listed = i < shownCount;
    return {
      lat: ch.lat,
      lon: ch.lon,
      colour: fill,
      ink: inkFor(fill),
      label: listed ? i + 1 : null,
      active: i === activeIndex,
      title: listed
        ? `${i + 1}. ${chargerTitle(ch)}`
        : `${chargerTitle(ch)} · ${ch.effKw ? `${ch.effKw} kW` : 'speed unknown'}`,
    };
  }), focusCharger);
}

function showFocus(ch) {
  mapView?.showFocus(ch, lastWalkM, ch.activities.map((p) => ({
    lat: p.lat, lon: p.lon, emoji: p.cat.emoji, title: `${p.name || p.cat.label} · ${walkMins(p.dist)} min walk`,
  })));
}

/** Short price for a tag, e.g. "£0.59/kWh; other tariffs available" -> "£0.59/kWh". */
function shortCost(cost) {
  const first = cost.split(/[;,(]/)[0].trim();
  return first.length > 26 ? `${first.slice(0, 24)}…` : first;
}

function cardHtml(ch, i, dwell) {
  const fill = colours()[ch.band];
  const band = SPEED_BANDS.find((b) => b.key === ch.band);
  const kwh = ch.effKw ? Math.round(ch.effKw * dwell / 60) : null;
  const slow = ch.effKw && ch.effKw < 22 && dwell <= 60;
  const dist = mode === 'route'
    ? `${Math.round(ch.alongM / 1000)} km in`
    : `${(ch.distFromYou / 1000).toFixed(1)} km`;
  const sub = [ch.op, ch.pts ? `${ch.pts} ${ch.pts === 1 ? 'charger' : 'chargers'}` : null].filter(Boolean).join(' · ');
  const journey = mode === 'route'
    ? `<p class="journey">About ${formatDuration(lastRoute.durS * ch.alongM / lastRoute.distM)} into the drive · ${(ch.offRouteM / 1000).toFixed(1)} km off route</p>`
    : '';

  const tags = [
    `<span class="tag" title="${band.range}"><span class="swatch" style="background:${fill}"></span><strong>${band.label}</strong>${ch.effKw ? ` ${ch.effKw} kW` : ''}</span>`,
    liveTag(ch.live),
    ch.fee === 'no' ? '<span class="tag">Free</span>'
      : ch.cost ? `<span class="tag" title="${escapeHtml(ch.cost)}">${escapeHtml(shortCost(ch.cost))}</span>` : '',
    ch.acc === 'customers' ? '<span class="tag">Customers only</span>' : '',
    ch.mem ? '<span class="tag" title="Membership or the operator\'s app needed">App or membership</span>' : '',
  ].filter(Boolean).join('');

  // Connectors you can use (after the connector filter), each with its own power where known.
  const plugs = ch.usable.map(([n, kw]) => (kw ? `${n} ${kw} kW` : n)).join(' · ');
  const detail = [plugs, kwh ? `up to ~${kwh} kWh in ${dwell} min` : null].filter(Boolean).join(' · ');

  const named = ch.activities.filter((p) => p.name);
  const shown = named.slice(0, 3);
  const cap = INDEX.perCatCap;
  const counts = Object.entries(ch.perCat)
    .map(([k, n]) => `${CATEGORIES.find((x) => x.key === k).emoji} ${n >= cap ? `${cap}+` : n}`)
    .join(' ') + (ch.hasToilets ? ' 🚻' : '');
  const places = shown.map((p) =>
    `<li class="place" title="${escapeHtml(p.cat.label)}">${p.cat.emoji} <b>${escapeHtml(p.name)}</b> <span>${walkMins(p.dist)} min</span>`
    + `${p.hrs.label ? `<span class="hrs${p.hrs.soon ? ' soon' : ''}">· ${escapeHtml(p.hrs.label)}</span>` : ''}</li>`).join('')
    + `<li class="place more" title="Places within your walk, by type">${counts}</li>`;

  const sourceLink = ch.src === 'ocm'
    ? `https://openchargemap.org/site/poi/details/${ch.id.slice(3)}`
    : `https://www.openstreetmap.org/${{ n: 'node', w: 'way', r: 'relation' }[ch.id[0]]}/${ch.id.slice(1)}`;

  return `
    <div class="card-top">
      <span class="rank" style="background:${fill};color:${inkFor(fill)}">${i + 1}</span>
      <div class="card-title">
        <h3>${escapeHtml(chargerTitle(ch))}</h3>
        ${sub ? `<p>${escapeHtml(sub)}</p>` : ''}
      </div>
      <span class="dist">${dist}</span>
    </div>
    ${journey}
    <div class="tags">${tags}</div>
    ${detail ? `<p class="detail">${escapeHtml(detail)}</p>` : ''}
    ${slow ? '<p class="warn">Slow charger: you won\'t add much range in this stop.</p>' : ''}
    <ul class="places">${places}</ul>
    <div class="card-actions">
      <a href="https://www.google.com/maps/dir/?api=1&destination=${ch.lat},${ch.lon}" target="_blank" rel="noopener">Directions ↗</a>
      <a href="${sourceLink}" target="_blank" rel="noopener">Charger details ↗</a>
    </div>`;
}

function renderResults(dwell, fit = true) {
  mapView?.clearFocus();
  const list = $('results');
  list.innerHTML = '';

  results.slice(0, shownCount).forEach((ch, i) => {
    const li = document.createElement('li');
    li.className = `card${i === activeIndex ? ' active' : ''}`;
    li.innerHTML = cardHtml(ch, i, dwell);
    li.addEventListener('click', (e) => { if (!e.target.closest('a')) focusCharger(i); });
    list.appendChild(li);
  });

  // Fetch live status for the listed chargers, then redraw just once if any matched.
  const listed = results.slice(0, shownCount);
  if (listed.some((c) => c.live === undefined)) {
    attachLive(listed.filter((c) => c.live === undefined)).then(() => {
      if (listed.some((c) => c.live) && results[0] === listed[0]) renderResults(dwell, false);
    });
  }

  $('results-head').hidden = !results.length;
  $('count').innerHTML = `${results.length} ${results.length === 1 ? 'charger' : 'chargers'} <span>· ${mode === 'route' && $('sort').value === 'journey' ? 'in journey order' : 'best first'}</span>`;
  const more = $('more');
  const left = results.length - shownCount;
  more.hidden = left <= 0;
  more.textContent = `Show ${Math.min(PAGE_SIZE, left)} more (${left} left)`;

  renderMap();
  if (!fit || !mapView) return;
  if (mode === 'route' && lastRoute) {
    mapView.fitPoints(lastRoute.coords, { maxZoom: 15 });
  } else if (results.length) {
    // Frame the best few, not every match, so the top results are readable.
    mapView.fitPoints([...results.slice(0, 10).map((c) => [c.lat, c.lon]), [currentOrigin.lat, currentOrigin.lon]], { maxZoom: 15 });
  }
}

function applySort() {
  const by = mode === 'route' ? $('sort').value : 'best';
  results.sort(by === 'journey' ? (a, b) => a.alongM - b.alongM : (a, b) => b.score - a.score);
}

function focusCharger(i) {
  if (i >= shownCount) {               // clicked a small dot: extend the list down to it
    shownCount = Math.ceil((i + 1) / PAGE_SIZE) * PAGE_SIZE;
    renderResults(lastDwell, false);
  }
  activeIndex = i;
  const ch = results[i];
  const cards = document.querySelectorAll('.card');
  cards.forEach((el, j) => el.classList.toggle('active', i === j));
  cards[i].scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  if (!mapView) return;
  mapView.setActive(i);
  showFocus(ch);
  mapView.setView(ch.lat, ch.lon, 16);
}

function setOrigin(origin) {
  currentOrigin = origin;
  pins = [{ lat: origin.lat, lon: origin.lon, kind: 'you', title: 'You' }];
  mapView?.setPins(pins);
}

/** After a search: fold the form into a one-line summary so the results get the space. */
function showSummary(title, detail) {
  $('summary-text').innerHTML = `<strong>${escapeHtml(title)}</strong><span>${escapeHtml(detail)}</span>`;
  $('summary').hidden = false;
  $('search').hidden = true;
}
function showForm() {
  $('summary').hidden = true;
  $('search').hidden = false;
  $('panel').scrollTo({ top: 0, behavior: 'smooth' });
  window.scrollTo({ top: 0, behavior: 'smooth' });
}

let speedsBeforeRoute = null;
const JOURNEY_SPEEDS = new Set(['rapid', 'ultra']);

function setMode(m) {
  if (m === mode) return;
  // On a journey you need range, so default to rapid and ultra-rapid; restore the old choice on the way back.
  if (m === 'route') {
    speedsBeforeRoute = checkedValues('speeds');
    setSpeeds(JOURNEY_SPEEDS);
  } else if (speedsBeforeRoute) {
    setSpeeds(speedsBeforeRoute);
  }
  mode = m;
  $('mode-near').setAttribute('aria-selected', String(m === 'near'));
  $('mode-route').setAttribute('aria-selected', String(m === 'route'));
  $('near-fields').hidden = m !== 'near';
  $('radius-field').hidden = m !== 'near';
  $('route-fields').hidden = m !== 'route';
  $('corridor-field').hidden = m !== 'route';
  $('sort-field').hidden = true;     // shown once there are journey results
  // Clear the other mode's results so the map never mixes the two.
  results = [];
  shownCount = 0;
  activeIndex = -1;
  lastRoute = null;
  pins = [];
  redrawMap();
  mapView?.clearFocus();
  $('results').innerHTML = '';
  $('results-head').hidden = true;
  $('more').hidden = true;
  setStatus('');
  updateFilterBadge();
  if (m === 'near' && currentOrigin) setOrigin(currentOrigin);
}

async function search(e) {
  e?.preventDefault();
  if (!INDEX) return setStatus('No charger data found. Build it first: python3 scripts/build_data.py <file.osm.pbf> data', true);

  const selectedKeys = new Set([...document.querySelectorAll('#activities input:checked')].map((el) => el.value));
  if (!selectedKeys.size) return setStatus('Pick at least one thing to do while you charge.', true);

  const dwell = +$('dwell').value;
  const walkM = walkRadiusMeters(dwell);
  const speeds = checkedValues('speeds');
  if (!speeds.size) {
    $('filters').open = true;
    return setStatus('Pick at least one charger speed in Filters.', true);
  }
  const filters = { walkM, dwell, selectedKeys, speeds, groups: checkedValues('connectors'), needToilets: $('toilets').checked };
  const labels = ACTIVITIES.filter((c) => selectedKeys.has(c.key)).map((c) => c.label.toLowerCase()).join(', ');
  $('go').disabled = true;
  activeIndex = -1;

  try {
    if (mode === 'route') {
      await searchRoute(filters, labels);
    } else {
      await searchNear(filters, labels);
    }
  } catch (err) {
    setStatus(err.message, true);
  } finally {
    $('go').disabled = false;
  }
}

async function searchNear(filters, labels) {
  const placeText = $('place').value.trim();
  if (placeText && placeText !== 'My location') {
    setStatus('Finding place…', 'loading');
    setOrigin(await geocode(placeText));
  }
  if (!currentOrigin) throw new Error('Enter a place, or use the location button to search around you.');

  setStatus('Loading chargers…', 'loading');
  const chargers = (await chargersNear(currentOrigin, +$('radius').value))
    .map((c) => ({ ...c, detourM: c.distFromYou }));
  results = rankChargers(chargers, { ...filters, detourScale: 20000 }); // gentle penalty for distance from you
  lastWalkM = filters.walkM;
  lastDwell = filters.dwell;
  shownCount = PAGE_SIZE;
  renderResults(filters.dwell);

  const walk = walkMins(filters.walkM);
  if (results.length) {
    showSummary(placeText || 'Your location', `${STOP_LABELS[filters.dwell]} · ${labels}`);
    setStatus(`With ${labels} within a ${walk}-minute walk. Every match is on the map.`);
  } else {
    setStatus(chargers.length
      ? `${chargers.length} chargers nearby, but none with ${labels} within a ${walk}-minute walk. Try a longer stop, more activities or fewer filters.`
      : 'No chargers found in this area. Try a bigger search area in Filters.');
  }
}

async function searchRoute(filters, labels) {
  const fromText = $('from').value.trim();
  const toText = $('to').value.trim();
  if (!fromText && !fromPoint) throw new Error('Enter where you\'re starting from, or use the location button.');
  if (!toText) throw new Error('Enter where you\'re going.');

  setStatus('Finding places…', 'loading');
  const [from, to] = await Promise.all([
    fromPoint && fromText === 'My location' ? fromPoint : geocode(fromText),
    geocode(toText),
  ]);

  setStatus('Planning the route…', 'loading');
  lastRoute = await getRoute(from, to);
  pins = [
    { lat: from.lat, lon: from.lon, kind: 'A', title: 'Start' },
    { lat: to.lat, lon: to.lon, kind: 'B', title: 'Destination' },
  ];
  mapView?.setRoute(lastRoute.coords, routeColour());
  mapView?.setPins(pins);

  setStatus('Loading chargers along the route…', 'loading');
  const corridorM = +$('corridor').value;
  // Only the part of the journey where you want to stop (as fractions of the route's length).
  const [startFrac, endFrac] = $('stop-at').value.split('-').map(Number);
  const fromM = startFrac * lastRoute.distM, toM = endFrac * lastRoute.distM;
  const stopWhen = $('stop-at').selectedOptions[0].textContent.toLowerCase();
  const chargers = (await chargersAlongRoute(sampleRoute(lastRoute.coords), corridorM))
    .filter((c) => c.alongM >= fromM && c.alongM <= toM)
    // there and back; and when you'd get there, so opening hours are checked for your arrival time
    .map((c) => ({ ...c, detourM: 2 * c.offRouteM, arrivalOffsetMin: lastRoute.durS * c.alongM / lastRoute.distM / 60 }));
  results = rankChargers(chargers, { ...filters, detourScale: 4000 }); // detours matter more on a journey
  applySort();
  lastWalkM = filters.walkM;
  lastDwell = filters.dwell;
  shownCount = PAGE_SIZE;
  $('sort-field').hidden = !results.length;
  renderResults(filters.dwell);

  const trip = `${Math.round(lastRoute.distM / 1000)} km, about ${formatDuration(lastRoute.durS)}`;
  const span = endFrac - startFrac < 1 ? ` (${Math.round(fromM / 1000)}–${Math.round(toM / 1000)} km in)` : '';
  if (results.length) {
    showSummary(`${fromText || 'My location'} → ${toText}`, `${trip} · stopping ${stopWhen} · ${STOP_LABELS[filters.dwell]}`);
    setStatus(`Stops ${stopWhen}${span}, within ${corridorM / 1000} km of the route, with ${labels} nearby.`);
  } else {
    setStatus(chargers.length
      ? `Your route is ${trip}. ${chargers.length} chargers ${stopWhen}${span}, but none match. Try a longer stop, more activities, a wider detour or fewer filters.`
      : `Your route is ${trip}. No chargers within ${corridorM / 1000} km of it ${stopWhen}${span}. Try a wider detour or a different stopping point.`);
  }
}

$('locate').addEventListener('click', () => {
  if (!navigator.geolocation) return setStatus('Location is not available in this browser.', true);
  setStatus('Getting your location…', 'loading');
  navigator.geolocation.getCurrentPosition(
    (pos) => {
      setOrigin({ lat: pos.coords.latitude, lon: pos.coords.longitude });
      $('place').value = 'My location';
      mapView?.setView(pos.coords.latitude, pos.coords.longitude, 13);
      search();
    },
    (err) => setStatus(`Couldn't get your location: ${err.message}`, true),
    { enableHighAccuracy: false, timeout: 10000 },
  );
});
$('locate-from').addEventListener('click', () => {
  if (!navigator.geolocation) return setStatus('Location is not available in this browser.', true);
  setStatus('Getting your location…', 'loading');
  navigator.geolocation.getCurrentPosition(
    (pos) => {
      fromPoint = { lat: pos.coords.latitude, lon: pos.coords.longitude };
      $('from').value = 'My location';
      setStatus($('to').value.trim() ? '' : 'Now enter where you\'re going.');
      if ($('to').value.trim()) search();
    },
    (err) => setStatus(`Couldn't get your location: ${err.message}`, true),
    { enableHighAccuracy: false, timeout: 10000 },
  );
});
$('place').addEventListener('input', () => { if ($('place').value !== 'My location') currentOrigin = null; });
$('from').addEventListener('input', () => { if ($('from').value !== 'My location') fromPoint = null; });
$('mode-near').addEventListener('click', () => setMode('near'));
$('mode-route').addEventListener('click', () => setMode('route'));
$('sort').addEventListener('change', () => {
  applySort();
  activeIndex = -1;
  renderResults(lastDwell, false);
});
$('search').addEventListener('submit', search);
$('edit').addEventListener('click', showForm);
$('filters').addEventListener('change', updateFilterBadge);
$('more').addEventListener('click', () => {
  shownCount += PAGE_SIZE;
  renderResults(lastDwell, false);
});

loadMeta()
  .then(() => {
    renderChips();
    updateFilterBadge();
    if (INDEX) {
      const credits = (INDEX.attribution || [{ name: 'OpenStreetMap contributors', licence: 'ODbL 1.0' }])
        .map((a) => `${a.name}${a.licence ? ` (${a.licence.length > 60 ? `${a.licence.slice(0, 57)}…` : a.licence})` : ''}`);
      const built = new Date(INDEX.built.replace('Z', ':00Z'));
      $('updated').textContent = `${INDEX.chargers.toLocaleString()} UK charger sites · updated `
        + built.toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric' });
      $('sources').textContent = `Chargers: ${credits.join('; ')}. Places: OpenStreetMap contributors (ODbL 1.0). `
        + 'Live status: MFG EV Power and Clenergy EV open data (Public Charge Point Regulations 2023).';
    }
  })
  .catch((err) => setStatus(`Couldn't load the app data: ${err.message}`, true));
