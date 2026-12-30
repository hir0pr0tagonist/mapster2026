package com.mapster.api;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;

import java.util.Optional;

@Service
public class AreaAssignmentService {
    private final JdbcTemplate jdbcTemplate;

    public AreaAssignmentService(JdbcTemplate jdbcTemplate) {
        this.jdbcTemplate = jdbcTemplate;
    }

    public record Assignment(String areaKey, short depth) {}

    public Optional<Assignment> assignByPoint(double lon, double lat) {
        // Prefer the most detailed area that contains the point.
        // Note: admin_areas is recreated by the import job, so we use gid_* derived keys (geo.area_key).
        String sql = """
            WITH pt AS (SELECT ST_SetSRID(ST_MakePoint(?, ?), 4326) AS geom)
            SELECT area_key, depth FROM (
              SELECT
                geo.area_key(a.gid_0, a.gid_1, a.gid_2, a.gid_3, a.gid_4, a.gid_5) AS area_key,
                geo.area_depth(a.gid_1, a.gid_2, a.gid_3, a.gid_4, a.gid_5) AS depth
              FROM public.admin_areas a, pt
              WHERE ST_Covers(a.geom, pt.geom)
              UNION ALL
              SELECT i.area_key, i.depth FROM geo.imported_area i, pt WHERE ST_Covers(i.geom, pt.geom)
            ) candidates
            ORDER BY depth DESC
            LIMIT 1
            """;

        return jdbcTemplate.query(sql, rs -> {
            if (!rs.next()) return Optional.empty();
            return Optional.of(new Assignment(rs.getString("area_key"), rs.getShort("depth")));
        }, lon, lat);
    }
}
