#!/bin/bash

# Debugging script for NS_BINDING_ABORTED issues
# This script tests connectivity and network configuration

set -e

echo "=== MAPSTER TILE ENDPOINT DEBUGGING ==="
echo ""

echo "1. CHECK API HEALTH FROM LOCALHOST"
echo "   curl http://localhost:8080/api/actuator/health"
curl -s http://localhost:8080/api/actuator/health | jq .
echo ""

echo "2. CHECK TILE RESPONSE (direct)"
echo "   curl -v http://localhost:8080/api/tiles/7/67/42.mvt | head -c 100"
curl -s -v http://localhost:8080/api/tiles/7/67/42.mvt 2>&1 | head -20
echo ""

echo "3. CHECK CORS HEADERS"
echo "   curl -v -H 'Origin: http://localhost:8081' http://localhost:8080/api/tiles/7/67/42.mvt"
curl -s -v -H 'Origin: http://localhost:8081' http://localhost:8080/api/tiles/7/67/42.mvt 2>&1 | grep -i "access-control\|content-type" | head -10
echo ""

echo "4. CHECK WEB CONTAINER NETWORK"
docker_id=$(docker compose ps --filter "name=web" --quiet)
if [ ! -z "$docker_id" ]; then
  echo "   Web container ID: $docker_id"
  echo "   Testing from web container to API..."
  docker compose exec web curl -s http://api:8080/api/actuator/health | jq .
else
  echo "   Web container not found"
fi
echo ""

echo "5. CHECK DOCKER NETWORK"
echo "   docker network ls"
docker network ls | grep mapster
echo ""
echo "   docker network inspect (mapster network):"
network_name=$(docker network ls --filter "name=mapster" --format "{{.Name}}" | head -1)
if [ ! -z "$network_name" ]; then
  docker network inspect "$network_name" | jq '.[0].Containers'
else
  echo "   No mapster network found"
fi
echo ""

echo "6. CHECK DOCKER COMPOSE SERVICES"
echo "   docker compose ps"
docker compose ps --format "table {{.Service}}\t{{.Status}}\t{{.Ports}}"
echo ""

echo "7. CHECK API LOGS FOR ERRORS"
echo "   docker compose logs api --tail 20 | grep -i error"
docker compose logs api --tail 20 | grep -i "error\|exception" || echo "   No errors found in recent logs"
echo ""

echo "8. CHECK TILE ENDPOINT PERFORMANCE"
echo "   Testing tile request time (should be <1 second)..."
time curl -s http://localhost:8080/api/tiles/7/67/42.mvt > /dev/null
echo ""

echo "9. SUMMARY CHECKLIST"
echo "   ✓ API responds to health check: $(curl -s http://localhost:8080/api/actuator/health | jq -r '.status')"
echo "   ✓ Tile endpoint returns data: $(curl -s http://localhost:8080/api/tiles/7/67/42.mvt | wc -c) bytes"

has_cors=$(curl -s -H 'Origin: http://localhost:8081' http://localhost:8080/api/tiles/7/67/42.mvt -I 2>&1 | grep -i "access-control-allow-origin" || echo "MISSING")
if [ "$has_cors" = "MISSING" ]; then
  echo "   ⚠️  CORS header missing - this could cause NS_BINDING_ABORTED!"
  echo "   ACTION: Verify @CrossOrigin annotation is on TileController"
else
  echo "   ✓ CORS headers present"
fi

web_to_api=$(docker compose exec -T web curl -s http://api:8080/api/actuator/health 2>&1 | grep -q "UP" && echo "OK" || echo "FAILED")
echo "   ✓ Web→API connectivity: $web_to_api"

echo ""
echo "=== TROUBLESHOOTING TIPS ==="
echo ""
echo "If NS_BINDING_ABORTED still occurs:"
echo ""
echo "1. Browser DevTools Network tab:"
echo "   - Look for requests to /api/tiles/"
echo "   - Check if they show red X (failed) or aborted"
echo "   - Inspect response headers"
echo ""
echo "2. Browser Console:"
echo "   - Any CORS errors? (Access-Control-Allow-Origin)"
echo "   - Any timeout errors?"
echo ""
echo "3. API Server:"
echo "   - docker compose logs api -f"
echo "   - Check for connection drops or timeouts"
echo ""
echo "4. Network:"
echo "   - Is web container on same Docker network as API?"
echo "   - docker network inspect <network>"
echo ""
echo "5. Firewall/Docker:"
echo "   - Are 8080/8081 exposed correctly?"
echo "   - docker compose ps --format 'table {{.Service}}\t{{.Ports}}'"
echo ""

