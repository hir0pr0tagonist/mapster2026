package com.mapster.api;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.WebMvcTest;
import org.springframework.boot.test.mock.mockito.MockBean;
import org.springframework.test.web.servlet.MockMvc;

import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.delete;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@WebMvcTest(value = BoundaryImportController.class, properties = "MAPSTER_ADMIN_TOKEN=test-token")
class BoundaryImportAuthTest {

    @Autowired
    private MockMvc mockMvc;

    @MockBean
    private BoundaryImportService service;

    @Test
    void rejectsMissingAndWrongToken() throws Exception {
        mockMvc.perform(delete("/admin/boundaries/some-source")).andExpect(status().isUnauthorized());
        mockMvc.perform(delete("/admin/boundaries/some-source").header("X-Admin-Token", "nope"))
            .andExpect(status().isUnauthorized());
        verifyNoInteractions(service);
    }

    @Test
    void acceptsTheConfiguredToken() throws Exception {
        mockMvc.perform(delete("/admin/boundaries/some-source").header("X-Admin-Token", "test-token"))
            .andExpect(status().isOk());
        verify(service).remove("some-source");
    }
}
