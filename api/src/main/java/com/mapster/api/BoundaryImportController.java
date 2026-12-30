package com.mapster.api;

import com.fasterxml.jackson.databind.JsonNode;
import org.springframework.http.HttpStatus;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ResponseStatusException;
import org.springframework.http.ResponseEntity;

import java.util.Map;

/** Admin endpoints; no CORS, and guarded by {@link AdminAuthConfig}. */
@RestController
public class BoundaryImportController {
    private final BoundaryImportService service;

    public BoundaryImportController(BoundaryImportService service) {
        this.service = service;
    }

    public record StageRequest(JsonNode manifest, JsonNode featureCollection) {}

    @PostMapping("/admin/boundary-imports")
    public Map<String, Object> stage(@RequestBody StageRequest request) {
        if (request.manifest() == null || request.featureCollection() == null) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "manifest and featureCollection are required");
        }
        return service.stage(request.manifest(), request.featureCollection());
    }

    @PostMapping("/admin/boundary-imports/{importId}/publish")
    public Map<String, Object> publish(@PathVariable("importId") long importId) {
        return service.publish(importId);
    }

    @DeleteMapping("/admin/boundaries/{source}")
    public Map<String, Object> remove(@PathVariable("source") String source) {
        return service.remove(source);
    }

    @ExceptionHandler(ResponseStatusException.class)
    public ResponseEntity<Map<String, Object>> rejected(ResponseStatusException e) {
        return ResponseEntity.status(e.getStatusCode()).body(Map.of("error", String.valueOf(e.getReason())));
    }
}
