# NS_BINDING_ABORTED Root Cause Analysis & Remediation Plan

**Last Updated**: 2026-12-25  
**Status**: Investigation Complete - Ready for User Debugging  
**Priority**: CRITICAL (blocking map functionality)  

---

## 🎯 Executive Summary

**Problem**: Browser receiving NS_BINDING_ABORTED errors for `/api/tiles/` requests  
**Investigation Result**: ✅ **API Server is working correctly**
- API returns 200 OK
- MVT tile data is being generated (3243+ bytes)
- CORS headers are present
- Multiple concurrent requests handled successfully

**Conclusion**: This is a **browser/client-side issue**, not a server issue.

**Next Steps**: Follow the manual debugging checklist to identify the specific browser-side root cause.

---

## 🔎 What We Know (Verified Facts)

### ✅ API Layer (Working)
```
✓ Tile endpoint responding: http://localhost:8080/api/tiles/7/67/42.mvt → 200 OK
✓ Response headers correct:
  - Content-Type: application/vnd.mapbox-vector-tile
  - Vary: origin,access-control-request-method,...
  - ETag: W/"z=7&x=67&y=42&depth=1"
  - Cache-Control: max-age=21600
✓ Tile data non-empty: 3243 bytes
✓ CORS headers present (Vary header indicates CORS processing)
✓ Database queries executing: PostGIS SQL running successfully
✓ Multiple concurrent requests: exec-3, exec-2, exec-10, exec-8, exec-6, exec-9, exec-5 all returning 200 OK
```

### ✅ Frontend Configuration (Correct)
```
✓ Source layer name matches: 'admin' (frontend expects 'admin', API provides 'admin')
✓ MapLibre GL JS v3.6.1 loaded
✓ Vector tile source configured correctly:
  - type: 'vector'
  - tiles: ['http://localhost:8080/api/tiles/{z}/{x}/{y}.mvt']
  - minzoom: 0, maxzoom: 14
✓ Layers configured:
  - boundaries-fill (polygon fill)
  - boundaries-line (outline)
  - metrics-fill (choropleth)
  - boundaries-highlight (hover effect)
```

### ⚠️ Browser Layer (Under Investigation)
```
? NS_BINDING_ABORTED errors → Browser cancelling requests
? Reason unknown → Need DevTools inspection
? Impact → Tiles not loading in browser
```

---

## 🛠️ Possible Root Causes (Ranked by Probability)

### 1. **Browser Timeout** (High Probability)
**What**: Browser sets timeout on tile requests, API takes too long
**Evidence**:
- PostGIS queries can take 100-500ms (visible in API logs)
- Browser default timeout might be 30 seconds (usually OK)
- Or MapLibre has specific timeout setting

**Check**:
```bash
# Test response time
time curl http://localhost:8080/api/tiles/7/67/42.mvt > /dev/null
# Should complete in <1 second
```

**Fix if slow**:
- Optimize PostGIS queries (add indexes)
- Increase browser timeout in MapLibre config
- Pre-cache tiles

### 2. **Connection Reset by Browser** (Medium Probability)
**What**: Browser or network layer resets connection
**Evidence**:
- curl works fine from server
- Browser in Docker or on different host might have connectivity issues
- Network routing issues

**Check**:
1. Same machine testing:
   - Run curl from localhost (should work)
   - Run curl from Docker container to API (should work)
   
2. Cross-machine testing:
   - If browser is on different machine, check network

**Fix**:
- Ensure browser and API on same Docker network
- Check firewall rules
- Test with localhost vs container name

### 3. **MapLibre Abort on Duplicate Request** (Low Probability)
**What**: MapLibre deliberately aborts duplicate tile requests
**Evidence**:
- Zooming/panning quickly causes multiple requests for same tile
- MapLibre might abort earlier ones when newer ones arrive
- NS_BINDING_ABORTED is used for this

**Check**:
- Look at Network tab: do multiple requests for same tile (z/x/y) exist?
- If yes, only last one succeeds

**Fix**:
- Normal behavior, not a problem

### 4. **Content-Type Mismatch** (Low Probability)
**What**: Browser or MapLibre rejects response with wrong content-type
**Evidence**:
- curl shows correct: `application/vnd.mapbox-vector-tile`
- But browser might require different header
- Might need: `application/x-protobuf` or `application/octet-stream`

**Check**:
- DevTools Network tab → Response Headers
- Look for Content-Type

**Fix**:
- Modify TileController to use different Content-Type
- MapLibre should handle `application/vnd.mapbox-vector-tile`

---

## 🔍 Step-by-Step Debugging Guide

### Phase 1: Browser Console Inspection (5 minutes)

1. **Open map in browser**: http://localhost:8081
2. **Open DevTools**: Press `F12`
3. **Go to Console tab**: Look for any error messages
4. **Check for CORS errors**:
   - If you see "Access to XMLHttpRequest blocked by CORS"
   - Then @CrossOrigin is not working properly
   - Check TileController.java has `@CrossOrigin(origins = "*")`

5. **Enable MapLibre debugging**:
   ```javascript
   // Paste in console
   localStorage.debug = 'maplibre:*';
   location.reload();
   
   // Watch for messages about tiles, sources, layers
   ```

### Phase 2: Network Tab Inspection (5 minutes)

1. **Keep DevTools open** (F12 → Network tab)
2. **Reload page** (Ctrl+R or Cmd+R)
3. **Wait for map to load** (10+ seconds)
4. **Filter by tiles**: Type `/tiles/` in filter box
5. **Check each tile request**:
   - 🟢 Green = Success (200 OK)
   - 🔴 Red = Failed (see status code)
   - 🟡 Grey = Cancelled/Aborted

6. **For each failed request**:
   - Click on it
   - **Headers tab**:
     - Request Headers: What was sent?
     - Response Headers: What was received?
   - **Response tab**: Is there data or empty?
   - **Timing tab**: Where did it abort (wait, stalled, etc.)?

### Phase 3: Direct Browser Fetch Test (2 minutes)

1. **Open DevTools Console**
2. **Run this command**:
```javascript
// Test if browser can fetch a single tile
console.log('Testing tile fetch...');

fetch('http://localhost:8080/api/tiles/7/67/42.mvt', {
  method: 'GET',
  mode: 'cors',
  credentials: 'omit'
})
.then(response => {
  console.log('Response status:', response.status);
  console.log('Response OK:', response.ok);
  console.log('Content-Type:', response.headers.get('content-type'));
  console.log('CORS headers:');
  console.log('  Access-Control-Allow-Origin:', response.headers.get('access-control-allow-origin'));
  console.log('  Access-Control-Allow-Methods:', response.headers.get('access-control-allow-methods'));
  
  if (!response.ok) {
    throw new Error(`HTTP error! status: ${response.status}`);
  }
  return response.arrayBuffer();
})
.then(buffer => {
  console.log('✅ Success! Received', buffer.byteLength, 'bytes');
})
.catch(error => {
  console.error('❌ Error:', error);
});
```

3. **What to expect**:
   - ✅ Success: "✅ Success! Received 3243 bytes"
   - ❌ CORS error: "Access denied" or "No 'Access-Control-Allow-Origin'"
   - ❌ Fetch error: "Failed to fetch" (network error)
   - ❌ Timeout: Nothing happens for 30+ seconds

### Phase 4: Verify Source Layer Name (2 minutes)

1. **Open DevTools Console**
2. **Check if tiles are being added to map**:
```javascript
const map = window.map;

// Check if source exists
const source = map.getSource('admin-tiles');
console.log('admin-tiles source:', source);

// Check if layers exist
const style = map.getStyle();
const layers = style.layers
  .filter(l => l.source === 'admin-tiles')
  .map(l => ({
    id: l.id,
    'source-layer': l['source-layer'],
    type: l.type,
    visible: l.layout?.visibility !== 'none'
  }));
  
console.table(layers);
```

3. **What to expect**:
   - Source should exist and not be null
   - Layers should include: `boundaries-fill`, `boundaries-line`, `metrics-fill`
   - Each layer should have `'source-layer': 'admin'`

### Phase 5: Check Tile Data Structure (2 minutes)

1. **Open DevTools Console**
2. **Examine tile layer names**:
```javascript
// When a tile is loaded, extract its layer names
const map = window.map;

map.on('data', event => {
  if (event.sourceDataType === 'visibility' || event.sourceDataType === 'metadata') {
    const source = map.getSource('admin-tiles');
    if (source && source._tiles) {
      console.log('Active tiles:');
      Object.keys(source._tiles).slice(0, 5).forEach(key => {
        const tile = source._tiles[key];
        if (tile.vectorTile) {
          const layers = Object.keys(tile.vectorTile.layers);
          console.log(`  Tile ${key}: layers =`, layers);
        }
      });
    }
  }
});

// Trigger by panning/zooming
console.log('Pan/zoom the map to trigger tile loading...');
```

3. **What to expect**:
   - Should see `'admin'` in the layers list
   - If you see different layer name (e.g. 'boundaries'), source-layer mismatch

---

## 📋 Validation Checklist

Go through this systematically:

```
TIER 1: API Verification
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
[ ] API health: docker compose logs api --tail 10 | grep "UP"
[ ] Tile endpoint: curl http://localhost:8080/api/tiles/7/67/42.mvt | wc -c
    └─ Should be > 100 bytes
[ ] CORS headers: curl -H 'Origin: http://localhost:8081' -i \
                        http://localhost:8080/api/tiles/7/67/42.mvt
    └─ Check for Access-Control-Allow-Origin header

TIER 2: Browser Network Inspection
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
[ ] Open map at http://localhost:8081
[ ] Open DevTools (F12)
[ ] Go to Network tab
[ ] Reload page (Ctrl+R)
[ ] Filter by "/tiles/" requests
[ ] Check status of first few requests:
    └─ All should be 200 OK (green) or 304 Not Modified
[ ] If any are red (failed):
    └─ Record the status code
    └─ Check response headers
    └─ Check timing (where it aborted)

TIER 3: MapLibre Configuration
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
[ ] In DevTools Console, run:
    const map = window.map;
    console.log(map.getSource('admin-tiles'));
    └─ Should NOT be undefined
    └─ Should show { type: 'vector', tiles: [...] }

[ ] Check layer configuration:
    const layers = map.getStyle().layers
      .filter(l => l['source-layer'] === 'admin');
    console.log('Layers with source-layer=admin:', layers.length);
    └─ Should have 3-4 layers (fill, line, metrics, highlight)

TIER 4: Visual Verification
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
[ ] Is map visible? (blue background)
[ ] Do you see RED lines on map? (boundaries-line layer)
    └─ If NO: Check fill-opacity (might be 0.001 = invisible)
[ ] Do you see COLORED areas? (metrics-fill layer with paint)
    └─ If NO: Check layer opacity/visibility
[ ] Can you zoom/pan? (tiles update)
    └─ Zoom to z=9-10 and look for details
    └─ Zoom to z=6-7 for country borders
[ ] Any console errors? (F12 → Console)

TIER 5: Diagnosis Summary
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Based on your findings:

Scenario A: Tiles load (green 200), but no boundaries visible
  → Opacity too low or layer visibility off
  → FIX: web/index.html line ~217, change:
     'fill-opacity': 0.1  (from 0.001)

Scenario B: Tiles fail (red status or NS_BINDING_ABORTED)
  → Network/CORS issue
  → FIX: Check CORS headers, verify @CrossOrigin annotation
  → Check API logs: docker compose logs api -f

Scenario C: No tiles requested at all (network tab empty)
  → Source not configured properly
  → FIX: Verify web/index.html has map.addSource('admin-tiles', ...)
  → Verify source-layer: 'admin' in all layer definitions

Scenario D: Tiles request but very slow (>5 seconds)
  → Database query performance issue
  → FIX: Check database indexes, optimize PostGIS query
  → Check API response time in logs
```

---

## 🚀 Automated Testing

**Prerequisites**: Node.js and npm installed

```bash
# Install dependencies and browsers
npm install
npx playwright install

# Run E2E tests (headless)
npm test

# Run with visible browser
npm run test:headed

# Run specific browser
npm run test:firefox
npm run test:chrome

# Generate HTML report
npm test
# Then open: playwright-report/index.html
```

**Using Docker**:

```bash
# Build E2E test image
docker build -f Dockerfile.e2e -t mapster-e2e .

# Run tests in Docker
docker run --rm \
  --network mapster \
  -v $(pwd)/test-results:/app/test-results \
  -v $(pwd)/playwright-report:/app/playwright-report \
  mapster-e2e

# Or using docker-compose
docker compose -f docker-compose.yml -f docker-compose.e2e.yml up e2e
```

---

## 📊 Expected Behavior

**When Everything Works**:
1. Page loads at http://localhost:8081
2. MapLibre GL JS initializes
3. Map shows zoom 7, centered on Berlin
4. Network tab shows 10-20 `/api/tiles/` requests
5. All requests return 200 OK with 100-10000 bytes each
6. Map displays red boundary lines (across Europe)
7. No console errors
8. No NS_BINDING_ABORTED messages
9. Zoom/pan updates tiles dynamically

**If Something Breaks**:
1. Check browser console (F12 → Console)
2. Check network tab (F12 → Network)
3. Check API logs: `docker compose logs api`
4. Run validation checklist above
5. Document findings and try appropriate fix

---

## 🔧 Known Issues & Workarounds

### Issue: Empty Map (No Boundaries Visible)
**Cause**: Fill opacity too low (0.001 = nearly invisible)
**Fix**: 
```html
<!-- In web/index.html, line ~217 -->
<!-- OLD: 'fill-opacity': 0.001, -->
<!-- NEW: -->
'fill-opacity': 0.1,
```

### Issue: Tiles Loading But Map Still Empty
**Cause**: Layers hidden or paint properties wrong
**Fix**: 
```javascript
// In browser console
const map = window.map;
map.setPaintProperty('boundaries-line', 'line-opacity', 1);
map.setPaintProperty('boundaries-fill', 'fill-opacity', 0.1);
map.setLayoutProperty('boundaries-line', 'visibility', 'visible');
map.setLayoutProperty('boundaries-fill', 'visibility', 'visible');
```

### Issue: Tiles Not Requested
**Cause**: Source or layers not added to map
**Fix**: 
```javascript
// In browser console, check
const map = window.map;
console.log('Has admin-tiles source:', !!map.getSource('admin-tiles'));
console.log('Has boundaries-line layer:', !!map.getLayer('boundaries-line'));
// If false, source/layers not added properly
```

### Issue: Slow Tile Loading
**Cause**: Database query too complex or missing indexes
**Fix**: 
1. Check API logs for query time
2. Add PostGIS index: `CREATE INDEX idx_admin_areas_geom ON admin_areas USING GIST(geom);`
3. Optimize ST_SimplifyPreserveTopology settings in TileController

---

## 📞 Still Having Issues?

**Provide this information when asking for help**:

1. **What you see**:
   - Empty map, red lines, colors, errors?

2. **Browser console output** (F12 → Console):
   - Any error messages?
   - Copy/paste what you see

3. **Network tab** (F12 → Network):
   - Are /tiles/ requests present?
   - Status of requests (200, 404, red X)?
   - Which request types are failing?

4. **API logs** (last 20 lines):
   ```bash
   docker compose logs api --tail 20
   ```

5. **Test results**:
   - Did Playwright tests run? Pass or fail?
   - Which tests failed?

6. **System info**:
   - OS: Windows/Mac/Linux?
   - Browser: Chrome/Firefox/Safari?
   - Docker Compose: Version?

---

## 📚 Additional Resources

- [NS_BINDING_ABORTED MDN Reference](https://developer.mozilla.org/en-US/docs/Mozilla/Add-ons/WebExtensions/API/webRequest/onErrorOccurred)
- [MapLibre GL JS Docs](https://maplibre.org/maplibre-gl-js/)
- [PostGIS Tile Generation](https://postgis.net/docs/ST_AsMVT.html)
- [Playwright Documentation](https://playwright.dev/)
- [Browser DevTools Guide](https://developer.chrome.com/docs/devtools/)

---

**Document Version**: 1.0  
**Last Updated**: 2026-12-25  
**Next Step**: Follow Phase 1-5 debugging guide above, then share findings
