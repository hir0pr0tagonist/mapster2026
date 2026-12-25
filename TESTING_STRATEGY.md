# Mapster Testing Strategy
**December 2026** | **Version 2.0**

## Table of Contents
1. [Overview](#overview)
2. [Test Pyramid](#test-pyramid)
3. [Test Types & Coverage](#test-types--coverage)
4. [Running Tests](#running-tests)
5. [Test Organization](#test-organization)
6. [Best Practices](#best-practices)
7. [CI/CD Integration](#cicd-integration)
8. [Coverage Goals](#coverage-goals)

---

## Overview

Mapster employs a comprehensive testing strategy covering multiple layers:
- **Unit Tests** (fast, isolated, mock dependencies)
- **Component Tests** (single component with mocked dependencies)
- **Integration Tests** (multiple components, real database via TestContainers)
- **System/Contract Tests** (full API stack, verify contracts)
- **Code Coverage** (JaCoCo reports)

### Test Files Location
```
api/src/test/java/com/mapster/api/
├── *Test.java                      # Unit/Component tests (run by Surefire)
├── integration/
│   ├── *IT.java                    # Integration tests (run by Failsafe)
│   └── testinfra/
│       └── DatabaseIT.java         # Base class for DB tests with TestContainers
└── contract/
    └── *IT.java                    # API contract tests (run by Failsafe)

api/src/test/resources/
├── test-init.sql                   # Database initialization for TestContainers
└── application-test.properties     # Test-specific Spring configuration
```

---

## Test Pyramid

```
        ▲
       ╱│╲       System Tests (Few)
      ╱ │ ╲      - Full stack validation
     ╱──────╲    - API contracts
    ╱  ││  ╲    - Performance verification
   ╱───────────╲ 
  ╱   Integration  ╲    Integration Tests (Some)
 ╱  ║  Tests  ║   ╲   - Database layer
╱────╱──────────╲────╲  - Multi-component
│  Component Tests   │  - Real dependencies
│     (Several)      │
╰──┬──────────────┬──╯  Component Tests (Several)
  │ Unit Tests    │     - MockMvc tests
  │ (Many)        │     - Mocked dependencies
  │ Fast          │     - Single component
  ▼ Isolated      ▼
```

---

## Test Types & Coverage

### 1. Unit Tests (Fastest, Most Isolated)
**Location:** `*Test.java`  
**Framework:** JUnit 5, Mockito, AssertJ  
**Run By:** Maven Surefire  
**Speed:** <100ms per test  

**Example:** `TileControllerTest.java`
```java
@WebMvcTest(TileController.class)
class TileControllerTest {
    @MockBean
    private JdbcTemplate jdbcTemplate;
    
    @Test
    void returnsMvtWithContentType() { ... }
}
```

**What They Test:**
- ✅ Single method/component logic
- ✅ Error handling
- ✅ Edge cases
- ✅ Formatting and transformations

**Current Coverage:**
- TileControllerTest.java
- AreaMetricsControllerTest.java
- MetricsControllerTest.java
- ZoomDepthMapperTest.java
- OverlayControllerTest.java
- IngestionControllerTest.java
- WebIndexContractTest.java

### 2. Component Tests (Some Dependencies)
**Location:** `*Test.java` with `@WebMvcTest`  
**Framework:** Spring Test, MockMvc, Mockito  
**Run By:** Maven Surefire  
**Speed:** 100-500ms per test  

**What They Test:**
- ✅ Single Spring component (e.g., Controller)
- ✅ Mocked dependencies (services, repositories)
- ✅ HTTP request/response handling
- ✅ Error responses

**Example:**
```java
@WebMvcTest(TileController.class)  // Only loads TileController
class TileControllerTest {
    @MockBean JdbcTemplate jdbcTemplate;  // Mocked
    
    @Test
    void returnsCorrectContentType() { ... }
}
```

### 3. Integration Tests (Multiple Components, Real DB)
**Location:** `integration/*IT.java`  
**Framework:** TestContainers, Spring Test  
**Run By:** Maven Failsafe  
**Speed:** 1-5 seconds per test  

**What They Test:**
- ✅ Multiple components working together
- ✅ Real database (PostgreSQL + PostGIS via Docker)
- ✅ Flyway migrations
- ✅ Spatial queries
- ✅ Data persistence

**Example:**
```java
class DatabaseIntegrationIT extends DatabaseIT {
    @Autowired
    private JdbcTemplate jdbcTemplate;
    
    @Test
    void postgisExtensionIsAvailable() {
        Boolean postgis = jdbcTemplate.queryForObject(
            "SELECT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'postgis')",
            Boolean.class
        );
        assertThat(postgis).isTrue();
    }
}
```

**Current Integration Tests:**
- `DatabaseIntegrationIT.java` - Database layer
- `ApiIntegrationIT.java` - Full API stack with database

### 4. Contract/System Tests (Full Stack)
**Location:** `contract/*IT.java`  
**Framework:** Spring Test, MockMvc  
**Run By:** Maven Failsafe  
**Speed:** 100-500ms per test  

**What They Test:**
- ✅ API endpoint specifications (contracts)
- ✅ HTTP status codes
- ✅ Response content types
- ✅ Response structure (JSON schema)
- ✅ Error scenarios

**Example:**
```java
class ApiContractIT {
    @Test
    void healthEndpointReturnsStatus() {
        mockMvc.perform(get("/api/actuator/health"))
            .andExpect(status().isOk())
            .andExpect(jsonPath("$.status").exists());
    }
}
```

**Current Contract Tests:**
- `ApiContractIT.java` - API endpoint contracts

### 5. Code Coverage (JaCoCo)
**Tool:** JaCoCo Maven Plugin  
**Reports:** `target/site/jacoco/`  
**Run By:** Maven (automatically with tests)  

**Coverage Report Locations:**
```
target/site/
├── jacoco/                  # Unit test coverage
│   └── index.html          # Open in browser
└── jacoco-it/              # Integration test coverage
    └── index.html          # Open in browser
```

**View Coverage:**
```bash
mvn clean test
open target/site/jacoco/index.html

mvn clean verify
open target/site/jacoco-it/index.html
```

---

## Running Tests

### Quick Reference
```bash
# Unit/Component tests only (fast)
mvn test

# Integration + Contract tests
mvn verify

# All tests with coverage reports
mvn clean verify

# Single test file
mvn test -Dtest=TileControllerTest

# Single integration test
mvn verify -Dit.test=DatabaseIntegrationIT

# Skip tests
mvn clean package -DskipTests

# Generate coverage report only
mvn jacoco:report
```

### Detailed Test Commands

#### 1. Run Unit Tests Only
```bash
mvn test
# Output:
# [INFO] Running com.mapster.api.TileControllerTest
# [INFO] Running com.mapster.api.AreaMetricsControllerTest
# ...
# [INFO] Tests run: 7, Failures: 0, Errors: 0, Skipped: 0
# [INFO] Coverage: target/site/jacoco/index.html
```

**Time:** ~5-10 seconds  
**Coverage:** Unit/Component layer only

#### 2. Run Integration + Contract Tests
```bash
mvn verify
# Output:
# [INFO] Running com.mapster.api.integration.DatabaseIntegrationIT
# [INFO] Starting PostgreSQL container... (pulls image if needed)
# [INFO] Running com.mapster.api.integration.ApiIntegrationIT
# [INFO] Running com.mapster.api.contract.ApiContractIT
# ...
# [INFO] Integration Tests run: 15, Failures: 0, Errors: 0
# [INFO] Integration Coverage: target/site/jacoco-it/index.html
```

**Time:** ~30-60 seconds (first run; faster after)  
**Coverage:** Full stack including database

#### 3. Run All Tests with Coverage
```bash
mvn clean verify
# Runs:
# 1. Compilation
# 2. Unit/Component tests (Surefire)
# 3. Package JAR
# 4. Integration tests (Failsafe with TestContainers)
# 5. Coverage reports (JaCoCo)
# 6. Verification
```

**Time:** ~2-3 minutes (first run)  
**Output:**
```
target/site/
├── jacoco/index.html        # Unit test coverage
└── jacoco-it/index.html     # Integration test coverage
```

#### 4. Run Specific Test Class
```bash
# Unit test
mvn test -Dtest=TileControllerTest

# Integration test
mvn verify -Dit.test=DatabaseIntegrationIT

# Contract test
mvn verify -Dit.test=ApiContractIT
```

#### 5. Run Tests in Docker Compose
```bash
cd /home/vman/Development/mapster/mapster-cloud
docker-compose -f docker-compose.test.yml up --build

# Or use the provided script:
./scripts/run-tests.sh
```

---

## Test Organization

### Directory Structure
```
api/
├── src/
│   ├── main/java/
│   │   └── com/mapster/api/
│   │       ├── TileController.java
│   │       ├── OverlayController.java
│   │       ├── MetricsController.java
│   │       └── ...
│   │
│   └── test/java/
│       ├── com/mapster/api/
│       │   ├── TileControllerTest.java          # Unit/Component
│       │   ├── OverlayControllerTest.java
│       │   ├── MetricsControllerTest.java
│       │   │
│       │   ├── integration/
│       │   │   ├── DatabaseIntegrationIT.java   # DB layer tests
│       │   │   ├── ApiIntegrationIT.java        # Full stack tests
│       │   │   └── testinfra/
│       │   │       └── DatabaseIT.java          # Test base class
│       │   │
│       │   └── contract/
│       │       └── ApiContractIT.java           # API contracts
│       │
│       └── resources/
│           ├── test-init.sql                    # DB initialization
│           └── application-test.properties     # Test configuration
│
└── pom.xml                                      # Maven config (updated)
```

### Test Naming Conventions

| Type | Pattern | Location | Runner | Speed |
|------|---------|----------|--------|-------|
| Unit/Component | `*Test.java` | `src/test/java` | Surefire | <100ms |
| Integration | `*IT.java` | `src/test/java` | Failsafe | 1-5s |
| Contract | `*IT.java` | `src/test/java` | Failsafe | 100-500ms |

The `*IT.java` naming convention tells Maven Failsafe to only pick them up during `mvn verify`.

---

## Best Practices

### 1. Test Independence
- ✅ Each test should be runnable in any order
- ✅ No shared state between tests
- ✅ Database setup/teardown per test (TestContainers handles this)

**Example:**
```java
@Test
void eachTestGetsFreshDatabase() {
    // Each test method gets a clean container
    // Data from previous tests is NOT present
    assertThat(jdbcTemplate.queryForObject("SELECT COUNT(*) FROM areas", Integer.class))
        .isEqualTo(2);  // Only test-init.sql data
}
```

### 2. Clear Test Names
- ✅ Describe what is being tested and expected result
- ✅ Use pattern: `should<ExpectedBehavior>When<Condition>`

**Examples:**
```java
@Test
void shouldReturnMvtTileWithETag() { }

@Test
void shouldReturn304WhenIfNoneMatchHeaderMatches() { }

@Test
void shouldThrowExceptionWhenZoomLevelInvalid() { }
```

### 3. Test Organization (AAA Pattern)
```java
@Test
void shouldDoSomething() {
    // Arrange - Set up test data
    byte[] expectedTile = new byte[] { 0x1, 0x2, 0x3 };
    when(jdbcTemplate.queryForObject(...)).thenReturn(expectedTile);
    
    // Act - Execute the code under test
    MvcResult result = mockMvc.perform(get("/tiles/6/33/20.mvt"))
        .andReturn();
    
    // Assert - Verify the result
    assertThat(result.getResponse().getStatus()).isEqualTo(200);
}
```

### 4. TestContainers for Database Tests
- ✅ Spin up real PostgreSQL+PostGIS for integration tests
- ✅ Automatic container management (create/cleanup)
- ✅ No manual Docker commands needed

**Usage:**
```java
class DatabaseIntegrationIT extends DatabaseIT {
    // Container is automatically created by @Testcontainers
    // Connection properties injected by @DynamicPropertySource
    // Automatic cleanup after test class
}
```

### 5. Use Meaningful Assertions
```java
// ❌ Bad
assertTrue(result.contains("UP"));

// ✅ Good
assertThat(result)
    .contains("UP")
    .contains("database");
```

### 6. Mock Only What's Necessary
```java
// Unit test - mock dependencies
@WebMvcTest(TileController.class)
class TileControllerTest {
    @MockBean JdbcTemplate jdbcTemplate;  // Mocked
}

// Integration test - use real dependencies
class DatabaseIntegrationIT extends DatabaseIT {
    @Autowired JdbcTemplate jdbcTemplate;  // Real
}
```

---

## CI/CD Integration

### GitHub Actions Workflow
Create `.github/workflows/test.yml`:

```yaml
name: Tests

on: [push, pull_request]

jobs:
  test:
    runs-on: ubuntu-latest
    
    steps:
      - uses: actions/checkout@v3
      
      - name: Set up JDK 21
        uses: actions/setup-java@v3
        with:
          java-version: '21'
          distribution: 'temurin'
      
      - name: Run all tests
        run: mvn clean verify
      
      - name: Upload coverage
        uses: codecov/codecov-action@v3
        with:
          files: ./target/site/jacoco/jacoco.xml
```

### Docker Build with Tests
```dockerfile
# Multi-stage build with test execution
FROM eclipse-temurin:21-jdk as test
WORKDIR /build
COPY . .
RUN mvn clean verify
# This will fail the Docker build if tests fail

FROM eclipse-temurin:21-jdk as runtime
COPY --from=test /build/target/api-0.1.0.jar app.jar
ENTRYPOINT ["java", "-jar", "app.jar"]
```

---

## Coverage Goals

### Target Coverage by Component

| Component | Type | Target | Current |
|-----------|------|--------|---------|
| Controllers | Unit | 80%+ | To be measured |
| Services | Unit | 85%+ | To be measured |
| Repositories | Integration | 90%+ | To be measured |
| Utilities | Unit | 95%+ | To be measured |
| **Overall** | **Mixed** | **80%+** | **To be measured** |

### Generate Coverage Report
```bash
# After running tests
mvn clean test
open target/site/jacoco/index.html

# View file-level coverage
# View branch coverage
# View line coverage
```

### Coverage Check
Add to `pom.xml` for automatic verification:
```xml
<plugin>
    <groupId>org.jacoco</groupId>
    <artifactId>jacoco-maven-plugin</artifactId>
    <executions>
        ...
        <execution>
            <id>check</id>
            <goals>
                <goal>check</goal>
            </goals>
            <configuration>
                <rules>
                    <rule>
                        <element>PACKAGE</element>
                        <excludes>
                            <exclude>com.mapster.api.config.*</exclude>
                        </excludes>
                        <limits>
                            <limit>
                                <counter>LINE</counter>
                                <value>COVEREDRATIO</value>
                                <minimum>0.80</minimum>
                            </limit>
                        </limits>
                    </rule>
                </rules>
            </configuration>
        </execution>
    </executions>
</plugin>
```

---

## Quick Start: Adding New Tests

### 1. Add Unit Test
```java
// File: api/src/test/java/com/mapster/api/YourControllerTest.java
@WebMvcTest(YourController.class)
class YourControllerTest {
    
    @Autowired
    private MockMvc mockMvc;
    
    @MockBean
    private YourService yourService;
    
    @Test
    void shouldDoSomething() throws Exception {
        when(yourService.getSomething()).thenReturn("value");
        
        mockMvc.perform(get("/api/endpoint"))
            .andExpect(status().isOk());
    }
}
```

Then run: `mvn test`

### 2. Add Integration Test
```java
// File: api/src/test/java/com/mapster/api/integration/YourServiceIT.java
class YourServiceIT extends DatabaseIT {
    
    @Autowired
    private JdbcTemplate jdbcTemplate;
    
    @Test
    void shouldQueryDatabase() {
        Integer result = jdbcTemplate.queryForObject(
            "SELECT COUNT(*) FROM areas",
            Integer.class
        );
        assertThat(result).isGreaterThan(0);
    }
}
```

Then run: `mvn verify`

---

## Summary

Your mapster application now has:

✅ **7 existing Unit/Component Tests**
- TileControllerTest
- AreaMetricsControllerTest
- MetricsControllerTest
- ZoomDepthMapperTest
- OverlayControllerTest
- IngestionControllerTest
- WebIndexContractTest

✅ **New Integration Test Infrastructure**
- TestContainers for PostgreSQL+PostGIS
- Database integration tests
- API integration tests
- Contract tests

✅ **Build Integration**
- Surefire for unit tests
- Failsafe for integration tests
- JaCoCo for code coverage

✅ **Commands Ready**
- `mvn test` - Unit tests only
- `mvn verify` - All tests + coverage
- `mvn clean verify` - Clean build + all tests
- Coverage reports in `target/site/`

**Next Steps:**
1. Run `mvn verify` to see all tests pass
2. Open `target/site/jacoco/index.html` to see coverage
3. Add more tests for new features
4. Integrate into CI/CD pipeline
