# Mapster End-to-End Tests with Playwright

This directory contains automated end-to-end tests for the Mapster application using Playwright.

## Overview

The Playwright test suite validates:
- Map UI loads correctly
- MapLibre GL JS initializes
- Vector tiles are requested from API
- Tile responses are valid (not NS_BINDING_ABORTED)
- Boundaries render on the map
- API endpoints respond correctly
- No console errors occur

## Prerequisites

1. **Node.js** (16+) with npm
2. **Docker** (for running application services)
3. **Mapster services running**:
   ```bash
   cd mapster-cloud
   docker compose up -d
   # Wait for all services to be healthy
   docker compose ps
   ```

## Installation

```bash
# Install dependencies
npm install

# Install Playwright browsers (runs automatically, but can run manually)
npx playwright install
```

## Running Tests

### Headless Mode (CI/CD - Recommended)
```bash
# Run all tests in all browsers (Chrome, Firefox, Safari)
npm test

# Run specific browser
npm run test:chrome
npm run test:firefox
npm run test:webkit
```

### Headed Mode (For Development)
```bash
# Run tests with browser window visible
npm run test:headed

# Run tests with interactive UI
npm run test:ui

# Debug mode with inspector
npm run test:debug
```

### Record Tests
```bash
# Generate test code by recording user interactions
npm run test:codegen
# This opens browser at http://localhost:8081 for recording
```

## Test Output

Tests generate reports in:
- `test-results/` - Test results and reports
- `test-results/results.json` - JSON report
- `test-results/results.xml` - JUnit XML report
- `playwright-report/` - HTML report
- `screenshots/` - Screenshots from failed tests

View HTML report:
```bash
npx playwright show-report
```

## Key Tests

### 1. `should load map at http://localhost:8081`
Verifies the web UI loads successfully.

### 2. `should request vector tiles from API`
Checks that tile requests are made to `/api/tiles/{z}/{x}/{y}.mvt`

### 3. `should handle tile responses correctly (not NS_BINDING_ABORTED)`
**CRITICAL**: Monitors for NS_BINDING_ABORTED errors that prevent tile loading.

### 4. `should render features on map (visual check)`
Takes a screenshot and analyzes canvas pixels to detect if boundaries are rendering.

### 5. `should monitor for NS_BINDING_ABORTED and similar errors`
Specifically watches for network failures related to tile loading.

## Debugging NS_BINDING_ABORTED Issues

If you see NS_BINDING_ABORTED errors:

1. **Run with logging**:
   ```bash
   npm run test:headed
   ```

2. **Check DevTools in the browser**:
   - Open DevTools (F12)
   - Network tab
   - Look for `/api/tiles/` requests with red X (failed)
   - Check response headers

3. **Check API server logs**:
   ```bash
   docker compose logs api -f
   ```

4. **Test API directly**:
   ```bash
   curl -v http://localhost:8080/api/tiles/7/67/42.mvt
   # Check headers:
   # - Content-Type: application/vnd.mapbox-vector-tile
   # - Access-Control-Allow-Origin: *
   # - Content-Length: >0
   ```

## Possible Solutions for NS_BINDING_ABORTED

1. **Missing CORS headers**: API endpoint should have `@CrossOrigin(origins = "*")`
2. **Content-Type mismatch**: Should be `application/vnd.mapbox-vector-tile`
3. **Request timeout**: Increase timeout in test config
4. **Empty response**: API returning empty tile (check database query)
5. **Source layer mismatch**: Frontend expects `'admin'` layer in MVT

## Environment Variables

- `BASE_URL` - URL of web UI (default: `http://localhost:8081`)
- `API_BASE_URL` - URL of API (default: `http://localhost:8080/api`)
- `CI` - Set to true for CI/CD (reduces workers, retries tests)

## CI/CD Integration

For GitHub Actions or similar CI systems:

```bash
# In your workflow
npm install
npm run test

# View results
npx playwright show-report
```

The test suite outputs JUnit XML which integrates with:
- GitHub Actions
- GitLab CI
- Jenkins
- Azure Pipelines
- CircleCI

## Common Issues

### "ECONNREFUSED" - Services not running
```bash
# Start Docker Compose services
cd mapster-cloud
docker compose up -d
docker compose ps
```

### Playwright not installed
```bash
# Reinstall Playwright and browsers
npm install @playwright/test
npx playwright install
```

### Tests timeout
Increase `timeout` in `playwright.config.ts` if services are slow.

## Architecture

```
e2e/
├── mapster.spec.ts          # Main test file (12+ test cases)
├── README.md                 # This file
└── screenshots/              # Screenshots on failure

playwright.config.ts          # Playwright configuration
package.json                  # Dependencies and scripts
test-results/                 # Test output reports
playwright-report/            # HTML report
```

## Contributing

To add new tests:

1. Edit `e2e/mapster.spec.ts`
2. Follow existing test patterns
3. Run `npm test` to verify
4. Commit changes

## Resources

- [Playwright Documentation](https://playwright.dev)
- [Playwright Debugging](https://playwright.dev/docs/debug)
- [Playwright Best Practices](https://playwright.dev/docs/best-practices)
- [MapLibre GL JS](https://maplibre.org/maplibre-gl-js/docs/)

## Troubleshooting

### Test runs but doesn't see tiles
- Check if map layers are configured correctly
- Verify source layer name matches MVT output ('admin')
- Check if API is responding to tile requests

### Screenshots show blank map
- Increase fill-opacity in `web/index.html` for testing
- Check MapLibre console errors
- Verify data is in database (`SELECT COUNT(*) FROM admin_areas`)

### CORS errors
- Ensure API endpoints have `@CrossOrigin(origins = "*")`
- Check if Spring CORS filter is configured
- Verify browser is making cross-origin request (port 8080 from 8081)
