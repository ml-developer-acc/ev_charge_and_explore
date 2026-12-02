/**
 * Charge & Explore live status Worker.
 *
 * Fetches charge point operators' open data feeds (published under the UK Public Charge Point
 * Regulations 2023, OCPI "locations" format), keeps one trimmed copy per minute in Cloudflare's
 * cache, and serves it to the Charge & Explore site.
 *
 *   GET /status/<feed>   -> { feed, operator, fetched, locations: [[lat, lon, free, inUse, down, unknown, updated], …] }
 *   GET /                -> list of feeds
 */

export const FEEDS = {
  mfg: {
    operator: 'MFG EV Power',
    url: 'https://opendata.motorfuelgroup.net/locations',
  },
  clenergy: {
    operator: 'Clenergy EV',
    // The operator publishes its open data under this "development" path (checked Nov 2026).
    url: 'https://api.clenergy.online/development/pcpr/locations',
  },
};

const CACHE_SECONDS = 60;

// Sites allowed to call this Worker from a browser.
const ALLOWED_ORIGINS = [
  'https://ml-developer-acc.github.io',
  'http://localhost:8000',
  'http://127.0.0.1:8000',
];

// OCPI EVSE status -> what a driver cares about.
const FREE = new Set(['AVAILABLE']);
const IN_USE = new Set(['CHARGING', 'BLOCKED', 'RESERVED']);
const DOWN = new Set(['INOPERATIVE', 'OUTOFORDER']);
const NOT_THERE = new Set(['REMOVED', 'PLANNED']); // not counted at all

/** Trim an OCPI locations response to [lat, lon, free, inUse, down, unknown, newestUpdateMs] per site. */
export function compact(body) {
  const locations = Array.isArray(body) ? body : (body && body.data) || [];
  const out = [];
  for (const loc of locations) {
    const lat = parseFloat(loc?.coordinates?.latitude);
    const lon = parseFloat(loc?.coordinates?.longitude);
    if (!Number.isFinite(lat) || !Number.isFinite(lon)) continue;
    let free = 0, inUse = 0, down = 0, unknown = 0, newest = 0;
    for (const e of loc.evses || []) {
      const s = String(e.status || 'UNKNOWN').toUpperCase();
      if (NOT_THERE.has(s)) continue;
      if (FREE.has(s)) free++;
      else if (IN_USE.has(s)) inUse++;
      else if (DOWN.has(s)) down++;
      else unknown++;
      const t = Date.parse(e.last_updated || '');
      if (t > newest) newest = t;
    }
    if (free + inUse + down + unknown === 0) continue;
    out.push([Math.round(lat * 1e5) / 1e5, Math.round(lon * 1e5) / 1e5, free, inUse, down, unknown, newest || null]);
  }
  return out;
}

function corsHeaders(request) {
  const origin = request.headers.get('Origin');
  return ALLOWED_ORIGINS.includes(origin)
    ? { 'Access-Control-Allow-Origin': origin, Vary: 'Origin' }
    : { Vary: 'Origin' };
}

function json(data, status, extra) {
  return new Response(JSON.stringify(data), {
    status,
    headers: { 'Content-Type': 'application/json; charset=utf-8', ...extra },
  });
}

async function feedStatus(name, ctx) {
  const feed = FEEDS[name];
  // One shared, trimmed copy per minute (per Cloudflare data centre).
  const cacheKey = new Request(`https://cache.internal/status/${name}`);
  const cache = caches.default;
  const hit = await cache.match(cacheKey);
  if (hit) return hit.json();

  const res = await fetch(feed.url, {
    headers: { Accept: 'application/json', 'User-Agent': 'charge-and-explore-status/1.0' },
  });
  if (!res.ok) throw new Error(`${feed.operator} feed returned HTTP ${res.status}`);
  const data = {
    feed: name,
    operator: feed.operator,
    fetched: new Date().toISOString(),
    locations: compact(await res.json()),
  };
  ctx.waitUntil(cache.put(cacheKey, new Response(JSON.stringify(data), {
    headers: { 'Content-Type': 'application/json', 'Cache-Control': `public, max-age=${CACHE_SECONDS}` },
  })));
  return data;
}

export default {
  async fetch(request, env, ctx) {
    const cors = corsHeaders(request);
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: { ...cors, 'Access-Control-Allow-Methods': 'GET' } });
    if (request.method !== 'GET') return json({ error: 'Only GET is supported' }, 405, cors);

    const path = new URL(request.url).pathname.replace(/\/+$/, '');
    if (path === '' || path === '/status') {
      return json({ feeds: Object.entries(FEEDS).map(([k, f]) => ({ feed: k, operator: f.operator, path: `/status/${k}` })) }, 200, cors);
    }
    const m = path.match(/^\/status\/([a-z0-9-]+)$/);
    if (!m || !FEEDS[m[1]]) return json({ error: 'Unknown feed' }, 404, cors);

    try {
      const data = await feedStatus(m[1], ctx);
      return json(data, 200, { ...cors, 'Cache-Control': `public, max-age=${CACHE_SECONDS}` });
    } catch (err) {
      return json({ error: err.message }, 502, cors);
    }
  },
};
