package com.mapster.api.integration;

import com.mapster.api.testinfra.DatabaseIT;
import org.junit.jupiter.api.Disabled;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.jdbc.core.JdbcTemplate;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * Integration tests for database connectivity and GIS operations.
 * 
 * These tests verify that:
 * - Database connection is working
 * - PostGIS extension is available
 * - Spatial queries work correctly
 * - Data can be persisted and retrieved
 * 
 * Note: Test naming convention *IT.java indicates Integration Test
 * 
 * REQUIREMENT: Docker must be available to run these tests.
 * Uses TestContainers to spin up PostgreSQL+PostGIS automatically.
 * 
 * Run with: mvn verify
 * Skip with: mvn verify -DskipITs
 * 
 * These tests are disabled in environments without Docker.
 */
@Disabled("Requires Docker and TestContainers - enable with Docker available")
class DatabaseIntegrationIT extends DatabaseIT {

    @Autowired
    private JdbcTemplate jdbcTemplate;

    @Test
    void databaseConnectionIsWorking() {
        Integer result = jdbcTemplate.queryForObject("SELECT 1", Integer.class);
        assertThat(result).isEqualTo(1);
    }

    @Test
    void postgisExtensionIsAvailable() {
        Boolean postgisInstalled = jdbcTemplate.queryForObject(
                "SELECT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'postgis')",
                Boolean.class
        );
        assertThat(postgisInstalled).isTrue();
    }

    @Test
    void canQuerySpatialData() {
        // Query test data inserted by test-init.sql
        Integer areaCount = jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM areas",
                Integer.class
        );
        assertThat(areaCount).isEqualTo(2);
    }

    @Test
    void spatialFunctionsWork() {
        // Test PostGIS functions
        Double area = jdbcTemplate.queryForObject(
                "SELECT ST_Area(geom::geography) FROM areas WHERE adm_level = 0 LIMIT 1",
                Double.class
        );
        assertThat(area).isGreaterThan(0);
    }

    @Test
    void canPersistAndRetrieveSpatialData() {
        // Insert test geometry
        int updated = jdbcTemplate.update(
                "INSERT INTO areas (adm_level, name, geom) VALUES (?, ?, ST_GeomFromText(?, 4326))",
                2, "Test Area", "MULTIPOLYGON(((0 0, 2 0, 2 2, 0 2, 0 0)))"
        );
        assertThat(updated).isEqualTo(1);

        // Retrieve and verify
        String name = jdbcTemplate.queryForObject(
                "SELECT name FROM areas WHERE adm_level = 2",
                String.class
        );
        assertThat(name).isEqualTo("Test Area");
    }

    @Test
    void spatialIndexesExist() {
        Boolean indexExists = jdbcTemplate.queryForObject(
                "SELECT EXISTS (SELECT 1 FROM pg_indexes WHERE indexname = 'idx_areas_geom')",
                Boolean.class
        );
        assertThat(indexExists).isTrue();
    }

    @Test
    void flywayMigrationsRan() {
        // Verify that the schema_version table exists (created by Flyway)
        Boolean schemaVersionExists = jdbcTemplate.queryForObject(
                "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name = 'flyway_schema_history')",
                Boolean.class
        );
        assertThat(schemaVersionExists).isTrue();
    }
}
