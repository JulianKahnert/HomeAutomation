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

**Every route MUST sit behind `TokenAuthenticationMiddleware`.** There is no route outside it, no exception, not even health or version checks: the server is reachable from the public internet. Register every route, OpenAPI handler and WebSocket on `authenticatedRoutes` in `Sources/ServerKit/routes.swift`, never on `app` directly. A new endpoint gets a test that it answers 401 without a valid token.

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

- `ServerKit` — Vapor server as a library (product `ServerKit`): HTTP API (OpenAPI), database, migrations, scheduled jobs, APNS, plugin seam (`ServerPlugin`, `runServer(plugins:)`)
- `Server` — thin executable: `runServer(plugins: [])`; the Dockerfile builds this product
- `Adapter` — HomeKit bridge, distributed actors for Server communication
- `Controller` — TCA features, views, Live Activities for FlowKit Controller
- `ServerClient` — Generated OpenAPI client for Controller → Server communication
- `HAHomeKitModels` — HomeKit vocabulary shared by adapter and server: the raw messages (`RawReport`, `RawWrite`, `HomeKitInventory`) and the generated table of HomeKit type names; only the server's AdapterBridge interprets them
- `HAModels` — Shared domain models (entities, automations, storage items)
- `HAApplicationLayer` — HomeManager, AutomationService
- `HAImplementations` — Concrete automations
- `Shared` — Logging, distributed actor system, utilities

### Apps (`Apps/`)

- `FlowKitAdapter/` — Xcode project for HomeKit Adapter iOS/macOS app
- `FlowKitController/` — Xcode project for Controller iOS app + widget extension

### Tests (`Tests/`)

- `SharedTests`, `HomeAutomationKitTests`, `ControllerTests`, `ServerTests`

### Other

- `Dockerfile` — Multi-stage Docker build (Swift 6.4 on Ubuntu Noble to build, Ubuntu Resolute to run, jemalloc)
- `openapi.yaml` — OpenAPI spec; both `ServerKit` and `ServerClient` use `swift-openapi-generator`

## Server plugins (own server in another package)

`ServerKit` is a library product, so another package can build its own server executable with extra behavior and no change here. The public `Server` target is that executable without plugins.

```swift
// Package.swift of the other package
dependencies: [.package(url: "<this repository>", branch: "main")],
targets: [
    .executableTarget(name: "MyServer", dependencies: [.product(name: "ServerKit", package: "HomeAutomation")])
]
```

```swift
// Sources/MyServer/Entrypoint.swift
import ServerKit

struct MyPlugin: ServerPlugin {
    func scheduledJobs(_ context: ServerPluginContext) async -> [any ScheduledJob] {
        [MyJob(homeManager: context.homeManager, token: context.environment("MY_TOKEN"))]
    }
}

@main
enum Entrypoint {
    static func main() async throws { try await runServer(plugins: [MyPlugin()]) }
}
```

- `ScheduledJob` is the same protocol as the built-in jobs (`name`, `cadence`, `runsAtStart`, `run(_ context: JobRunContext) async throws -> JobOutcome`); a job reports values with `context.homeManager.report(_, value:, origin: .job(name))`. The job decides what a run means: `.ok`, `.failed(reason:)` (logged, yellow on `/status`, nothing else), `.degraded(reason:)` (red; the `HealthCheck` automation pings healthchecks.io `/fail` with the reason; `/health` stays 200) or `.serverDegraded(reason:)` (like `.degraded`, and `/health` answers 503); a thrown error is `.failed`. `JobRunContext` carries `plannedAt`, `lastSuccessAt`, `consecutiveFailures` and `startedAt`, so a job can escalate itself ("failed three times in a row", "no success for 6 h").
- `ServerKit` re-exports `HAModels` and `Logging`, the modules whose types the plugin API is made of.
- `ServerPluginContext` offers the `any HomeManagable`, a `Logger` and `environment` lookup, nothing of Vapor. Every `ServerPlugin` requirement has a default (adds nothing), so a hook added later does not break a plugin.
- Build the image with a copy of this repo's `Dockerfile` whose `--product Server` and the copied binary name are your executable's name.
- Make something public in `ServerKit` only when a plugin needs it.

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
│ File: Sources/ServerKit/Models/EntityDbItem.swift              │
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

The schema is one initial migration (the only entry of `ServerMigrations.all`), documented in `docs/database-schema.md`; a schema change edits it, and an existing database gets a script by hand (`scripts/migrations/`). A new value kind costs a `CharacteristicsType` case, its descriptor and the adapter mapping (`CODING_STANDARDS.md`, "Database and API schema updates"); no migration, no model field.

## API direction

The Controller's HTTP API is generic read access to stored data; display logic (charts, heating grid, heatmap, events) lives in the app, built with the shared `HAModels` builders. `X-API-Version` (now `2`, `ApiVersion.current`) goes up with every change an app of the previous version cannot read; `ServerClient.serverAPIVersion` and `supportedAPIVersion` tell "server too old/new".

- `POST /history/query`: the history of up to 100 `PropertyKey`s per request (range at most 366 days, an entry budget of 100 000 across all keys served in request order, a key the budget cuts or does not reach is `truncated` and continues by its cursor, `includePrevious`, `includeOrigin`, `limitPerKey`, a tie-safe opaque cursor per key, a status per key: `ok`, `unknownKey`, `invalidKey`, `truncated`; the optional `sampleSeconds` (1 h to 31 days) returns only the newest change per epoch-aligned time bucket, picked in MySQL, so years of a dense meter fit in a few pages, and a server from before the field ignores it and returns every change; a key may carry the optional `name` of a measuring point, and `GET /properties` filters by `name`). Safe and idempotent; the only way to read a history. Function-level keys read "whatever room or name the device had" (the entity is keyed by the function id).
- `GET /properties` (directory with place, value kind, current value), `GET /homes` (id, name, IANA time zone, location; the time zone comes from the optional `timeZone` of `HomeLocation` in the config, Europe/Berlin without it).
- `GET /heating/rooms`: the heating configuration resolved to keys, the standard plan applied, with a weak ETag (`ConditionalGetMiddleware`); `GET /journal/commands`: the executed heating commands.
- The heating builders (`HeatingRoomDetailBuilder`, `HeatingOverviewBuilder`, `HeatingEventBuilder`) read through `HeatingHistoryReading` (one batch of keys and a range) and `HeatingCommandReading` (reaches back `HeatingCommandLookback` before the range). The app implements both over `ServerClient` (`ServerClient+Heating.swift`: one `POST /history/query` per screen load, 100 keys at most per request, cursors followed); tests use `StorageHistoryReader`/`JournalCommandReader` over memory. The days and the plan follow `HeatingRoomSources.timeZone`, the time zone of the room's home.
- Responses are gzip-compressed; the generated schemas of responses use open strings instead of enums (a newer server may add values), errors of the new endpoints are `Problem` (`type?`, `title`, `detail?`). Dates carry fractional seconds (`FractionalDateTranscoder`).
- The home dashboard (`EnergyDashboard`) is built in the app too: `ServerClient.getEnergyDashboard` reads `GET /properties` and `GET /homes` once, the meters' months with `sampleSeconds` (one request per 366 days) and the last seven days unsampled, and computes consumption, cost and charges with the builders in `Sources/HAModels/Dashboard/`. The measuring point names a plugin and the app share are in `EnergyMeasuringPoint`.

Boundary: anything that drives a push or a Live Activity is computed by the server and only displayed by the app. Two endpoints stay domain endpoints for that reason (the removed domain-shaped reads were `GET /heating/overview`, `GET /heating/rooms/{roomId}`, `GET /entities/history` and `GET /functions/{functionId}/history`):

- `GET /heating/fireplaces`: `asksAt`/`endsAt` come from the Fireplace constants that `FireplaceTimeout` uses for the push and the switch-off; the room list also covers `FireplaceTimeout`/`FireplaceReminder` rooms.
- `GET /windowstates`: same content as the window Live Activity pushes.

## CI / GitHub Actions

PR checks run on `main` and `develop` branches (`.github/workflows/pr-checks.yml`):

- **Swift Package Build & Test** — `swift build` + `swift test` on macOS
- **iOS Apps Build** — Matrix build of FlowKitAdapter and FlowKitController (includes Package.resolved freshness check)
- **Docker Build** — Builds the Server Docker image on Ubuntu

Additional workflow: `renovate-package-resolved.yaml` (dependency updates). No Docker image is published: the image is built locally (`docker build .` or compose `build:`); for a server with plugins see "Server plugins".

## Where things are

- [CODING_STANDARDS.md](CODING_STANDARDS.md): the code rules (security, pre-commit checks, Git flow, adding entity fields), the shared ones linked from it and this repo's own. Read it before writing code.
- `docs/setup-FlowKitAdapter.md` — Adapter setup: launchctl, iOS guided access, logging
- `docs/setup-server.md` — Server Docker setup, log levels, migration
- `docs/database-schema.md` — the database schema and how data of the old schema moves over
- More on how the features work: the project's folder in the knowledge base (the Obsidian vault), under `wissen/` (index: `readme.md`). Without the vault (a cloud session, CI), go on without it.

## Common Issues

### "Cannot find [Type] in scope" in Xcode build

**Cause**: New Swift files not added to Xcode project

**Solution**: Open the `.xcodeproj` in Xcode and add the files to the target, or manually edit the `.pbxproj` file

### Build works with `swift build` but fails with `xcodebuild`

**Cause**: Xcode projects have separate build configuration from SPM

**Solution**: Ensure all dependencies are properly linked in Xcode project settings
