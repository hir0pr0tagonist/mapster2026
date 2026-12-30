-- Areas imported on top of GADM (city districts, neighbourhoods, ...).

CREATE TABLE geo.boundary_import (
    id bigserial PRIMARY KEY,
    source text NOT NULL,
    manifest jsonb NOT NULL,
    report jsonb NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    published_at timestamptz NULL
);

CREATE TABLE geo.boundary_staging (
    import_id bigint NOT NULL REFERENCES geo.boundary_import (id) ON DELETE CASCADE,
    source_id text NOT NULL,
    name text NOT NULL,
    parent_key text NULL,
    inside_fraction double precision NULL,
    geom geometry(MultiPolygon, 4326) NOT NULL,
    PRIMARY KEY (import_id, source_id)
);

CREATE TABLE geo.imported_area (
    area_key text PRIMARY KEY,
    -- Starts high so that vector tile feature ids never collide with admin_areas.id.
    tile_id integer GENERATED ALWAYS AS IDENTITY (START WITH 1000000000),
    parent_key text NOT NULL,
    depth smallint NOT NULL,
    source text NOT NULL,
    source_id text NOT NULL,
    name text NOT NULL,
    area_type text NOT NULL,
    boundary_status text NOT NULL,
    licence text NOT NULL,
    min_zoom smallint NOT NULL,
    import_id bigint NOT NULL REFERENCES geo.boundary_import (id),
    geom geometry(MultiPolygon, 4326) NOT NULL,
    UNIQUE (source, source_id)
);

CREATE INDEX imported_area_geom_idx ON geo.imported_area USING gist (geom);
CREATE INDEX imported_area_parent_idx ON geo.imported_area (parent_key);

-- Bumped on every publish so that cached map tiles are replaced.
CREATE TABLE geo.boundary_version (version bigint NOT NULL);
INSERT INTO geo.boundary_version (version) VALUES (0);

CREATE FUNCTION geo.child_area_key(parent_key text, child_id text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT array_to_string(
           parts || array_fill(''::text, ARRAY[greatest(6 - cardinality(parts), 0)]), '|')
  FROM (SELECT array_remove(string_to_array(parent_key, '|'), '') || child_id AS parts) p;
$$;

CREATE FUNCTION geo.key_depth(area_key text) RETURNS smallint
LANGUAGE sql IMMUTABLE AS $$
  SELECT (cardinality(array_remove(string_to_array(area_key, '|'), '')) - 1)::smallint;
$$;

-- Must also run after the GADM import job, which truncates the closure table.
CREATE FUNCTION geo.rebuild_imported_ancestors() RETURNS void
LANGUAGE sql AS $$
  DELETE FROM geo.admin_area_ancestors
  WHERE area_key IN (SELECT area_key FROM geo.imported_area);

  WITH RECURSIVE chain AS (
    SELECT area_key, depth, area_key AS ancestor_key, depth AS ancestor_depth, parent_key, 0 AS distance
    FROM geo.imported_area
    UNION ALL
    SELECT c.area_key, c.depth, p.area_key, p.depth, p.parent_key, c.distance + 1
    FROM chain c JOIN geo.imported_area p ON p.area_key = c.parent_key
  )
  INSERT INTO geo.admin_area_ancestors (area_key, area_depth, ancestor_key, ancestor_depth, distance)
  SELECT area_key, depth, ancestor_key, ancestor_depth, distance FROM chain
  UNION ALL
  SELECT c.area_key, c.depth, a.ancestor_key, a.ancestor_depth, c.distance + 1 + a.distance
  FROM chain c JOIN geo.admin_area_ancestors a ON a.area_key = c.parent_key
  WHERE NOT EXISTS (SELECT 1 FROM geo.imported_area i WHERE i.area_key = c.parent_key);
$$;
