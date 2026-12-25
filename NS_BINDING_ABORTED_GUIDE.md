# NS_BINDING_ABORTED Error: Investigation & Solutions

## 🔍 What is NS_BINDING_ABORTED?

**NS_BINDING_ABORTED** is a Firefox/browser network error that means:
- The browser **cancelled** an HTTP request
- The connection was established but then aborted
- Usually happens due to: timeouts, CORS issues, bad headers, or connection resets

**Key Finding**: The curl tests show the API is responding correctly with:
- ✅ 200 OK status
- ✅ Proper CORS headers (Vary: origin,access-control-request-method...)
- ✅ Correct Content-Type (application/vnd.mapbox-vector-tile)
- ✅ Non-empty tile data (3243 bytes)

**So the problem is likely browser-side, not server-side.**

---

## 🛠️ Manual Debugging Steps

### Step 1: Open Browser DevTools

1. Open http://localhost:8081 in Firefox or Chrome
2. Press `F12` to open DevTools
3. Go to **Network** tab
4. Keep DevTools open while the map loads

### Step 2: Examine Failed Tile Requests

In the Network tab, look for requests to `/api/tiles/`:

**What to look for:**
- 🔴 Red X = Request failed (NS_BINDING_ABORTED)
- 🟢 Green = Request succeeded
- Status column should show 200 OK

**If you see NS_BINDING_ABORTED:**

1. **Click on the failed request**
2. **Headers tab:**
   - Check `Request Headers`
   - Look for: `Accept:`, `Origin:`, `Referer:`
   - Check `Response Headers`
   - Look for: `Access-Control-Allow-Origin`, `Content-Type`

3. **Response tab:**
   - Should show partial/empty response
   - If aborted before response, will show nothing

4. **Timing tab:**
   - Shows where request was cancelled
   - Look for timeout values

### Step 3: Check Console for Errors

In DevTools, go to **Console** tab:

**Look for messages like:**
- `Uncaught TypeError: Cannot read property...`
- `GET /api/tiles/X/Y/Z.mvt - NS_BINDING_ABORTED`
- `CORS error`
- `Timeout`

### Step 4: Check MapLibre Logs

Add this to browser console and run:
```javascript
// Enable MapLibre debugging
localStorage.debug = 'maplibre:*';
location.reload();
```

### Step 5: Verify API Response Directly

Test from browser console:
```javascript
// Test if browser can fetch tiles
fetch('http://localhost:8080/api/tiles/7/67/42.mvt')
  .then(r => {
    console.log('Status:', r.status);
    console.log('Headers:', Array.from(r.headers.entries()));
    return r.arrayBuffer();
  })
  .then(buf => console.log('Tile size:', buf.byteLength, 'bytes'))
  .catch(e => console.error('Error:', e));
```

---

## 🔧 Likely Causes & Solutions

### Cause 1: CORS Not Applied

**Symptom**: CORS errors in console
**Check**: 
```bash
curl -H 'Origin: http://localhost:8081' http://localhost:8080/api/tiles/7/67/42.mvt -i
# Look for: Access-Control-Allow-Origin: * header
```

**Fix if missing**:
In `api/src/main/java/com/mapster/api/TileController.java`, ensure:
```java
@CrossOrigin(origins = "*")  // ← This should be present
@GetMapping(value = "/tiles/{z}/{x}/{y}.mvt")
public ResponseEntity<byte[]> getTile(...) {
```

### Cause 2: Timeout

**Symptom**: Request hangs for 30+ seconds then fails
**Check**: Large tiles taking too long
**Fix**:
```javascript
// In web/index.html, increase timeout for tile loading
// MapLibre default timeout might be too low for PostGIS queries
```

### Cause 3: Source Layer Mismatch

**Symptom**: Tiles load but don't render
**Check**: 
```javascript
// In browser console
const map = window.map;
const style = map.getStyle();
const layers = style.layers.filter(l => l.source === 'admin-tiles');
console.log('Layers from admin-tiles source:', layers);
// Should show: boundaries-fill, boundaries-line, metrics-fill
```

**Expected**: Frontend expects `'source-layer': 'admin'`
**Verify in API**: TileController SQL creates layer named `'admin'`

### Cause 4: Empty Tile Response

**Symptom**: Tiles load but are empty (0 bytes)
**Check**: 
```bash
curl http://localhost:8080/api/tiles/7/67/42.mvt | wc -c
# Should be > 100 bytes
```

**Fix if 0**: Database query returns no features
- Check if data is in `admin_areas` table
- Verify coordinates aren't outside tile bounds

### Cause 5: MapLibre Not Loading Tiles

**Symptom**: No tile requests in network tab
**Check**: Is source configured?
```javascript
// In browser console
const map = window.map;
console.log('admin-tiles source:', map.getSource('admin-tiles'));
```

**Fix if undefined**:
```javascript
// Source should be added to map
// In web/index.html line ~169:
map.addSource('admin-tiles', {
  type: 'vector',
  tiles: [apiBase + '/tiles/{z}/{x}/{y}.mvt'],
  promoteId: 'area_key',
  minzoom: 0,
  maxzoom: 14
});
```

---

## 📋 Automated Debugging with Playwright

### Run E2E Tests (Requires Node.js)

```bash
# Install
npm install
npx playwright install

# Run tests (headless)
npm test

# Run with visible browser
npm run test:headed

# Run specific test
npm run test:firefox

# Debug mode with inspector
npm run test:debug
```

### What Playwright Tests Check

1. **`should request vector tiles from API`**
   - Tracks all /tiles/ requests
   - Reports how many succeeded

2. **`should handle tile responses correctly`**
   - Monitors for failures
   - Reports which tiles failed
   - Tracks success vs failure ratio

3. **`should monitor for NS_BINDING_ABORTED`**
   - **CRITICAL TEST** - Specifically watches for this error
   - Logs all network failures
   - Categorizes errors

4. **`should render features on map`**
   - Takes screenshot
   - Analyzes canvas pixels
   - Detects if boundaries are visible

### Expected Test Output

```
✓ should load map at http://localhost:8081 (1234ms)
✓ should load MapLibre GL JS and initialize map (2345ms)
✓ should request vector tiles from API (5000ms)
  [DEBUG] Tile requests made: 42
✓ should handle tile responses correctly (not NS_BINDING_ABORTED) (5000ms)
  [DEBUG] Successful tile requests: 42
  [DEBUG] Failed tile requests: 0
✓ should monitor for NS_BINDING_ABORTED and similar errors (5000ms)
  [DEBUG] Network failures detected: 0
✓ should render features on map (visual check) (3000ms)
  [DEBUG] Screenshot saved to screenshots/mapster-map.png
  [DEBUG] Map canvas has varying colors (likely rendering boundaries)
```

If you see failures, Playwright will capture:
- Network request details
- Response status codes
- Console errors
- Screenshots

---

## 🚀 Quick Diagnosis Checklist

**Is the API responding?**
```bash
curl http://localhost:8080/api/tiles/7/67/42.mvt | wc -c
# Should output: 3243 (or similar >100)
```
✅ If > 0 bytes: API works

**Can browser reach API (CORS)?**
```bash
curl -i -H 'Origin: http://localhost:8081' http://localhost:8080/api/tiles/7/67/42.mvt | grep -i access-control
# Should show: Access-Control-Allow-Origin: *
```
✅ If present: CORS works

**Are tiles being requested?**
- Open DevTools → Network tab
- Reload page
- Look for `/api/tiles/` requests
✅ If 10+ requests: MapLibre is loading tiles

**Are tiles failing with NS_BINDING_ABORTED?**
- In Network tab, filter by `/api/tiles/`
- Look for red X marks
- Hover over failed request
- Check status column
❌ If red X: This is the issue

**Are boundaries rendering?**
- Reload page
- Wait 5 seconds
- Look at map (not just the border)
- Do you see any red lines or colored areas?
✅ If yes: Boundaries are rendering

---

## 📊 Troubleshooting Flow

```
START
  │
  ├─ Can you reach http://localhost:8081?
  │  ├─ NO  → docker compose up -d web
  │  └─ YES → Continue
  │
  ├─ Do you see a map?
  │  ├─ NO  → Check browser console for errors
  │  └─ YES → Continue
  │
  ├─ Open DevTools (F12) → Network tab
  │  │
  │  ├─ Do you see /api/tiles/ requests?
  │  │  ├─ NO  → Source layer not configured correctly
  │  │  │       Check: web/index.html source-layer: 'admin'
  │  │  │       Check: map.addSource('admin-tiles', ...)
  │  │  └─ YES → Continue
  │  │
  │  ├─ Are requests successful (green, 200 OK)?
  │  │  ├─ NO  → See "NS_BINDING_ABORTED" section below
  │  │  └─ YES → Boundaries should render!
  │  │
  │  └─ Do you see red boundaries on map?
  │     ├─ NO  → Check fill-opacity (might be 0.001 = invisible)
  │     │       Edit web/index.html, change fill-opacity: 0.1
  │     └─ YES → SUCCESS! Rendering is working
  │
  └─ END

IF NS_BINDING_ABORTED:
  │
  ├─ Check browser console (F12 → Console)
  │  ├─ CORS error? → Add @CrossOrigin to API
  │  ├─ Timeout? → Increase fetch timeout
  │  └─ Other error? → Check DevTools for details
  │
  ├─ Run curl test:
  │  curl -i http://localhost:8080/api/tiles/7/67/42.mvt
  │  ├─ 200 OK? → API works, issue is browser-side
  │  └─ Error? → Check API logs: docker compose logs api
  │
  ├─ Check CORS:
  │  curl -H 'Origin: http://localhost:8081' -i \
  │    http://localhost:8080/api/tiles/7/67/42.mvt
  │  ├─ Has Access-Control-Allow-Origin? → CORS OK
  │  └─ Missing? → Ensure @CrossOrigin annotation exists
  │
  └─ Check request headers in DevTools:
     ├─ Origin header present? → Cross-origin request
     ├─ Referer header? → Should be http://localhost:8081/
     └─ User-Agent? → Should be browser ID
```

---

## 🔗 Related Issues

- **Empty map** → Opacity too low, increase fill-opacity
- **Tiles not loading** → Source layer mismatch
- **Slow tile loads** → Database query performance, check indexes
- **Memory issues** → Too many tiles loaded at once
- **Blank canvas** → WebGL disabled in browser

---

## 📞 Getting More Help

1. **Enable request/response logging**:
   ```javascript
   // In browser console
   localStorage.debug = 'maplibre:*,fetch:*';
   location.reload();
   ```

2. **Check server logs**:
   ```bash
   docker compose logs api -f
   docker compose logs web -f
   ```

3. **Increase logging in Spring Boot**:
   Edit `api/src/main/resources/application.properties`:
   ```properties
   logging.level.com.mapster.api=DEBUG
   logging.level.org.springframework.web=DEBUG
   ```

4. **Run Playwright tests** (if Node.js available):
   ```bash
   npm install && npm test
   ```

5. **Check MapLibre GitHub issues**:
   - https://github.com/maplibre/maplibre-gl-js/issues
   - Search for "NS_BINDING_ABORTED"

---

## ✅ Success Indicators

✅ Tile requests in Network tab (not red)
✅ 200 OK status for tile requests
✅ Each tile 100-5000 bytes
✅ Red/colored boundaries visible on map
✅ No console errors
✅ No CORS errors
✅ Zoom in/out updates tiles correctly
✅ Pan updates tiles correctly

---

**Last Updated**: 2026-12-25
**Status**: Investigation Guide Complete
**Next Step**: Follow checklist above to identify NS_BINDING_ABORTED root cause
