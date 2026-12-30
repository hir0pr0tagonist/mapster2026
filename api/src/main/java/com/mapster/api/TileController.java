package com.mapster.api;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.http.CacheControl;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.web.bind.annotation.CrossOrigin;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestHeader;
import org.springframework.web.bind.annotation.RestController;

import java.util.Objects;

@RestController
public class TileController {
    private static final Logger logger = LoggerFactory.getLogger(TileController.class);

    // Vector tiles are best-effort cacheable because boundaries are mostly static.
    // Clients must revalidate: publishing boundaries changes the ETag.
    private static final CacheControl TILE_CACHE = CacheControl.noCache().cachePublic();

    @Autowired
    private JdbcTemplate jdbcTemplate;

    @CrossOrigin(origins = "*")
    @GetMapping(value = "/tiles/{z}/{x}/{y}.mvt")
    public ResponseEntity<byte[]> getTile(
            @PathVariable("z") int z,
            @PathVariable("x") int x,
            @PathVariable("y") int y,
            @RequestHeader(value = "If-None-Match", required = false) String ifNoneMatch
    ) {
        // Map zoom 6..11 => depth 0..5 (same as GeoJSON endpoint)
        int depth = ZoomDepthMapper.depthForTileZoom(z);

        // v: bump when tile contents change, otherwise clients keep their cached tiles.
        Long boundaryVersion = jdbcTemplate.queryForObject("SELECT version FROM geo.boundary_version", Long.class);
        String etag = String.format("W/\"z=%d&x=%d&y=%d&depth=%d&v=3.%d\"", z, x, y, depth,
                Objects.requireNonNullElse(boundaryVersion, 0L));
        if (ifNoneMatch != null && ifNoneMatch.equals(etag)) {
            return ResponseEntity.status(HttpStatus.NOT_MODIFIED)
                    .eTag(etag)
                    .cacheControl(TILE_CACHE)
                    .build();
        }

        // Build MVT using PostGIS; filter using bbox in 4326 for index usage, then transform for MVT geometry.
        // - ST_TileEnvelope returns WebMercator bounds (3857).
        // - We transform that to 4326 for fast GiST index filtering.
        // - ST_AsMVTGeom clips to tile bounds.
        StringBuilder sql = new StringBuilder();
        sql.append("WITH bounds AS (");
        // IMPORTANT: use the 3-arg overload; passing NULL bounds explicitly can yield NULL.
        sql.append("  SELECT ST_TileEnvelope(?, ?, ?) AS b3857");
        sql.append("), env AS (");
        sql.append("  SELECT ST_Transform(bounds.b3857, 4326) AS b4326 FROM bounds");
        sql.append("), candidates AS (");
        sql.append("  SELECT ");
        sql.append("    a.id,");
        sql.append("    a.gid_0, a.gid_1, a.gid_2, a.gid_3, a.gid_4, a.gid_5,");
        sql.append("    geo.area_key(a.gid_0, a.gid_1, a.gid_2, a.gid_3, a.gid_4, a.gid_5) AS area_key,");
        sql.append("    a.country AS name_0,");
        sql.append("    a.name_1, a.name_2, a.name_3, a.name_4, a.name_5,");
        sql.append("    geo.area_depth(a.gid_1, a.gid_2, a.gid_3, a.gid_4, a.gid_5) AS a_depth,");
        sql.append("    a.geom, FALSE AS imported ");
        sql.append("  FROM admin_areas a, env ");
        sql.append("  WHERE a.geom && env.b4326 ");
        sql.append("    AND ST_Intersects(a.geom, env.b4326) ");
        sql.append("    AND a.country IS NOT NULL ");
        sql.append("    AND geo.area_depth(a.gid_1, a.gid_2, a.gid_3, a.gid_4, a.gid_5) <= ").append(depth);
        sql.append("  UNION ALL ");
        sql.append("  SELECT i.tile_id, NULL, NULL, NULL, NULL, NULL, NULL, i.area_key, i.name, ");
        sql.append("    NULL, NULL, NULL, NULL, NULL, i.depth, i.geom, TRUE ");
        sql.append("  FROM geo.imported_area i, env ");
        sql.append("  WHERE i.geom && env.b4326 AND ST_Intersects(i.geom, env.b4326) AND i.min_zoom <= ").append(z);
        sql.append("), mvt AS (");
        sql.append("  SELECT DISTINCT ON (c.area_key) ");
        sql.append("    c.id,");
        sql.append("    c.gid_0, c.gid_1, c.gid_2, c.gid_3, c.gid_4, c.gid_5,");
        sql.append("    c.area_key,");
        sql.append("    c.name_0, c.name_1, c.name_2, c.name_3, c.name_4, c.name_5,");
        // Fidelity tuning: as we zoom out, simplify geometry more aggressively.
        // IMPORTANT for performance: simplify *after* ST_AsMVTGeom clipping (tile-local coordinates).
        // Doing heavy topology-preserving simplification in EPSG:3857 per feature made some tiles extremely slow.
        // The epsilons below are in tile units (0..4096), not meters.
        sql.append("    ST_AsMVTGeom(ST_Transform(c.geom, 3857), bounds.b3857, 4096, 64, true) AS geom_raw ");
        sql.append("  FROM candidates c, bounds ");
        // Draw an area unless something inside it is also shallow enough, so shallow branches leave no holes.
        sql.append("  WHERE (c.imported OR c.a_depth = ").append(depth);
        sql.append("    OR NOT EXISTS (SELECT 1 FROM geo.admin_area_ancestors h ");
        sql.append("      WHERE h.ancestor_key = c.area_key AND h.distance > 0 ");
        sql.append("      AND NOT EXISTS (SELECT 1 FROM geo.imported_area x WHERE x.area_key = h.area_key) ");
        sql.append("      AND h.area_depth <= ").append(depth).append(")) ");
        // An imported area that is visible at this zoom replaces everything above it.
        sql.append("    AND NOT EXISTS (SELECT 1 FROM geo.admin_area_ancestors h ");
        sql.append("      JOIN geo.imported_area d ON d.area_key = h.area_key ");
        sql.append("      WHERE h.ancestor_key = c.area_key AND h.distance > 0 AND d.min_zoom <= ").append(z).append(") ");
        sql.append("  ORDER BY c.area_key, c.id");
        sql.append("), mvt_simplified AS (");
        sql.append("  SELECT ");
        sql.append("    id, gid_0, gid_1, gid_2, gid_3, gid_4, gid_5, area_key, ");
        sql.append("    name_0, name_1, name_2, name_3, name_4, name_5, ");
        String geomExpr = switch (depth) {
            case 0 -> "ST_Simplify(geom_raw, 12)";
            case 1 -> "ST_Simplify(geom_raw, 8)";
            case 2 -> "ST_Simplify(geom_raw, 6)";
            case 3 -> "ST_Simplify(geom_raw, 4)";
            case 4 -> "ST_Simplify(geom_raw, 2)";
            default -> "geom_raw";
        };
        sql.append("    ").append(geomExpr).append(" AS geom ");
        sql.append("  FROM mvt ");
        sql.append(") ");
        // Ensure vector-tile features have a stable feature id so MapLibre feature-state works.
        // (We keep the 'id' property too, but this sets the MVT feature id explicitly.)
        sql.append("SELECT COALESCE(ST_AsMVT(mvt_simplified, 'admin', 4096, 'geom', 'id'), ''::bytea) ");
        sql.append("FROM mvt_simplified ");
        sql.append("WHERE mvt_simplified.geom IS NOT NULL;");

        try {
            logger.info("[DEBUG] getTile z={}, x={}, y={}, depth={}", z, x, y, depth);
            byte[] tile = jdbcTemplate.queryForObject(sql.toString(), byte[].class, z, x, y);
            if (tile == null) tile = new byte[0];

            HttpHeaders headers = new HttpHeaders();
            headers.setContentType(MediaType.parseMediaType("application/vnd.mapbox-vector-tile"));
            headers.set("Content-Disposition", "inline");

            return ResponseEntity.ok()
                    .headers(headers)
                    .eTag(etag)
                    .cacheControl(TILE_CACHE)
                    .body(tile);
        } catch (Exception e) {
            logger.error("[ERROR] Exception in tile SQL: {}", e.getMessage(), e);
            return ResponseEntity.ok()
                    .contentType(MediaType.parseMediaType("application/vnd.mapbox-vector-tile"))
                    .cacheControl(CacheControl.noStore())
                    .body(new byte[0]);
        }
    }
}
