#!/bin/bash

# Mock data generation: prices the smallest areas, then rolls them up the hierarchy
# so every level agrees with the levels below it. Replaces all existing 'cost' rows.

set -e

cd "$(dirname "$0")"

echo "⚡ Generating mock metrics directly (FAST method)..."
echo ""

start_time=$(date +%s)

docker compose exec -T postgis psql -v ON_ERROR_STOP=1 -U mapster -d mapster << 'EOF'

BEGIN;
SET LOCAL work_mem = '256MB';

-- Define a test metric
INSERT INTO facts.metric (metric_id, unit, description) 
VALUES ('cost', 'EUR', 'Average cost per unit') 
ON CONFLICT DO NOTHING;

DELETE FROM facts_agg.area_metric_daily WHERE metric_id = 'cost';

WITH countries AS (
    -- Whole countries, so that no parent is built from only some of its children
    SELECT DISTINCT gid_0 FROM geo.admin_areas
    WHERE ST_Intersects(geom, ST_MakeEnvelope(-10, 35, 50, 71, 4326))
),
leaves AS (
    SELECT l.area_key FROM geo.admin_area_ancestors l
    WHERE l.distance = 0
      AND split_part(l.area_key, '|', 1) IN (SELECT gid_0 FROM countries)
      AND NOT EXISTS (
        SELECT 1 FROM geo.admin_area_ancestors c
        WHERE c.ancestor_key = l.area_key AND c.distance > 0
      )
),
leaf_price AS (
    -- 250 EUR plus a repeatable offset per level, so neighbouring areas resemble each other
    SELECT l.area_key,
        250 + SUM((abs(hashtext(a.ancestor_key) % 1001) / 500.0 - 1)
                  * CASE i.area_type
                      WHEN 'district' THEN 18
                      WHEN 'neighbourhood' THEN 12
                      ELSE (ARRAY[25, 30, 25, 18, 12, 8])[a.ancestor_depth + 1]
                    END) AS price
    FROM leaves l JOIN geo.admin_area_ancestors a ON a.area_key = l.area_key
    LEFT JOIN geo.imported_area i ON i.area_key = a.ancestor_key
    GROUP BY l.area_key
),
leaf_daily AS (
    SELECT area_key, current_date - i AS day,
        floor(random() * 91 + 10)::bigint AS n,
        price * (0.95 + random() * 0.1) AS p
    FROM leaf_price, generate_series(0, 59) AS i
)
INSERT INTO facts_agg.area_metric_daily (
    area_key, area_depth, metric_id, day,
    count_value, sum_value, min_value, max_value
)
SELECT a.ancestor_key, a.ancestor_depth, 'cost', d.day,
    SUM(d.n), SUM(d.n * d.p), MIN(d.p * 0.6), MAX(d.p * 1.4)
FROM leaf_daily d JOIN geo.admin_area_ancestors a ON a.area_key = d.area_key
GROUP BY a.ancestor_key, a.ancestor_depth, d.day;

COMMIT;

EOF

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
