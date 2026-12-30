#!/bin/bash

# Mock data generation: prices the smallest areas, then rolls them up the hierarchy
# so every level agrees with the levels below it. Replaces all existing 'cost' rows.

set -e

cd "$(dirname "$0")"

echo "⚡ Generating mock metrics directly (FAST method)..."
echo ""

start_time=$(date +%s)

docker compose exec -T postgis psql -v ON_ERROR_STOP=1 -U mapster -d mapster \
  < postgis/dev/generate_demo_metrics.sql

end_time=$(date +%s)
elapsed=$((end_time - start_time))

echo "✅ Mock data generation complete! (${elapsed}s)"
echo ""
echo "📊 Row counts after generation:"
docker compose exec -T postgis psql -U mapster -d mapster -c "
SELECT 
  'facts.metric' AS table_name, COUNT(*) AS row_count FROM facts.metric
UNION ALL
SELECT 'facts_agg.area_metric_daily', COUNT(*) FROM facts_agg.area_metric_daily;
"

echo ""
echo "🎨 Sample of generated data (first 10 rows):"
docker compose exec -T postgis psql -U mapster -d mapster -c "
SELECT 
  area_key, 
  area_depth,
  day,
  count_value,
  ROUND(sum_value::numeric / count_value::numeric, 2) AS avg_value
FROM facts_agg.area_metric_daily 
ORDER BY day DESC, area_key 
LIMIT 10;
"
