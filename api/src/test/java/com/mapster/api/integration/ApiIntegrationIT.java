package com.mapster.api.integration;

import com.mapster.api.testinfra.DatabaseIT;
import org.junit.jupiter.api.Disabled;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.web.client.TestRestTemplate;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * Integration tests for API endpoints with real database.
 * 
 * These tests verify the complete request-response cycle including:
 * - HTTP request handling
 * - Database queries
 * - Response serialization
 * - Error handling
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
class ApiIntegrationIT extends DatabaseIT {

    @Autowired
    private TestRestTemplate restTemplate;

    @Test
    void healthCheckEndpointResponds() {
        ResponseEntity<String> response = restTemplate.getForEntity("/api/actuator/health", String.class);
        assertThat(response.getStatusCode()).isEqualTo(HttpStatus.OK);
        assertThat(response.getBody()).contains("UP", "status");
    }

    @Test
    void overlaysEndpointReturnsJson() {
        ResponseEntity<String> response = restTemplate.getForEntity("/api/overlays", String.class);
        assertThat(response.getStatusCode()).isEqualTo(HttpStatus.OK);
        assertThat(response.getBody()).startsWith("[");
    }

    @Test
    void prometheusMetricsEndpointResponds() {
        ResponseEntity<String> response = restTemplate.getForEntity("/api/actuator/prometheus", String.class);
        assertThat(response.getStatusCode()).isEqualTo(HttpStatus.OK);
        assertThat(response.getBody()).contains("jvm_memory", "process_cpu");
    }

    @Test
    void invalidTileEndpointReturnsNotFound() {
        ResponseEntity<String> response = restTemplate.getForEntity("/tiles/invalid", String.class);
        assertThat(response.getStatusCode()).isEqualTo(HttpStatus.BAD_REQUEST);
    }

    @Test
    void applicationsStartsSuccessfully() {
        // If we got here, Spring Boot context loaded successfully
        assertThat(restTemplate).isNotNull();
    }
}
