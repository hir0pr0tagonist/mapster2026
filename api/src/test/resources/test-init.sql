-- Test database initialization script
-- This runs once when the TestContainer starts

-- Create extensions if not exist
CREATE EXTENSION IF NOT EXISTS postgis;

-- Create test schema and tables (matches what Flyway would create)
CREATE SCHEMA IF NOT EXISTS public;

-- Create a simple areas table for testing
CREATE TABLE IF NOT EXISTS areas (
    id SERIAL PRIMARY KEY,
    adm_level INT,
    name VARCHAR(255),
    geom GEOMETRY(MULTIPOLYGON, 4326),
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

-- Create spatial index for performance
CREATE INDEX IF NOT EXISTS idx_areas_geom ON areas USING GIST (geom);

-- Insert test data
INSERT INTO areas (adm_level, name, geom) VALUES
    (0, 'Test Country', ST_GeomFromText('MULTIPOLYGON(((0 0, 10 0, 10 10, 0 10, 0 0)))', 4326)),
    (1, 'Test State', ST_GeomFromText('MULTIPOLYGON(((0 0, 5 0, 5 5, 0 5, 0 0)))', 4326));

-- Create metrics table for testing
CREATE TABLE IF NOT EXISTS metrics (
    id SERIAL PRIMARY KEY,
    metric_name VARCHAR(255),
    area_id INT REFERENCES areas(id),
    value DECIMAL(10,2),
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE INDEX IF NOT EXISTS idx_metrics_area ON metrics(area_id);
