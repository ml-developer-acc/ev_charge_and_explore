# Live status Worker

A Cloudflare Worker that gives the Charge & Explore site live charger availability.

**Address:** https://charge-and-explore-status.charge-and-explore.workers.dev

| Path | Returns |
|---|---|
| `/status` | The feeds available |
| `/status/mfg` | MFG EV Power sites |
| `/status/clenergy` | Clenergy EV sites |

Each feed is `{ feed, operator, fetched, locations }`, where every location is
`[lat, lon, free, inUse, outOfOrder, unknown, lastUpdatedMs]`.

## How it works

- Fetches each operator's open data (published under the UK Public Charge Point Regulations 2023, in the OCPI
  "locations" format), at most once a minute per Cloudflare data centre, and keeps a trimmed copy in Cloudflare's cache.
- Only answers browsers on the site's own address (and `localhost:8000` for local testing); see `ALLOWED_ORIGINS`.
- If a feed is down, that feed returns an error and the site simply shows no live line for those chargers.

## Deploying

`.github/workflows/worker.yml` deploys it on any change to this folder, or on demand from the Actions tab
("Deploy status worker" → Run workflow). It needs two repo secrets: `CLOUDFLARE_API_TOKEN` (from the
"Edit Cloudflare Workers" token template) and `CLOUDFLARE_ACCOUNT_ID`.

## Adding another network

Add its open-data `locations` URL to `FEEDS` in `src/index.js`, then add a matching entry to `LIVE_FEEDS` in the
site's `app.js` (with a pattern that matches that network's name in the charger data).
