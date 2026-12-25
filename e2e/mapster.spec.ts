import { test, expect, Page } from '@playwright/test';

// Configuration
const BASE_URL = process.env.BASE_URL || 'http://localhost:8081';
const API_BASE_URL = process.env.API_BASE_URL || 'http://localhost:8080/api';

test.describe('Mapster Map Rendering', () => {
  let page: Page;

  test.beforeEach(async ({ browser }) => {
    // Create a new page with network logging
    page = await browser.newPage();
    
    // Log all network requests for debugging
    page.on('response', response => {
      if (response.url().includes('/tiles/') || response.url().includes('/api/')) {
        console.log(`[Network] ${response.status()} ${response.url()}`);
        if (!response.ok()) {
          console.log(`[ERROR] Failed request: ${response.statusText()}`);
        }
      }
    });

    // Log console errors
    page.on('console', msg => {
      if (msg.type() === 'error' || msg.type() === 'warning') {
        console.log(`[Console ${msg.type()}] ${msg.text()}`);
      }
    });

    // Log errors/crashes
    page.on('pageerror', error => {
      console.log(`[Page Error] ${error.message}`);
      console.log(error.stack);
    });
  });

  test.afterEach(async () => {
    if (page) await page.close();
  });

  test('should load map at http://localhost:8081', async () => {
    const response = await page.goto(BASE_URL, { waitUntil: 'domcontentloaded' });
    expect(response?.status()).toBe(200);
    
    // Verify map container exists
    const mapContainer = page.locator('#map');
    await expect(mapContainer).toBeVisible();
    console.log('[PASS] Map container loaded');
  });

  test('should load MapLibre GL JS and initialize map', async () => {
    await page.goto(BASE_URL);
    
    // Wait for MapLibre to initialize
    await page.waitForFunction(() => {
      return (window as any).maplibregl !== undefined;
    }, { timeout: 10000 });
    
    console.log('[PASS] MapLibre GL JS loaded');
  });

  test('should configure map with correct center and zoom', async () => {
    await page.goto(BASE_URL);
    
    // Wait for map to be ready
    await page.waitForTimeout(2000);
    
    // Check map properties
    const mapCenter = await page.evaluate(() => {
      const map = (window as any).map;
      return map ? { lat: map.getCenter().lat, lng: map.getCenter().lng, zoom: map.getZoom() } : null;
    });
    
    console.log('[DEBUG] Map center:', mapCenter);
    expect(mapCenter).not.toBeNull();
    console.log('[PASS] Map initialized with center and zoom');
  });

  test('should add vector tile source', async () => {
    await page.goto(BASE_URL);
    
    // Wait for map initialization
    await page.waitForFunction(() => {
      const map = (window as any).map;
      return map && map.getSource('admin-tiles') !== undefined;
    }, { timeout: 10000 });
    
    const hasSource = await page.evaluate(() => {
      const map = (window as any).map;
      return map ? map.getSource('admin-tiles') !== undefined : false;
    });
    
    expect(hasSource).toBe(true);
    console.log('[PASS] Vector tile source "admin-tiles" configured');
  });

  test('should request vector tiles from API', async () => {
    // Track network requests
    const tileRequests: string[] = [];
    
    page.on('request', request => {
      if (request.url().includes('/tiles/')) {
        tileRequests.push(request.url());
      }
    });
    
    await page.goto(BASE_URL);
    
    // Wait for tiles to be requested (up to 15 seconds)
    await page.waitForTimeout(5000);
    
    console.log(`[DEBUG] Tile requests made: ${tileRequests.length}`);
    console.log('[DEBUG] Sample tile requests:', tileRequests.slice(0, 3));
    
    if (tileRequests.length === 0) {
      console.log('[WARNING] No tile requests detected - possible source layer mismatch');
    }
    
    expect(tileRequests.length).toBeGreaterThan(0);
  });

  test('should handle tile responses correctly (not NS_BINDING_ABORTED)', async () => {
    const failedRequests: { url: string; status: number; statusText: string }[] = [];
    const successfulRequests: { url: string; status: number }[] = [];
    
    page.on('response', response => {
      if (response.url().includes('/tiles/')) {
        if (response.ok()) {
          successfulRequests.push({ url: response.url(), status: response.status() });
        } else {
          failedRequests.push({
            url: response.url(),
            status: response.status(),
            statusText: response.statusText()
          });
        }
      }
    });
    
    await page.goto(BASE_URL);
    await page.waitForTimeout(5000);
    
    console.log(`[DEBUG] Successful tile requests: ${successfulRequests.length}`);
    console.log(`[DEBUG] Failed tile requests: ${failedRequests.length}`);
    
    if (failedRequests.length > 0) {
      console.log('[ERROR] Failed tile requests:');
      failedRequests.forEach(r => console.log(`  - ${r.status} ${r.statusText}: ${r.url}`));
    }
    
    // Even if there are some failures, we should have at least some successes
    expect(successfulRequests.length).toBeGreaterThan(0);
  });

  test('should have layers configured on map', async () => {
    await page.goto(BASE_URL);
    
    // Wait for layers to be added
    await page.waitForFunction(() => {
      const map = (window as any).map;
      if (!map) return false;
      const layers = map.getStyle().layers || [];
      return layers.length > 1;
    }, { timeout: 10000 });
    
    const layerInfo = await page.evaluate(() => {
      const map = (window as any).map;
      if (!map) return null;
      const layers = map.getStyle().layers || [];
      return layers.map((l: any) => ({ id: l.id, type: l.type, source: l.source }));
    });
    
    console.log('[DEBUG] Configured layers:');
    layerInfo?.forEach((l: any) => console.log(`  - ${l.id} (${l.type}) from source ${l.source}`));
    
    expect(layerInfo?.length).toBeGreaterThan(1);
  });

  test('should have boundaries-line and boundaries-fill layers', async () => {
    await page.goto(BASE_URL);
    
    const hasRequiredLayers = await page.evaluate(() => {
      const map = (window as any).map;
      if (!map) return false;
      const style = map.getStyle();
      const layers = style.layers || [];
      const layerIds = layers.map((l: any) => l.id);
      return layerIds.includes('boundaries-fill') && layerIds.includes('boundaries-line');
    });
    
    if (!hasRequiredLayers) {
      console.log('[WARNING] Required boundary layers not found');
      const allLayers = await page.evaluate(() => {
        const map = (window as any).map;
        return map?.getStyle().layers?.map((l: any) => l.id) || [];
      });
      console.log('[DEBUG] Available layers:', allLayers);
    }
    
    expect(hasRequiredLayers).toBe(true);
  });

  test('should render features on map (visual check)', async () => {
    await page.goto(BASE_URL);
    
    // Wait for map to fully load
    await page.waitForTimeout(5000);
    
    // Take a screenshot
    await page.screenshot({ path: 'screenshots/mapster-map.png', fullPage: true });
    console.log('[DEBUG] Screenshot saved to screenshots/mapster-map.png');
    
    // Check if map canvas has content (not solid color)
    const canvasInfo = await page.evaluate(() => {
      const canvas = document.querySelector('canvas');
      if (!canvas) return { found: false };
      
      const ctx = canvas.getContext('2d');
      if (!ctx) return { found: true, hasContext: false };
      
      const imageData = ctx.getImageData(0, 0, canvas.width, canvas.height);
      const data = imageData.data;
      
      // Check if pixels are uniform (all same color = blank)
      let uniqueColors = new Set<string>();
      for (let i = 0; i < data.length; i += 4) {
        const color = `${data[i]},${data[i+1]},${data[i+2]},${data[i+3]}`;
        uniqueColors.add(color);
        if (uniqueColors.size > 10) break; // If we find 10+ different colors, it's not blank
      }
      
      return {
        found: true,
        hasContext: true,
        width: canvas.width,
        height: canvas.height,
        uniqueColorCount: uniqueColors.size,
        isBlank: uniqueColors.size < 5
      };
    });
    
    console.log('[DEBUG] Canvas info:', canvasInfo);
    
    if (canvasInfo.isBlank) {
      console.log('[WARNING] Map canvas appears blank (all same color)');
    } else {
      console.log('[PASS] Map canvas has varying colors (likely rendering boundaries)');
    }
  });

  test('should respond to API requests (health check)', async () => {
    const healthResponse = await page.request.get(`${API_BASE_URL}/actuator/health`);
    expect(healthResponse.ok()).toBe(true);
    
    const health = await healthResponse.json();
    console.log('[DEBUG] Health response:', health);
    expect(health.status).toBe('UP');
  });

  test('should return valid tile data from API', async () => {
    // Test a specific tile endpoint directly
    const tileResponse = await page.request.get(`${API_BASE_URL}/tiles/7/67/42.mvt`);
    
    console.log(`[DEBUG] Tile endpoint response: ${tileResponse.status()}`);
    console.log(`[DEBUG] Content-Type: ${tileResponse.headers()['content-type']}`);
    
    expect(tileResponse.ok()).toBe(true);
    
    const buffer = await tileResponse.body();
    console.log(`[DEBUG] Tile size: ${buffer.length} bytes`);
    
    // MVT should be non-empty
    expect(buffer.length).toBeGreaterThan(0);
    
    // Check for MVT magic bytes (should start with 0x78 for zlib compression or contain protobuf data)
    if (buffer.length > 2) {
      console.log(`[DEBUG] First 4 bytes: ${Array.from(buffer.slice(0, 4)).map(b => '0x' + b.toString(16)).join(' ')}`);
    }
  });

  test('should handle overlays endpoint', async () => {
    const overlaysResponse = await page.request.get(
      `${API_BASE_URL}/overlays?minLon=-10&minLat=35&maxLon=40&maxLat=72&zoom=4`
    );
    
    expect(overlaysResponse.ok()).toBe(true);
    
    const data = await overlaysResponse.json();
    console.log(`[DEBUG] Overlays response type: ${data.type}`);
    console.log(`[DEBUG] Features count: ${data.features?.length || 0}`);
    
    if (data.features && data.features.length > 0) {
      const firstFeature = data.features[0];
      console.log(`[DEBUG] First feature geometry type: ${firstFeature.geometry?.type}`);
      console.log(`[DEBUG] First feature has coordinates: ${!!firstFeature.geometry?.coordinates}`);
    }
    
    expect(data.type).toBe('FeatureCollection');
    expect(data.features?.length).toBeGreaterThan(0);
  });

  test('should detect browser console errors related to tiles', async () => {
    const consoleErrors: string[] = [];
    const consoleWarnings: string[] = [];
    
    page.on('console', msg => {
      if (msg.type() === 'error') {
        consoleErrors.push(msg.text());
      } else if (msg.type() === 'warning') {
        consoleWarnings.push(msg.text());
      }
    });
    
    await page.goto(BASE_URL);
    await page.waitForTimeout(5000);
    
    console.log(`[DEBUG] Console errors: ${consoleErrors.length}`);
    console.log(`[DEBUG] Console warnings: ${consoleWarnings.length}`);
    
    if (consoleErrors.length > 0) {
      console.log('[ERROR] Console errors detected:');
      consoleErrors.forEach((err, idx) => console.log(`  ${idx + 1}. ${err}`));
    }
    
    if (consoleWarnings.length > 0) {
      console.log('[WARNING] Console warnings detected:');
      consoleWarnings.slice(0, 5).forEach((warn, idx) => console.log(`  ${idx + 1}. ${warn}`));
    }
  });

  test('should monitor for NS_BINDING_ABORTED and similar errors', async () => {
    const networkErrors: { url: string; error: string }[] = [];
    
    page.on('requestfailed', request => {
      networkErrors.push({
        url: request.url(),
        error: request.failure()?.errorText || 'Unknown error'
      });
    });
    
    await page.goto(BASE_URL);
    await page.waitForTimeout(5000);
    
    if (networkErrors.length > 0) {
      console.log(`[ERROR] Network failures detected: ${networkErrors.length}`);
      networkErrors.forEach((ne, idx) => {
        console.log(`  ${idx + 1}. ${ne.error}: ${ne.url}`);
      });
      
      // Check specifically for NS_BINDING_ABORTED
      const bindingAborted = networkErrors.filter(ne => ne.error.includes('BINDING_ABORTED'));
      if (bindingAborted.length > 0) {
        console.log(`[CRITICAL] NS_BINDING_ABORTED errors found: ${bindingAborted.length}`);
        bindingAborted.forEach(ba => console.log(`  - ${ba.url}`));
      }
    }
  });
});
