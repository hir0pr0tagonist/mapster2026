package com.mapster.api.contract;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.result.MockMvcResultHandlers;

import static org.hamcrest.Matchers.containsString;
import static org.hamcrest.Matchers.startsWith;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

/**
 * Contract/System tests for API specifications.
 * 
 * These tests define the contract (expected behavior) of API endpoints:
 * - Response status codes
 * - Response content types
 * - Response structure
 * - Error handling
 * 
 * Note: Test naming convention *IT.java indicates Integration Test
 * Run with: mvn verify
 */
@SpringBootTest(classes = {org.springframework.boot.SpringApplication.class})
@AutoConfigureMockMvc
class ApiContractIT {

    @Autowired
    private MockMvc mockMvc;

    @Test
    void healthEndpointContract() throws Exception {
        mockMvc.perform(get("/api/actuator/health"))
                .andDo(MockMvcResultHandlers.print())
                .andExpect(status().isOk())
                .andExpect(content().contentType("application/json"))
                .andExpect(jsonPath("$.status").exists());
    }

    @Test
    void overlaysEndpointReturnsArrayOfObjects() throws Exception {
        mockMvc.perform(get("/api/overlays"))
                .andExpect(status().isOk())
                .andExpect(content().contentType("application/json"))
                .andExpect(jsonPath("$").isArray());
    }

    @Test
    void prometheusMetricsEndpointProducesPrometheusFormat() throws Exception {
        mockMvc.perform(get("/api/actuator/prometheus"))
                .andExpect(status().isOk())
                .andExpect(content().string(containsString("jvm_")))
                .andExpect(content().string(containsString("process_")));
    }

    @Test
    void tileEndpointProducesMapboxVectorTiles() throws Exception {
        mockMvc.perform(get("/tiles/0/0/0.mvt"))
                .andExpect(status().isOk())
                .andExpect(content().contentType("application/vnd.mapbox-vector-tile"));
    }

    @Test
    void missingEndpointReturns404() throws Exception {
        mockMvc.perform(get("/api/nonexistent"))
                .andExpect(status().isNotFound());
    }

    @Test
    void invalidTileCoordinatesReturnBadRequest() throws Exception {
        mockMvc.perform(get("/tiles/invalid/0/0.mvt"))
                .andExpect(status().isBadRequest());
    }
}
