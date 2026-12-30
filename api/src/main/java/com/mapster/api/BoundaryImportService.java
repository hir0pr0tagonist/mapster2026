package com.mapster.api;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.server.ResponseStatusException;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

/** Stages, checks and publishes boundaries imported on top of the GADM areas. */
@Service
public class BoundaryImportService {
    // The area type decides from which zoom level an area is drawn.
    private static final Map<String, Integer> MIN_ZOOM_BY_TYPE = Map.of("district", 9, "neighbourhood", 11);
    private static final Set<String> BOUNDARY_STATUSES = Set.of("official", "statistical", "informal");
    private static final Pattern SOURCE = Pattern.compile("[a-z0-9][a-z0-9-]{1,62}");
    private static final Pattern SOURCE_ID = Pattern.compile("[A-Za-z0-9_.-]{1,64}");
    private static final int MAX_FEATURES = 20_000;

    // Parameters: parent source (or null), parent area key (or null).
    private static final String PARENTS = """
        parents AS (
          SELECT area_key, ST_Union(geom) AS geom FROM (
            SELECT area_key, geom FROM geo.imported_area WHERE source = CAST(? AS text)
            UNION ALL
            SELECT area_key, geom FROM geo.admin_areas WHERE area_key = CAST(? AS text)
          ) p GROUP BY area_key
        )
        """;

    private final JdbcTemplate jdbcTemplate;
    private final ObjectMapper objectMapper;

    public BoundaryImportService(JdbcTemplate jdbcTemplate, ObjectMapper objectMapper) {
        this.jdbcTemplate = jdbcTemplate;
        this.objectMapper = objectMapper;
    }

    @Transactional
    public Map<String, Object> stage(JsonNode manifest, JsonNode featureCollection) {
        String source = required(manifest, "source");
        if (!SOURCE.matcher(source).matches()) throw bad("source must be lower-case letters, digits and hyphens");
        String idField = required(manifest, "idField");
        String nameField = required(manifest, "nameField");
        required(manifest, "licence");
        if (!MIN_ZOOM_BY_TYPE.containsKey(required(manifest, "areaType"))) {
            throw bad("areaType must be one of " + MIN_ZOOM_BY_TYPE.keySet());
        }
        if (!BOUNDARY_STATUSES.contains(required(manifest, "boundaryStatus"))) {
            throw bad("boundaryStatus must be one of " + BOUNDARY_STATUSES);
        }
        String parentSource = manifest.path("parent").path("source").asText(null);
        String parentAreaKey = manifest.path("parent").path("areaKey").asText(null);
        if ((parentSource == null) == (parentAreaKey == null)) {
            throw bad("parent needs exactly one of 'source' or 'areaKey'");
        }
        if (source.equals(parentSource)) throw bad("a source cannot be its own parent");

        String crs = featureCollection.path("crs").path("properties").path("name").asText("");
        if (!crs.isEmpty() && !crs.endsWith("CRS84") && !crs.endsWith("EPSG::4326") && !crs.endsWith("EPSG:4326")) {
            throw bad("coordinates must be WGS84 (EPSG:4326), got " + crs);
        }
        JsonNode features = featureCollection.path("features");
        if (!features.isArray() || features.isEmpty() || features.size() > MAX_FEATURES) {
            throw bad("expected a FeatureCollection with 1.." + MAX_FEATURES + " features");
        }

        Long importId = jdbcTemplate.queryForObject(
            "INSERT INTO geo.boundary_import (source, manifest) VALUES (?, ?::jsonb) RETURNING id",
            Long.class, source, manifest.toString());

        Set<String> ids = new HashSet<>();
        int repaired = 0;
        for (JsonNode feature : features) {
            String id = feature.path("properties").path(idField).asText("");
            String name = feature.path("properties").path(nameField).asText("");
            if (!SOURCE_ID.matcher(id).matches()) throw bad("missing or unusable value in idField: '" + id + "'");
            if (name.isBlank()) throw bad("feature " + id + " has no value in nameField");
            if (!ids.add(id)) throw bad("duplicate id " + id);
            String geometry = feature.path("geometry").toString();
            String type = feature.path("geometry").path("type").asText("");
            if (!type.equals("Polygon") && !type.equals("MultiPolygon")) throw bad("feature " + id + " is not a polygon");

            Boolean valid = jdbcTemplate.queryForObject(
                """
                INSERT INTO geo.boundary_staging (import_id, source_id, name, geom)
                VALUES (?, ?, ?, ST_Multi(ST_CollectionExtract(ST_MakeValid(ST_SetSRID(ST_GeomFromGeoJSON(?), 4326)), 3)))
                RETURNING ST_IsValid(ST_SetSRID(ST_GeomFromGeoJSON(?), 4326))
                """,
                Boolean.class, importId, id, name, geometry, geometry);
            if (!Boolean.TRUE.equals(valid)) repaired++;
        }

        jdbcTemplate.update(
            "WITH " + PARENTS + """
            , best AS (
              SELECT DISTINCT ON (s.source_id) s.source_id, p.area_key,
                     ST_Area(ST_Intersection(p.geom, s.geom)) / NULLIF(ST_Area(s.geom), 0) AS fraction
              FROM geo.boundary_staging s JOIN parents p ON ST_Intersects(p.geom, s.geom)
              WHERE s.import_id = ?
              ORDER BY s.source_id, fraction DESC
            )
            UPDATE geo.boundary_staging s SET parent_key = best.area_key, inside_fraction = best.fraction
            FROM best WHERE s.import_id = ? AND s.source_id = best.source_id
            """,
            parentSource, parentAreaKey, importId, importId);

        Map<String, Object> report = check(importId, source, parentSource, parentAreaKey, repaired);
        jdbcTemplate.update("UPDATE geo.boundary_import SET report = ?::jsonb WHERE id = ?", json(report), importId);
        return report;
    }

    private Map<String, Object> check(long importId, String source, String parentSource, String parentAreaKey, int repaired) {
        List<String> errors = new ArrayList<>();
        List<String> warnings = new ArrayList<>();
        if (repaired > 0) warnings.add(repaired + " invalid geometries were repaired");

        List<String> orphans = jdbcTemplate.queryForList(
            "SELECT name FROM geo.boundary_staging WHERE import_id = ? AND (parent_key IS NULL OR inside_fraction < 0.9) ORDER BY name",
            String.class, importId);
        if (!orphans.isEmpty()) errors.add("less than 90% inside a parent: " + String.join(", ", orphans));

        List<String> overlaps = jdbcTemplate.queryForList(
            """
            SELECT a.name || ' / ' || b.name
            FROM geo.boundary_staging a JOIN geo.boundary_staging b
              ON a.import_id = b.import_id AND a.source_id < b.source_id AND ST_Intersects(a.geom, b.geom)
            WHERE a.import_id = ?
              AND ST_Area(ST_Intersection(a.geom, b.geom)) > 0.01 * LEAST(ST_Area(a.geom), ST_Area(b.geom))
            """,
            String.class, importId);
        if (!overlaps.isEmpty()) errors.add("overlapping areas: " + String.join(", ", overlaps));

        List<Map<String, Object>> parents = jdbcTemplate.queryForList(
            "WITH " + PARENTS + """
            SELECT p.area_key AS "parentKey", count(s.source_id) AS children,
                   round((100 * ST_Area(ST_Intersection(ST_Union(s.geom), p.geom)) / ST_Area(p.geom))::numeric, 2) AS "coveredPercent",
                   round((100 * (1 - min(s.inside_fraction)))::numeric, 2) AS "maxTrimmedPercent"
            FROM parents p JOIN geo.boundary_staging s ON s.parent_key = p.area_key AND s.import_id = ?
            GROUP BY p.area_key, p.geom ORDER BY p.area_key
            """,
            parentSource, parentAreaKey, importId);
        long incomplete = parents.stream()
            .filter(p -> ((Number) p.get("coveredPercent")).doubleValue() < 99).count();
        if (incomplete > 0) warnings.add(incomplete + " parents are less than 99% covered");

        Map<String, Object> changes = jdbcTemplate.queryForMap(
            """
            SELECT count(*) FILTER (WHERE a.source_id IS NULL) AS added,
                   count(*) FILTER (WHERE a.source_id IS NOT NULL AND s.source_id IS NOT NULL) AS existing,
                   count(*) FILTER (WHERE s.source_id IS NULL) AS removed
            FROM (SELECT source_id FROM geo.boundary_staging WHERE import_id = ?) s
            FULL JOIN (SELECT source_id FROM geo.imported_area WHERE source = ?) a USING (source_id)
            """,
            importId, source);

        Map<String, Object> report = new LinkedHashMap<>();
        report.put("importId", importId);
        report.put("source", source);
        report.put("areas", jdbcTemplate.queryForObject(
            "SELECT count(*) FROM geo.boundary_staging WHERE import_id = ?", Long.class, importId));
        report.put("changes", changes);
        report.put("parents", parents);
        report.put("errors", errors);
        report.put("warnings", warnings);
        return report;
    }

    /** Replaces everything published for the import's source. Publishing an older import again rolls back. */
    @Transactional
    public Map<String, Object> publish(long importId) {
        jdbcTemplate.execute("SELECT pg_advisory_xact_lock(hashtext('boundary_publish'))");
        List<Map<String, Object>> rows = jdbcTemplate.queryForList(
            """
            SELECT source, manifest ->> 'areaType' AS area_type, manifest ->> 'boundaryStatus' AS status,
                   manifest ->> 'licence' AS licence,
                   jsonb_array_length(report -> 'errors') AS errors
            FROM geo.boundary_import WHERE id = ?
            """,
            importId);
        if (rows.isEmpty()) throw new ResponseStatusException(HttpStatus.NOT_FOUND, "no such import");
        Map<String, Object> row = rows.get(0);
        if (((Number) row.get("errors")).intValue() > 0) throw conflict("the import has errors");
        String source = (String) row.get("source");
        String areaType = (String) row.get("area_type");

        // Keys embed the parent's key, so an area with children must not disappear or move.
        Long broken = jdbcTemplate.queryForObject(
            """
            SELECT count(*) FROM geo.imported_area a
            WHERE a.source = ?
              AND EXISTS (SELECT 1 FROM geo.imported_area c WHERE c.parent_key = a.area_key)
              AND NOT EXISTS (
                SELECT 1 FROM geo.boundary_staging s
                WHERE s.import_id = ? AND s.source_id = a.source_id AND s.parent_key = a.parent_key)
            """,
            Long.class, source, importId);
        if (broken != null && broken > 0) throw conflict(broken + " areas with children would be removed or moved");

        deleteClosureRows(source);
        jdbcTemplate.update(
            """
            DELETE FROM geo.imported_area a WHERE a.source = ? AND NOT EXISTS (
              SELECT 1 FROM geo.boundary_staging s
              WHERE s.import_id = ? AND s.source_id = a.source_id AND s.parent_key = a.parent_key)
            """,
            source, importId);

        int published = jdbcTemplate.update(
            """
            WITH parents AS (
              SELECT k.parent_key AS area_key, ST_Union(g.geom) AS geom
              FROM (SELECT DISTINCT parent_key FROM geo.boundary_staging WHERE import_id = ?) k
              JOIN LATERAL (
                SELECT geom FROM geo.imported_area WHERE area_key = k.parent_key
                UNION ALL
                SELECT geom FROM geo.admin_areas WHERE area_key = k.parent_key
              ) g ON true
              GROUP BY k.parent_key
            )
            INSERT INTO geo.imported_area (area_key, parent_key, depth, source, source_id, name,
              area_type, boundary_status, licence, min_zoom, import_id, geom)
            SELECT geo.child_area_key(s.parent_key, ? || ':' || s.source_id), s.parent_key,
                   geo.key_depth(s.parent_key) + 1, ?, s.source_id, s.name, ?, ?, ?, ?, s.import_id,
                   ST_Multi(ST_CollectionExtract(ST_Intersection(s.geom, p.geom), 3))
            FROM geo.boundary_staging s JOIN parents p ON p.area_key = s.parent_key
            WHERE s.import_id = ?
            ON CONFLICT (source, source_id) DO UPDATE
              SET name = EXCLUDED.name, area_type = EXCLUDED.area_type,
                  boundary_status = EXCLUDED.boundary_status, licence = EXCLUDED.licence,
                  min_zoom = EXCLUDED.min_zoom, import_id = EXCLUDED.import_id, geom = EXCLUDED.geom
            """,
            importId, source, source, areaType, row.get("status"), row.get("licence"),
            MIN_ZOOM_BY_TYPE.get(areaType), importId);

        Long staged = jdbcTemplate.queryForObject(
            "SELECT count(*) FROM geo.boundary_staging WHERE import_id = ?", Long.class, importId);
        if (staged == null || staged != published) throw conflict("a parent area no longer exists; stage the file again");

        jdbcTemplate.update("UPDATE geo.boundary_import SET published_at = now() WHERE id = ?", importId);
        finishChange();
        return Map.of("importId", importId, "source", source, "published", published);
    }

    @Transactional
    public Map<String, Object> remove(String source) {
        jdbcTemplate.execute("SELECT pg_advisory_xact_lock(hashtext('boundary_publish'))");
        Long dependants = jdbcTemplate.queryForObject(
            """
            SELECT count(*) FROM geo.imported_area c JOIN geo.imported_area p ON p.area_key = c.parent_key
            WHERE p.source = ? AND c.source <> p.source
            """,
            Long.class, source);
        if (dependants != null && dependants > 0) throw conflict("remove the " + dependants + " child areas first");
        deleteClosureRows(source);
        int removed = jdbcTemplate.update("DELETE FROM geo.imported_area WHERE source = ?", source);
        finishChange();
        return Map.of("source", source, "removed", removed);
    }

    private void deleteClosureRows(String source) {
        jdbcTemplate.update(
            "DELETE FROM geo.admin_area_ancestors WHERE area_key IN (SELECT area_key FROM geo.imported_area WHERE source = ?)",
            source);
    }

    private void finishChange() {
        jdbcTemplate.execute("SELECT geo.rebuild_imported_ancestors()");
        jdbcTemplate.update("UPDATE geo.boundary_version SET version = version + 1");
    }

    private String json(Object value) {
        try {
            return objectMapper.writeValueAsString(value);
        } catch (JsonProcessingException e) {
            throw new IllegalStateException(e);
        }
    }

    private static String required(JsonNode manifest, String field) {
        String value = manifest.path(field).asText("");
        if (value.isBlank()) throw bad("manifest field '" + field + "' is required");
        return value;
    }

    private static ResponseStatusException bad(String message) {
        return new ResponseStatusException(HttpStatus.BAD_REQUEST, message);
    }

    private static ResponseStatusException conflict(String message) {
        return new ResponseStatusException(HttpStatus.CONFLICT, message);
    }
}
