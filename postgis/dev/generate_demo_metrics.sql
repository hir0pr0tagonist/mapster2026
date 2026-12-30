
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

