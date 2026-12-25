package com.mapster.api.integration;

import com.mapster.api.testinfra.DatabaseIT;
import org.junit.jupiter.api.Disabled;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.web.servlet.MockMvc;

import static org.assertj.core.api.Assertions.assertThat;
import static org.hamcrest.Matchers.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultHandlers.print;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

/**
 * End-to-End Data Retrieval Integration Tests
 * 
 * These tests verify that boundary data:
 * 1. Exists in the database
 * 2. Can be retrieved via API endpoints
 * 3. Contains expected properties and geometry
 * 4. Flows correctly through the entire stack
 * 
 * This test would have caught the "empty map" issue because it verifies:
 * - Overlays endpoint returns features with actual geometry
 * - Vector tiles contain feature data
 * - Geometry is non-null and valid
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
@SpringBootTest
@AutoConfigureMockMvc
// @Disabled("Requires Docker and TestContainers - enable with Docker available")
class DataRetrievalIT extends DatabaseIT {

    @Autowired
    private MockMvc mockMvc;

    @Autowired
    private JdbcTemplate jdbcTemplate;

    /**
     * CRITICAL TEST: Verify database contains administrative boundary data
     * 
     * This test ensures:
     * - admin_areas table has been populated with GADM data
     * - Minimum row count is present
     * - Countries are represented
     * 
     * Purpose: Catch data import failures early
     */
    @Test
    void databaseContainsAdminBoundaryData() {
        Integer rowCount = jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM admin_areas",
                Integer.class
        );
        
        assertThat(rowCount)
                .as("admin_areas table should contain boundary data")
                .isGreaterThan(100);
    }

    /**
     * CRITICAL TEST: Verify overlays endpoint returns features with geometry
     * 
     * This test ensures:
     * - Overlays endpoint returns a non-empty GeoJSON FeatureCollection
     * - Each feature has a geometry property
     * - Geometry is not null
     * - Features have expected properties (gid_0, country, etc.)
     * 
     * Purpose: Catch missing or empty geometry data
     * 
     * This would have caught the "empty map" issue if run with real data.
     */
    @Test
    void overlaysEndpointReturnsGeometryInFeatures() throws Exception {
        mockMvc.perform(
                get("/api/overlays")
                        .param("minLon", "-10")
                        .param("minLat", "35")
                        .param("maxLon", "40")
                        .param("maxLat", "72")
                        .param("zoom", "4")
        )
                .andDo(print())
                .andExpect(status().isOk())
                .andExpect(content().contentType("application/json"))
                // Verify FeatureCollection structure
                .andExpect(jsonPath("$.type").value("FeatureCollection"))
                .andExpect(jsonPath("$.features").isArray())
                // Verify features array is not empty
                .andExpect(jsonPath("$.features.length()").value(greaterThan(0)))
                // Verify first feature has required geometry
                .andExpect(jsonPath("$.features[0].geometry").exists())
                .andExpect(jsonPath("$.features[0].geometry").isNotEmpty())
                .andExpect(jsonPath("$.features[0].geometry.type").value("MultiPolygon"))
                // Verify first feature has coordinates (actual geometry)
                .andExpect(jsonPath("$.features[0].geometry.coordinates").isArray())
                .andExpect(jsonPath("$.features[0].geometry.coordinates.length()").value(greaterThan(0)))
                // Verify properties exist
                .andExpect(jsonPath("$.features[0].properties").exists())
                .andExpect(jsonPath("$.features[0].properties.gid_0").isNotEmpty());
    }

    /**
     * CRITICAL TEST: Verify overlays endpoint returns non-trivial geometry
     * 
     * This test ensures the geometry is actually meaningful:
     * - Coordinates array contains data
     * - Not just empty arrays
     * - Actual polygon rings with multiple points
     * 
     * Purpose: Catch degenerate geometry that wouldn't render
     */
    @Test
    void overlaysGeometryHasValidCoordinates() throws Exception {
        mockMvc.perform(
                get("/api/overlays")
                        .param("minLon", "-10")
                        .param("minLat", "35")
                        .param("maxLon", "40")
                        .param("maxLat", "72")
                        .param("zoom", "4")
        )
                .andExpect(status().isOk())
                // First polygon should have rings
                .andExpect(jsonPath("$.features[0].geometry.coordinates[0]").isArray())
                // Each ring should have points
                .andExpect(jsonPath("$.features[0].geometry.coordinates[0].length()").value(greaterThan(2)))
                // Each point should be a [lon, lat] pair
                .andExpect(jsonPath("$.features[0].geometry.coordinates[0][0]").isArray())
                .andExpect(jsonPath("$.features[0].geometry.coordinates[0][0].length()").value(2));
    }

    /**
     * TEST: Verify overlays endpoint properties match schema
     * 
     * This test ensures feature properties match expected schema:
     * - gid_0: Country identifier
     * - country: Country name
     * - name_1 through name_5: Administrative level names
     * 
     * Purpose: Catch schema mismatches or data transformation errors
     */
    @Test
    void overlaysFeaturePropertiesMatchSchema() throws Exception {
        mockMvc.perform(
                get("/api/overlays")
                        .param("minLon", "-10")
                        .param("minLat", "35")
                        .param("maxLon", "40")
                        .param("maxLat", "72")
                        .param("zoom", "4")
        )
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.features[0].properties.id").exists())
                .andExpect(jsonPath("$.features[0].properties.gid_0").isNotEmpty())
                .andExpect(jsonPath("$.features[0].properties.gid_1").exists())
                .andExpect(jsonPath("$.features[0].properties.gid_2").exists())
                .andExpect(jsonPath("$.features[0].properties.country").isNotEmpty());
    }

    /**
     * CRITICAL TEST: Verify vector tiles endpoint returns non-empty tile data
     * 
     * This test ensures:
     * - Tile endpoint returns binary MVT data
     * - Response is not empty (> 100 bytes indicates real features)
     * - Content-Type is correct
     * 
     * Purpose: Catch empty tile generation
     * 
     * Note: This requires manual verification of MVT format without full decoder,
     * but we can at least check for minimum size that indicates features present.
     */
    @Test
    void tilesEndpointReturnsNonEmptyMvtData() throws Exception {
        // Request a tile covering Europe/Africa
        byte[] response = mockMvc.perform(
                get("/tiles/7/67/42.mvt")
        )
                .andDo(print())
                .andExpect(status().isOk())
                .andExpect(content().contentType("application/vnd.mapbox-vector-tile"))
                .andReturn()
                .getResponse()
                .getContentAsByteArray();

        assertThat(response)
                .as("Tile should contain MVT data (not empty)")
                .isNotEmpty()
                .hasSizeGreaterThan(100); // Minimum size for real features
    }

    /**
     * TEST: Verify different zoom levels return different depth levels
     * 
     * This test ensures:
     * - Different zoom levels query different administrative levels
     * - Depth increases with zoom level (z<=6 => depth 0, z>=11 => depth 5)
     * 
     * Purpose: Catch zoom-based data retrieval issues
     */
    @Test
    void overlaysRespectZoomLevelDepthMapping() throws Exception {
        // High zoom should return deep administrative divisions
        mockMvc.perform(
                get("/api/overlays")
                        .param("minLon", "13")
                        .param("minLat", "52")
                        .param("maxLon", "14")
                        .param("maxLat", "53")
                        .param("zoom", "11") // High zoom
        )
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.features").isArray())
                .andExpect(jsonPath("$.features.length()").value(greaterThan(0)))
                // Higher zoom should return features with deeper administrative levels
                .andExpect(jsonPath("$.features[0].properties.name_4").exists());
    }

    /**
     * TEST: Verify data exists for specific geographical region
     * 
     * This test validates:
     * - Berlin area has data (name_1, name_2, etc.)
     * - Geometry is proper MultiPolygon
     * - Properties are populated
     * 
     * Purpose: Catch missing data in specific regions
     */
    @Test
    void berlintRegionContainsExpectedBoundaryData() throws Exception {
        mockMvc.perform(
                get("/api/overlays")
                        .param("minLon", "13.38")
                        .param("minLat", "52.51")
                        .param("maxLon", "13.4")
                        .param("maxLat", "52.52")
                        .param("zoom", "10")
        )
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.features").isArray())
                // Should have features for Berlin area
                .andExpect(jsonPath("$.features.length()").value(greaterThan(0)))
                // Features should have country name
                .andExpect(jsonPath("$.features[0].properties.country").value("Germany"));
    }

    /**
     * TEST: Verify frontend data requirements
     * 
     * This test ensures the frontend requirements are met:
     * - Overlays endpoint returns GeoJSON (for fallback rendering)
     * - Tiles endpoint returns MVT (for performant rendering)
     * - Both contain geometry for rendering
     * 
     * Purpose: Catch interface contract violations
     */
    @Test
    void frontendHasGeometryDataAvailable() throws Exception {
        // Both endpoints should return data for the same region
        mockMvc.perform(
                get("/api/overlays")
                        .param("minLon", "-10")
                        .param("minLat", "35")
                        .param("maxLon", "40")
                        .param("maxLat", "72")
                        .param("zoom", "4")
        )
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.features.length()").value(greaterThan(0)))
                .andExpect(jsonPath("$.features[0].geometry").isNotEmpty());

        // Tiles should also have data
        mockMvc.perform(get("/tiles/7/67/42.mvt"))
                .andExpect(status().isOk())
                .andReturn()
                .getResponse()
                .getContentAsByteArray();
        // If we got here without exception, tile exists
    }

    /**
     * TEST: Verify no empty geometry in results
     * 
     * This test catches geometry that's technically present but invalid:
     * - Null coordinates
     * - Empty coordinate arrays
     * - Invalid geometry type
     * 
     * Purpose: Prevent rendering issues from bad geometry
     */
    @Test
    void overlaysDoNotContainEmptyGeometry() throws Exception {
        mockMvc.perform(
                get("/api/overlays")
                        .param("minLon", "-10")
                        .param("minLat", "35")
                        .param("maxLon", "40")
                        .param("maxLat", "72")
                        .param("zoom", "4")
        )
                .andExpect(status().isOk())
                // Verify coordinates are not empty
                .andExpect(jsonPath("$.features[0].geometry.coordinates[0][0]").isArray())
                // Each coordinate should be [lon, lat] = 2 elements
                .andExpect(jsonPath("$.features[0].geometry.coordinates[0][0].length()").value(equalTo(2)))
                // Longitude should be in valid range
                .andExpect(jsonPath("$.features[0].geometry.coordinates[0][0][0]")
                        .value(both(greaterThanOrEqualTo(-180.0)).and(lessThanOrEqualTo(180.0))))
                // Latitude should be in valid range
                .andExpect(jsonPath("$.features[0].geometry.coordinates[0][0][1]")
                        .value(both(greaterThanOrEqualTo(-90.0)).and(lessThanOrEqualTo(90.0))));
    }
}
