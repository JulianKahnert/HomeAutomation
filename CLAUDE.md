# Claude Code Development Guide

## Architecture Overview

```
┌──────────────┐  WebSocket (StarActor  ┌──────────────┐   REST/OpenAPI   ┌──────────────┐
│   Adapter    │◄──System, port 8080)──►│    Server     │◄───(port 8080)──►│  Controller  │
│  (HomeKit)   │     /adapter/v1        │   (Vapor)     │                  │  (iOS app)   │
└──────┬───────┘                        └──────┬────────┘                  └──────────────┘
       │                                       │
   HomeKit API                            MySQL + APNS
```

- **Server** — Vapor app (runs as Docker container, Swift 6.4 on Ubuntu Noble to build, Ubuntu Resolute to run, jemalloc). HTTP API (OpenAPI), MySQL persistence, database migrations, scheduled jobs, APNS push notifications, automations engine. Configured via [HomeAutomation-config-template](https://github.com/JulianKahnert/HomeAutomation-config-template).
- **Adapter** (FlowKit Adapter) — Bridges HomeKit entities to the Server via the in-repo `StarActorSystem` (distributed actors over an authenticated WebSocket, `/adapter/v1` on port 8080; see ADR-001 in the knowledge base, `wissen/entscheidungen/`). No business logic; reads HomeKit characteristics and forwards state.
- **Controller** (FlowKit Controller) — iOS app using TCA (The Composable Architecture). Activates/deactivates automations, shows switched devices, entity state history charts, window Live Activities. Communicates with Server via generated OpenAPI client.

## Build Commands

After a change to the apps or `Sources/Controller`, build the FlowKit Controller (or Adapter) scheme directly in the open Xcode workspace (`HomeAutomation.xcworkspace`, Xcode MCP `BuildProject`), not only with `swift build`.

### Swift Package (Server/Library)
```bash
swift build
```

### FlowKitAdapter (iOS App)
```bash
cd Apps/FlowKitAdapter
xcodebuild -project "FlowKit Adapter.xcodeproj" -scheme "FlowKit Adapter" -sdk iphonesimulator -configuration Debug build
```

**Note**: After creating new Swift files in `Apps/FlowKitAdapter/`, you must add them to the Xcode project manually using Xcode or update the `.pbxproj` file.

### FlowKitController (iOS App)
```bash
cd Apps/FlowKitController
xcodebuild -project "FlowKit Controller.xcodeproj" -scheme "FlowKit Controller" -destination 'generic/platform=iOS Simulator' -configuration Debug -skipPackagePluginValidation -skipMacroValidation build
```

Use `-destination`, not `-sdk iphonesimulator`: `-sdk` also builds the OpenAPIGenerator plugin's host tool for the simulator and fails with "_OpenAPIGeneratorCore is only to be used by swift-openapi-generator itself". The two `-skip…Validation` flags trust the plugin and macros non-interactively (CI uses `ci_scripts/ci_post_clone.sh` instead).

## Local Development with Docker

Docker Compose starts the server and MySQL database for local development.

### Setup

Docker Compose configuration is in a separate repository:
**https://github.com/JulianKahnert/HomeAutomation-config-template**

```bash
# Clone the config repository (if not already done)
git clone https://github.com/JulianKahnert/HomeAutomation-config-template.git

# Start services
docker-compose up -d
```

This starts:
- **app** - HomeAutomation server (port 8080)
- **db** - MySQL 9 database (port 3306)
- **migrate** - Database migration service (manual activation)

### Database Connection Details

- **Host**: `db` (inside Docker network only)
- **Port**: 3306
- **Database**: `vapor_database`
- **Username**: `vapor_username`
- **Password**: `vapor_password`

### Debugging Database

Access the MySQL database directly:

```bash
# Connect to the database
docker exec -it homeautomation-config-template-db-1 mysql -u vapor_username -pvapor_password vapor_database

# Useful commands
SHOW TABLES;
DESCRIBE entityChanges;
SELECT HEX(e.ownerId) AS owner, e.characteristicType, c.timestamp, c.number, c.text, c.origin
FROM entityChanges c JOIN entities e ON e.id = c.entityId ORDER BY c.timestamp DESC LIMIT 10;
-- a property hangs on a function, a room or a home: e.functionId, e.roomId or e.homeId says which; names come from the directory (deviceFunctions, rooms, homes)
```

View application and database logs:

```bash
# Application logs
docker logs -f homeautomation-config-template-app-1

# Database logs
docker logs -f homeautomation-config-template-db-1
```

### Authentication

The Vapor HTTP server (port 8080) requires token-based authentication for all endpoints.

#### Configuration

```bash
# Generate a secure random token
openssl rand -base64 32

# Set in environment
export AUTH_TOKEN="your-secure-token-here"
```

#### Making Authenticated Requests

Use the standard HTTP `Authorization` header with Bearer token:

```bash
curl -H "Authorization: Bearer your-token-here" http://localhost:8080/config
```

#### Debugging Without Authentication

⚠️ **DEBUG BUILDS ONLY** - Disable authentication for local testing:

```bash
export AUTH_DISABLED=true
```

This should NEVER be used in production deployments.

#### Docker Compose Setup

Update your `docker-compose.yml`:

```yaml
services:
  app:
    environment:
      - AUTH_TOKEN=${AUTH_TOKEN}
```

Create/update `.env` file:
```bash
AUTH_TOKEN=your-secure-token-here
```

## Debug logging

`HA_DEBUG_LOGGING` turns on debug logs in both processes, off by default:

- Server: environment variable `HA_DEBUG_LOGGING=1` lowers `LOG_LEVEL` to `debug` (see `docs/setup-server.md`).
- Adapter: the **Debug Logs** settings toggle, `defaults write de.juliankahnert.HomeKitAdapterApp HA_DEBUG_LOGGING -bool YES`, or the environment variable, which wins; read at launch (see `docs/setup-FlowKitAdapter.md`).

## Project Structure

### SPM Modules (`Sources/`)

- `Server` — Vapor executable: HTTP API (OpenAPI), database, migrations, scheduled jobs, APNS
- `Adapter` — HomeKit bridge, distributed actors for Server communication
- `Controller` — TCA features, views, Live Activities for FlowKit Controller
- `ServerClient` — Generated OpenAPI client for Controller → Server communication
- `HAHomeKitModels` — HomeKit vocabulary shared by adapter and server: the raw messages (`RawReport`, `RawWrite`, `HomeKitInventory`) and the generated table of HomeKit type names; only the server's AdapterBridge interprets them
- `HAModels` — Shared domain models (entities, automations, storage items)
- `HAApplicationLayer` — HomeManager, AutomationService
- `HAImplementations` — Concrete automations (14 types), Tibber integration
- `Shared` — Logging, distributed actor system, utilities

### Apps (`Apps/`)

- `FlowKitAdapter/` — Xcode project for HomeKit Adapter iOS/macOS app
- `FlowKitController/` — Xcode project for Controller iOS app + widget extension

### Tests (`Tests/`)

- `SharedTests`, `HomeAutomationKitTests`, `ControllerTests`, `ServerTests`

### Other

- `Dockerfile` — Multi-stage Docker build (Swift 6.4 on Ubuntu Noble to build, Ubuntu Resolute to run, jemalloc)
- `openapi.yaml` — OpenAPI spec; both `Server` and `ServerClient` use `swift-openapi-generator`

## Model layers

### Model Architecture

```
┌─────────────────────────────────────────────────────────────┐
│ EntityStorageItem (Domain Model)                            │
│ - PropertyKey (level + id + type), timestamp, origin and    │
│   one generic value (value kind + Bool, number or text)     │
│ - A report on the event loop is a Reading: the item plus the│
│   Place of its device at that moment (query.matches)        │
│ - Typed accessors (Measurement, RGB, Deadline) derive from  │
│   the value                                                 │
│ - Used in: Adapter, HomeManager, Automations                │
│ File: Sources/HAModels/EntityStorageItem.swift              │
└─────────────────────┬───────────────────────────────────────┘
                      │ ValueDescriptor says what each kind is
                      ▼
┌─────────────────────────────────────────────────────────────┐
│ ValueDescriptor (the one table per value kind)              │
│ - Shape, unit, display, constraint, settable by the app,    │
│   storage rule                                              │
│ File: Sources/HAModels/Entities/ValueDescriptor.swift       │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      ▼
┌─────────────────────────────────────────────────────────────┐
│ EntityDbItem + EntityChangeDbItem (Database/ORM Models)     │
│ - `entities`: one row per property (function, room or home  │
│   plus type); `entityChanges`: one row per change           │
│ - Used in: EntityStorageDbRepository                        │
│ File: Sources/Server/Models/EntityDbItem.swift              │
└─────────────────────┬───────────────────────────────────────┘
                      │
                      ▼
┌─────────────────────────────────────────────────────────────┐
│ EntityHistoryItem (API/Transport Model)                     │
│ - Lightweight, no key: value kind and one value             │
│ - Used in: OpenAPI responses, iOS UI                        │
│ File: Sources/HAModels/EntityHistoryItem.swift              │
└─────────────────────────────────────────────────────────────┘
```

The schema is one initial migration, documented in `docs/database-schema.md`. A new value kind costs a `CharacteristicsType` case, its descriptor and the adapter mapping (`CODING_STANDARDS.md`, "Database and API schema updates"); no migration, no model field.

## CI / GitHub Actions

PR checks run on `main` and `develop` branches (`.github/workflows/pr-checks.yml`):

- **Swift Package Build & Test** — `swift build` + `swift test` on macOS
- **iOS Apps Build** — Matrix build of FlowKitAdapter and FlowKitController (includes Package.resolved freshness check)
- **Docker Build** — Builds the Server Docker image on Ubuntu

Additional workflows: `docker-publish.yaml` (amd64 + arm64 image for pushes to `develop`/`main` and for release tags, which also get a GitHub Release), `renovate-package-resolved.yaml` (dependency updates).

## Where things are

- [CODING_STANDARDS.md](CODING_STANDARDS.md): the code rules (security, pre-commit checks, Git flow, adding entity fields), the shared ones linked from it and this repo's own. Read it before writing code.
- `docs/setup-FlowKitAdapter.md` — Adapter setup: launchctl, iOS guided access, logging
- `docs/setup-server.md` — Server Docker setup, log levels, migration
- `docs/database-schema.md` — the database schema and how data of the old schema moves over
- More on how the features work: the project's folder in the knowledge base (the Obsidian vault), under `wissen/` (index: `readme.md`). Without the vault (a cloud session, CI), go on without it.

## Agent skills

### Issue tracker

Specs are GitHub issues; their tickets live in a `## Tickets` section of the spec issue, never as issues of their own. See `docs/agents/issue-tracker.md`.

## Common Issues

### "Cannot find [Type] in scope" in Xcode build

**Cause**: New Swift files not added to Xcode project

**Solution**: Open the `.xcodeproj` in Xcode and add the files to the target, or manually edit the `.pbxproj` file

### Build works with `swift build` but fails with `xcodebuild`

**Cause**: Xcode projects have separate build configuration from SPM

**Solution**: Ensure all dependencies are properly linked in Xcode project settings
