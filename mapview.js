'use strict';

/*
 * Map views for Charge & Explore.
 *
 * The app talks to the map only through the small interface below, so the map provider can change
 * without touching the rest of the app. Two implementations:
 *   - Google Maps (used when window.CE_CONFIG has a key and Map ID; added by the site build)
 *   - Leaflet with Esri tiles (free; the fallback, and what runs locally without a key)
 *
 * Interface (both return an object with these methods):
 *   isDark()                         true when the map underneath is dark (dark scheme or satellite)
 *   onStyleChange(fn)                called when the viewer switches map style
 *   setLegend(html)                  speed key content
 *   setRoute(coords|null, colour)    journey line; coords = [[lat, lon], …]
 *   setPins(pins)                    "you" / start / end markers: [{ lat, lon, kind: 'you'|'A'|'B', title }]
 *   setResults(items, onClick)       items = [{ lat, lon, colour, ink, label|null, title, active }]; label = numbered pin
 *   setActive(i)                     highlight result i's pin
 *   showFocus(center, radiusM, pois) walk circle + place markers: pois = [{ lat, lon, emoji, title }]
 *   clearFocus()
 *   fitPoints(points, { maxZoom })   points = [[lat, lon], …]
 *   setView(lat, lon, zoom)
 *   destroy()
 */

const MAP_HOME = { lat: 54.5, lon: -3, zoom: 6 };
const isTouchScreen = () => !!window.matchMedia?.('(pointer: coarse)').matches;
const isPhoneWidth = () => !!window.matchMedia?.('(max-width: 760px)').matches;
const prefersDarkScheme = () => !!window.matchMedia?.('(prefers-color-scheme: dark)').matches;

// Leaflet tooltips are HTML; titles arrive as plain text.
const escText = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

function pinHtml(item) {
  return `<div class="pin${item.active ? ' active' : ''}" style="background:${item.colour};color:${item.ink}">${item.label}</div>`;
}
function endpointHtml(p) {
  return p.kind === 'you' ? '<div class="you"></div>' : `<div class="endpoint">${p.kind}</div>`;
}

// ---------------------------------------------------------------------------
// Leaflet + Esri
// ---------------------------------------------------------------------------
function createLeafletView(el) {
  const map = L.map(el, { preferCanvas: true, zoomControl: !isTouchScreen() }).setView([MAP_HOME.lat, MAP_HOME.lon], MAP_HOME.zoom);
  map.attributionControl.setPrefix('<a href="https://leafletjs.com">Leaflet</a>');

  // Esri tiles (no key needed). The grey "Canvas" styles carry no labels, so each is paired with its label layer.
  const OSM_CREDIT = '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>';
  const ESRI_CREDIT = 'Powered by <a href="https://www.esri.com">Esri</a> · Esri, HERE, Garmin, ' + OSM_CREDIT;
  const esri = (service, opts = {}) => L.tileLayer(
    `https://server.arcgisonline.com/ArcGIS/rest/services/${service}/MapServer/tile/{z}/{y}/{x}`,
    { maxZoom: 19, maxNativeZoom: 19, attribution: ESRI_CREDIT, ...opts },
  );
  const baseMaps = {
    'Light grey': L.layerGroup([
      esri('Canvas/World_Light_Gray_Base', { maxNativeZoom: 16 }),
      esri('Canvas/World_Light_Gray_Reference', { maxNativeZoom: 16 }),
    ]),
    Streets: esri('World_Street_Map'),
    'Dark grey': L.layerGroup([
      esri('Canvas/World_Dark_Gray_Base', { maxNativeZoom: 16 }),
      esri('Canvas/World_Dark_Gray_Reference', { maxNativeZoom: 16 }),
    ]),
    Satellite: L.layerGroup([
      esri('World_Imagery', { attribution: 'Imagery: Esri, Maxar, Earthstar Geographics' }),
      esri('Reference/World_Boundaries_and_Places'),
    ]),
    OpenStreetMap: L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', { maxZoom: 19, attribution: OSM_CREDIT }),
  };
  // Default: Light grey (Dark grey in dark mode). A picked style is remembered ('basemap2' key).
  let saved = null;
  try { saved = localStorage.getItem('basemap2'); } catch { /* storage blocked */ }
  let active = baseMaps[saved] ? saved : (prefersDarkScheme() ? 'Dark grey' : 'Light grey');
  baseMaps[active].addTo(map);
  L.control.layers(baseMaps, null, { position: 'topright' }).addTo(map);

  const styleListeners = [];
  map.on('baselayerchange', (e) => {
    try { localStorage.setItem('basemap2', e.name); } catch { /* ignore */ }
    active = e.name;
    styleListeners.forEach((fn) => fn());
  });

  const legend = L.control({ position: 'bottomleft' });
  legend.onAdd = () => {
    const div = L.DomUtil.create('div', 'legend');
    L.DomEvent.disableClickPropagation(div);
    return div;
  };
  legend.addTo(map);

  const routeLayer = L.layerGroup().addTo(map);
  const resultLayer = L.layerGroup().addTo(map);
  const focusLayer = L.layerGroup().addTo(map);
  const pinLayer = L.layerGroup().addTo(map);
  let pins = [];

  const divIcon = (html, size) => L.divIcon({ className: '', html, iconSize: [size, size], iconAnchor: [size / 2, size / 2] });

  return {
    provider: 'esri',
    isDark: () => active === 'Dark grey' || active === 'Satellite',
    onStyleChange: (fn) => styleListeners.push(fn),
    setLegend: (html) => { legend.getContainer().innerHTML = html; },
    setRoute(coords, colour) {
      routeLayer.clearLayers();
      if (coords) L.polyline(coords, { color: colour, weight: 5, opacity: 0.55 }).addTo(routeLayer);
    },
    setPins(list) {
      pinLayer.clearLayers();
      for (const p of list) {
        L.marker([p.lat, p.lon], { icon: divIcon(endpointHtml(p), p.kind === 'you' ? 16 : 24), keyboard: false, zIndexOffset: p.kind === 'you' ? -100 : 0 })
          .bindTooltip(escText(p.title)).addTo(pinLayer);
      }
    },
    setResults(items, onClick) {
      resultLayer.clearLayers();
      pins = [];
      // Dots first, numbered pins on top (lowest number highest).
      items.forEach((it, i) => {
        if (it.label != null) return;
        L.circleMarker([it.lat, it.lon], { radius: 5.5, color: '#ffffff', weight: 1.5, fillColor: it.colour, fillOpacity: 0.85 })
          .bindTooltip(escText(it.title)).on('click', () => onClick(i)).addTo(resultLayer);
      });
      items.forEach((it, i) => {
        if (it.label == null) return;
        pins[i] = L.marker([it.lat, it.lon], { icon: divIcon(pinHtml(it), 26), zIndexOffset: 1000 - i, keyboard: false })
          .bindTooltip(escText(it.title), { direction: 'top', offset: [0, -12] })
          .on('click', () => onClick(i))
          .addTo(resultLayer);
      });
    },
    setActive(i) {
      pins.forEach((m, j) => {
        if (!m) return;
        m.getElement()?.firstElementChild?.classList.toggle('active', i === j);
        m.setZIndexOffset(i === j ? 5000 : 1000 - j);
      });
    },
    showFocus(center, radiusM, pois) {
      focusLayer.clearLayers();
      L.circle([center.lat, center.lon], { radius: radiusM, color: '#0a7a52', weight: 1.5, dashArray: '4 6', fillOpacity: 0.06, interactive: false }).addTo(focusLayer);
      for (const p of pois) {
        L.marker([p.lat, p.lon], { icon: divIcon(`<div class="poi">${p.emoji}</div>`, 26), keyboard: false })
          .bindTooltip(escText(p.title), { direction: 'top', offset: [0, -12] }).addTo(focusLayer);
      }
    },
    clearFocus: () => focusLayer.clearLayers(),
    fitPoints(points, { maxZoom = 15 } = {}) {
      if (points.length) map.fitBounds(L.latLngBounds(points), { padding: [40, 40], maxZoom });
    },
    setView: (lat, lon, zoom) => map.setView([lat, lon], zoom),
    destroy: () => map.remove(),
  };
}

// ---------------------------------------------------------------------------
// Google Maps
// ---------------------------------------------------------------------------
function loadGoogleMaps(key, onAuthFailure) {
  if (window.google?.maps?.Map) return Promise.resolve(window.google.maps);
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('Google Maps took too long to load')), 15000);
    window.__ceGoogleReady = () => { clearTimeout(timer); resolve(window.google.maps); };
    // Google calls this when the key is wrong, not allowed on this site, or billing is off.
    window.gm_authFailure = () => { clearTimeout(timer); onAuthFailure(); reject(new Error('Google Maps rejected the key')); };
    const s = document.createElement('script');
    s.src = `https://maps.googleapis.com/maps/api/js?key=${encodeURIComponent(key)}&v=weekly&libraries=marker&loading=async&callback=__ceGoogleReady`;
    s.async = true;
    s.onerror = () => { clearTimeout(timer); reject(new Error('Google Maps failed to load')); };
    document.head.appendChild(s);
  });
}

function createGoogleView(el, gm, mapId) {
  const opts = {
    center: { lat: MAP_HOME.lat, lng: MAP_HOME.lon },
    zoom: MAP_HOME.zoom,
    mapId,
    clickableIcons: false,
    gestureHandling: 'greedy',
    streetViewControl: false,
    fullscreenControl: false,
    zoomControl: !isTouchScreen(),
    mapTypeControl: true,
    mapTypeControlOptions: {
      mapTypeIds: ['roadmap', 'hybrid'],
      position: gm.ControlPosition.TOP_RIGHT,
      style: gm.MapTypeControlStyle.DROPDOWN_MENU,
    },
  };
  if (gm.ColorScheme) opts.colorScheme = gm.ColorScheme.FOLLOW_SYSTEM; // dark map in dark mode
  const map = new gm.Map(el, opts);

  const styleListeners = [];
  map.addListener('maptypeid_changed', () => styleListeners.forEach((fn) => fn()));

  const legendEl = document.createElement('div');
  legendEl.className = 'legend gmap-legend';
  map.controls[isPhoneWidth() ? gm.ControlPosition.TOP_LEFT : gm.ControlPosition.LEFT_BOTTOM].push(legendEl);

  const { AdvancedMarkerElement } = gm.marker;
  // Advanced markers anchor at the bottom centre of their content; nudge round markers so they sit centred on the spot.
  const centred = (html) => {
    const wrap = document.createElement('div');
    wrap.innerHTML = html;
    wrap.style.transform = 'translateY(50%)';
    return wrap;
  };
  const marker = (lat, lon, html, extra = {}) =>
    new AdvancedMarkerElement({ map, position: { lat, lng: lon }, content: centred(html), ...extra });
  const removeAll = (list) => { list.forEach((m) => { if (m) m.map = null; }); list.length = 0; };

  let routeLine = null;
  const pinMarkers = [];
  const endpointMarkers = [];
  const focusMarkers = [];
  let focusCircle = null;
  // Small dots for unlisted matches: one Data layer is much lighter than thousands of markers.
  const dots = new gm.Data({ map });
  dots.setStyle((f) => ({
    icon: { path: gm.SymbolPath.CIRCLE, scale: 5.5, fillColor: f.getProperty('c'), fillOpacity: 0.9, strokeColor: '#ffffff', strokeWeight: 1.5 },
    title: f.getProperty('t'),
    zIndex: 1,
  }));
  let dotClick = null;
  dots.addListener('click', (e) => dotClick?.(e.feature.getProperty('i')));

  return {
    provider: 'google',
    isDark() {
      const type = map.getMapTypeId();
      return type === 'hybrid' || type === 'satellite' || prefersDarkScheme();
    },
    onStyleChange: (fn) => styleListeners.push(fn),
    setLegend: (html) => { legendEl.innerHTML = html; },
    setRoute(coords, colour) {
      if (routeLine) routeLine.setMap(null);
      routeLine = coords
        ? new gm.Polyline({ map, path: coords.map(([lat, lng]) => ({ lat, lng })), strokeColor: colour, strokeOpacity: 0.6, strokeWeight: 5, clickable: false })
        : null;
    },
    setPins(list) {
      removeAll(endpointMarkers);
      for (const p of list) endpointMarkers.push(marker(p.lat, p.lon, endpointHtml(p), { title: p.title, zIndex: p.kind === 'you' ? 1 : 3000 }));
    },
    setResults(items, onClick) {
      removeAll(pinMarkers);
      dots.forEach((f) => dots.remove(f));
      dotClick = onClick;
      items.forEach((it, i) => {
        if (it.label != null) {
          const m = marker(it.lat, it.lon, pinHtml(it), { title: it.title, zIndex: 2000 - i });
          m.addListener('click', () => onClick(i));
          pinMarkers[i] = m;
        } else {
          dots.add(new gm.Data.Feature({ geometry: new gm.Data.Point({ lat: it.lat, lng: it.lon }), properties: { c: it.colour, t: it.title, i } }));
        }
      });
    },
    setActive(i) {
      pinMarkers.forEach((m, j) => {
        if (!m) return;
        m.content.firstElementChild?.classList.toggle('active', i === j);
        m.zIndex = i === j ? 5000 : 2000 - j;
      });
    },
    showFocus(center, radiusM, pois) {
      this.clearFocus();
      focusCircle = new gm.Circle({
        map, center: { lat: center.lat, lng: center.lon }, radius: radiusM, clickable: false,
        strokeColor: '#0a7a52', strokeOpacity: 0.8, strokeWeight: 1.5, fillColor: '#0a7a52', fillOpacity: 0.06,
      });
      for (const p of pois) focusMarkers.push(marker(p.lat, p.lon, `<div class="poi">${p.emoji}</div>`, { title: p.title, zIndex: 1500 }));
    },
    clearFocus() {
      if (focusCircle) focusCircle.setMap(null);
      focusCircle = null;
      removeAll(focusMarkers);
    },
    fitPoints(points, { maxZoom = 15 } = {}) {
      if (!points.length) return;
      const b = new gm.LatLngBounds();
      points.forEach(([lat, lng]) => b.extend({ lat, lng }));
      map.fitBounds(b, 40);
      gm.event.addListenerOnce(map, 'idle', () => { if (map.getZoom() > maxZoom) map.setZoom(maxZoom); });
    },
    setView(lat, lon, zoom) {
      map.moveCamera({ center: { lat, lng: lon }, zoom });
    },
    destroy() {
      gm.event.clearInstanceListeners(map);
      el.innerHTML = '';
      el.className = '';
    },
  };
}

/**
 * Create the map: Google when configured, otherwise (or if Google fails, even later on when it
 * rejects the key) the Esri/Leaflet map. onSwitch(newView) is called if a fallback replaces the map.
 */
async function createMapView(el, onSwitch) {
  const cfg = window.CE_CONFIG || {};
  if (!cfg.googleMapsKey || !cfg.googleMapId) return createLeafletView(el);

  let view = null;
  let fellBack = false;
  const fallBack = (reason) => {
    if (fellBack) return;
    fellBack = true;
    console.warn(`Google Maps unavailable (${reason}); using the Esri map instead.`);
    if (view) {
      view.destroy();
      view = createLeafletView(el);
      onSwitch(view);
    }
  };
  try {
    const gm = await loadGoogleMaps(cfg.googleMapsKey, () => fallBack('key rejected'));
    if (fellBack) return createLeafletView(el);
    view = createGoogleView(el, gm, cfg.googleMapId);
    return view;
  } catch (err) {
    fellBack = true;
    console.warn(`Google Maps unavailable (${err.message}); using the Esri map instead.`);
    el.innerHTML = '';
    return createLeafletView(el);
  }
}
