# Database schema

The server's MySQL schema is created by `InitialSchema` in `Sources/ServerKit/Migrations/01_InitialSchema.swift`
(`ServerMigrations.all` is the list, one entry; `configure.swift` and the MySQL tests register it). A change of the schema edits that
file; an existing database gets a script by hand, never a migration: the data of an old database is moved over as described in
"Moving data from the old schema", and the column `entities.name` with its unique key is added by
`scripts/migrations/add-measuring-point-name.sql` (see "Measuring point name for an existing database").

MySQL types: `id` is a UUID primary key (VARBINARY(16)) on every table that has one, except `entityChanges`, whose `id` is a BIGINT AUTO_INCREMENT; `string` is VARCHAR(255); `datetime` is DATETIME(6); `double` is DOUBLE; `bool` is BOOL.

Every table with text columns is converted to the binary collation `utf8mb4_0900_bin` right after it is created, so strings compare exactly as in Swift: `Bad` and `bad`, or `Küche` and `Kuche`, are different names.

## Tables

- `deviceToken`: id; deviceName string NOT NULL; tokenString VARCHAR(500) NOT NULL; tokenType VARCHAR(32) NOT NULL; activityType string; createdAt datetime; updatedAt datetime.
- `config`: id; json LONGBLOB NOT NULL; updatedAt datetime.
- `jobStates` (job state, Spec 004): primary key jobName VARCHAR(64) NOT NULL (binary collation); json LONGBLOB NOT NULL (one `Codable` value as JSON, dates as ISO 8601); updatedAt datetime NOT NULL. One row per scheduled job name, written by `DbJobStateStorage` with an upsert (`INSERT … ON DUPLICATE KEY UPDATE`). A database created before the table existed gets it from `scripts/migrations/add-job-states.sql`.
- `weatherHours`: primary key (locationKey, hour); locationKey VARCHAR(64) NOT NULL; hour datetime NOT NULL; fetchedAt datetime NOT NULL; temperature2mC, apparentTemperatureC, dewPoint2mC, precipitationMm, windSpeed10mKmh, shortwaveRadiationWm2, directRadiationWm2, diffuseRadiationWm2, directNormalIrradianceWm2, sunshineDurationS DOUBLE; relativeHumidity2mPercent, cloudCoverPercent TINYINT UNSIGNED; windDirection10mDeg SMALLINT UNSIGNED; isDay bool.
- `entityHourlyAggregates`: primary key (entityId, hourStart); entityId UUID NOT NULL, foreign key to `entities.id` (ON DELETE RESTRICT); hourStart datetime NOT NULL; minValue, meanValue, maxValue, lastValue DOUBLE NOT NULL; valueCount INT NOT NULL.
- `entities` (`EntityDbItem`): id; characteristicType string NOT NULL; lastReport datetime (nullable: when the property last reported, an unchanged report included; written at most every five minutes per property, for a change like for an unchanged report, so it lags by up to five minutes; the readers return the later of it and the newest change's timestamp, so a stored change shows as a report at once; `NULL` until the property reports after the column exists); functionId, roomId, homeId UUID (nullable foreign keys to `deviceFunctions`, `rooms`, `homes`, RESTRICT): the level the property hangs on (ADR-011), CHECK `chk_entities_one_level`: exactly one of the three is set; ownerId BINARY(16) GENERATED ALWAYS AS (COALESCE(functionId, roomId, homeId)) STORED NOT NULL; name VARCHAR(64) NULL (the measuring point of the property, ADR-014; `NULL` for every property that is the only one of its type on its level, and for every row from before the script `add-measuring-point-name.sql`); nameKey VARCHAR(64) GENERATED ALWAYS AS (COALESCE(name, '')) STORED NOT NULL; UNIQUE `uq_entities_owner_type_name` (ownerId, characteristicType, nameKey): one property per level, type and name (`NULL` in a unique key counts as distinct in MySQL, hence `nameKey`). A row carries no device, room or function name, only the optional measuring point `name`: the code addresses it by `PropertyKey` (level, id, type), and room, device and function names come from the directory. A value the server owns hangs on a home (electricity price, outdoor temperature, gas meter reading), a room (plan target, fireplace state and question) or the function of a window contact (deadline); there is no room `server`.
- `entityChanges` (`EntityChangeDbItem`): id BIGINT AUTO_INCREMENT (rows append at the end of the clustered index; equal timestamps order by write, the higher id is the later one); entityId UUID NOT NULL, foreign key `fk_entityChanges_entityId` to `entities.id` ON DELETE RESTRICT (the app never deletes an entity; to remove one by hand, delete its changes in batches first); timestamp datetime NOT NULL; number DOUBLE; text string; origin VARCHAR(32) NOT NULL DEFAULT 'homekit'. CHECK `chk_entityChanges_value`: `number IS NOT NULL OR text IS NOT NULL`. Indexes `idx_entityChanges_entity_timestamp` (entityId, timestamp; serves every per-entity read, and the foreign key) and `idx_entityChanges_timestamp_entity` (timestamp, entityId; covers the daily row count per entity). Nothing else: the foreign key creates no index of its own because its index exists first.
- `journal` (`JournalDbItem`): id; kind VARCHAR(16) NOT NULL (`run`, `command`, `push`); timestamp datetime NOT NULL; runId UUID; title string NOT NULL; detail VARCHAR(1000) NOT NULL; entityLevel VARCHAR(16) (`function`, `room` or `home`), entityOwnerId UUID, entityCharacteristicType string (the property of the row: level, id of that level and type; all three NULL for a row without a property); triggerKind, outcome VARCHAR(32); endedAt datetime; errorDescription TEXT; status, reason VARCHAR(32); pushId string; commandValue DOUBLE. Indexes `idx_journal_kind_timestamp` (kind, timestamp), `idx_journal_runId` (runId), `idx_journal_kind_title_timestamp` (kind, title, timestamp; the runs of one automation and the distinct automation names) and `idx_journal_kind_owner_timestamp` (kind, entityOwnerId, timestamp; the heating commands of a radiator function).
- `homekitInventory` (`HomekitInventoryDbItem`): id BIGINT AUTO_INCREMENT; homeName, roomName, accessoryName, accessoryCategory, serviceTypeDescription, serviceName, characteristicDescription string NOT NULL; isReachable, isPrimaryService bool NOT NULL; manufacturer, model string; serviceType, characteristicType VARCHAR(64) NOT NULL (HomeKit UUIDs); mappedType VARCHAR(32) (the `CharacteristicsType` the server maps the characteristic to, filled in when the inventory arrives, `NULL` when it maps none); isReadable, isNotifiable, isWritable bool NOT NULL; value string (current value as text, `NULL` for a write-only characteristic or a failed read); syncedAt datetime NOT NULL; the features of recognition, all nullable: homeIdentifier, roomIdentifier, accessoryIdentifier, serviceIdentifier, characteristicIdentifier (HomeKit `uniqueIdentifier`s, VARCHAR(64)), serialNumber (string; an empty one is stored as NULL), matterNodeID and matterEndpointID (decimal text, VARCHAR(64)); the metadata of the characteristic as HomeKit has it, nullable: format, units (VARCHAR(32)), minimumValue, maximumValue, stepValue (DOUBLE). Index: `idx_homekitInventory_mappedType_room_accessory` (mappedType, roomName, accessoryName).
- `homekitInventoryZones` (`HomekitInventoryZoneDbItem`): id BIGINT AUTO_INCREMENT; one row per room of a zone (a zone without rooms: one row with roomIdentifier NULL); homeIdentifier, zoneIdentifier, roomIdentifier VARCHAR(64); zoneName string NOT NULL; syncedAt datetime NOT NULL. A room in several zones has several rows, a room in none has none. Replaced with `homekitInventory` in the same transaction.
- `homes` (`HomeDbItem`): id UUID; name string NOT NULL. A home is recognised by its name.
- `rooms` (`RoomDbItem`): id UUID; homeId UUID NOT NULL (foreign key to `homes`, RESTRICT); name string NOT NULL; UNIQUE (homeId, name): a room is recognised by its name within the home.
- `zones` (`ZoneDbItem`): id UUID; homeId UUID NOT NULL (foreign key to `homes`); name string NOT NULL; UNIQUE (homeId, name). `zoneRooms` (`ZoneRoomDbItem`): id BIGINT AUTO_INCREMENT; zoneId, roomId UUID NOT NULL (foreign keys, RESTRICT); UNIQUE (zoneId, roomId). A room is in any number of zones or none; the zone is no part of an identity.
- `devices` (`DeviceDbItem`): id UUID, assigned by the server on first sight and never changed (ADR-010); homeId UUID NOT NULL (foreign key); name, category string NOT NULL; manufacturer, model string; firstSeen, lastSeen datetime NOT NULL. A device that is not seen any more stays, with its `lastSeen`.
- `deviceFunctions` (`DeviceFunctionDbItem`): id UUID, assigned by the server; deviceId UUID (foreign key; NULL for an orphaned function, the history of a service whose device HomeKit no longer shows); kind VARCHAR(32) NOT NULL (raw value of `DeviceFunctionKind`, a fixed enum in the server); name string NOT NULL (the HomeKit service name); lastSeen datetime NOT NULL. Index `idx_deviceFunctions_device` (deviceId).
- `directoryFeatures` (`DirectoryFeatureDbItem`): id BIGINT AUTO_INCREMENT; ownerId UUID NOT NULL (a device or a function, so no foreign key); name VARCHAR(32) NOT NULL; value string NOT NULL; UNIQUE (ownerId, name). Device: serialNumber, manufacturer, model, matterNodeID, roomName, name. Function: kind, name, matterEndpointID. Every sync stores all features it has; a feature the adapter did not deliver this time stays as it was.
- `directoryAddresses` (`DirectoryAddressDbItem`): id BIGINT AUTO_INCREMENT; ownerId UUID NOT NULL; level VARCHAR(16) NOT NULL (`accessory` for a device, `service` and `characteristic` for a function); identifier VARCHAR(64) NOT NULL (HomeKit `uniqueIdentifier`); characteristicType VARCHAR(64) (the HomeKit type, for level `characteristic`). The current addresses, replaced with each sync. Indexes on ownerId and identifier.
- `placements` (`PlacementDbItem`): id UUID; deviceId, roomId UUID NOT NULL (foreign keys, RESTRICT); startedAt datetime NOT NULL; endedAt datetime (`NULL` while the placement is open). A device has at most one open placement. A placement is never overwritten or deleted: a move sets `endedAt` of the open one and inserts a new one. Indexes (deviceId, startedAt) and (roomId, endedAt).

Texts longer than their column are cut by the server to the column width (counted in Unicode scalars, as MySQL counts) before they are written: `journal.title` 255, `journal.detail` 1000, `entityChanges.text` 255. A longer value would fail the insert in strict mode.

A value is one row of `entityChanges`: a number in `number`, a text in `text`, a bool as 1 or 0 in `number`, a deadline as its case in `text` and its end in `number`. How a kind is read back is the `shape` of its `ValueDescriptor`.

Key lengths: an InnoDB index key may be 3072 bytes (DYNAMIC row format) and a utf8mb4 character counts 4 bytes. The code columns (`kind`, `status`, `reason`, `origin`, `triggerKind`, `outcome`, `tokenType`) hold short enum raw values and are VARCHAR(16) or VARCHAR(32), so every index stays far below the limit. The narrow integer types are spelled out because Fluent maps `.int8` and `.uint8` to INT on MySQL.

## Queries and their indexes

- Newest change per entity (`getAllCurrent`, once at start): a `LATERAL` subquery per directory entry, one backward dive into `idx_entityChanges_entity_timestamp` (needs MySQL 8.0.14+).
- History and the newest changes of an entity: `idx_entityChanges_entity_timestamp`, ordered by `timestamp DESC, id DESC` (the primary key is part of every secondary index, so there is no filesort). `POST /history/query` pages by a cursor of `(timestamp, id)`, so a page that ends on a timestamp shared by several rows continues exactly after its last row; the older `getHistory(for:...)` of `StorageRepository` (used by the heating tests and the home manager) still pages by timestamp only. With `sampleSeconds` the newest timestamp per time bucket comes from a `GROUP BY` that reads this index only (no table row), then one dive per bucket fetches its row; the next page starts before the bucket of the cursor.
- Retention and the hourly rollup (lux and CO₂ after 90 days; meter readings are kept raw forever) run per entity and in bounded steps, each an exact range on `(entityId, timestamp)`: the raw-row delete in batches of 10 000, the rollup in one transaction per entity and at most one day, so a failed run resumes where it stopped.
- Journal cleanup: one batched delete per kind (5 000 rows a statement) on `idx_journal_kind_timestamp`; a command with a heating reason stays for good.
- Timestamps come back from DATETIME(6) at microsecond precision; the home manager compares them at that precision when it merges memory and database history.

## Migration script notes

What changed in the schema that the script moving the old data must respect:

- `entityChanges.id` is a BIGINT AUTO_INCREMENT: leave it out of the INSERT (the order of insertion is the tiebreak of equal timestamps, so insert each entity's rows oldest first). No other table changed its `id` type; `journal.id` and `runId` stay the UUIDs of the old rows.
- `entities.lastReport` is nullable: leave it out of the INSERT (or set it to the timestamp of the newest change of the entity); the server fills it with the next report. A reader takes the later of it and the newest change's timestamp, so an entity without a value still shows its last change as a report.
- The stored `config` row should hold the built-in automations (`DatabaseCleanup`, `WindowProjection`) when it is copied from an old row; the server stores them once at start when they are missing, unless it could not read the row.
- Collation `utf8mb4_0900_bin` (case- and accent-sensitive): two old rows whose `placeId`, `serviceName` and `characteristicType` differ only in case or accent are now two entities; before they would have collided on the UNIQUE key. Look them up with exact strings.
- Column widths: `kind` 16; `status`, `reason`, `triggerKind`, `outcome`, `origin`, `tokenType` 32; `title` 255 and `detail` 1000 (`journal`) and `entityChanges.text` 255 must be cut to fit (by Unicode scalars) or the insert fails in strict mode.
- A change row needs a `number` or a `text` (CHECK constraint); skip rows with neither.
- Foreign keys are RESTRICT: insert `entities` before `entityChanges` and `entityHourlyAggregates`; delete in the opposite order.
- The weather columns are DOUBLE instead of FLOAT; copy the values as they are.
- Timestamps are UTC with at most 6 fractional digits.
- `homekitInventory` and `homekitInventoryZones` start empty: the server fills it with the first inventory it pulls after an adapter connect. Nothing is to be moved into it. The same holds for the device directory (`homes` ... `placements`): the first inventory after the start builds it, see "Device directory".
- The migration creates all indexes on the empty tables; for a very large import, loading first and building the secondary indexes afterwards is faster, but the final index set must be the one listed above.

## HomeKit inventory

`homekitInventory` lists everything HomeKit has, one row per characteristic, also what the server does not map (`mappedType` is `NULL`). The server pulls the whole snapshot from the adapter (`homeKitInventory()` on the adapter's command receiver, the adapter sends no mapping, the AdapterBridge fills `mappedType` in): after each adapter connect and once a day while connected. The first connect after the server's start is the start-up fetch (the adapter is never connected before the server listens). Pulls never overlap: triggers that arrive while one runs collapse into one more. The adapter builds it from HomeKit's own model (homes, rooms, accessories, services, characteristics), values are read best-effort within 20 s. The server logs an info line with the counts (homes, rooms, accessories, services, characteristics, unmapped characteristics, unreachable accessories, duration) and, at debug level (`HA_DEBUG_LOGGING`), one line per accessory; a failure is a warning and keeps the stored inventory. The server replaces the table as a whole in one transaction (`syncedAt` is the time of that snapshot). `entities` stays what it is: the mapped characteristics that reported. The directory (`devices`, `deviceFunctions`, `rooms`) holds the names; `entities` holds none.

### Example queries

Run them on the Mac mini, e.g. `docker exec -i <db container> mysql -u vapor_username -p vapor_database`.

Contact sensors that HomeKit has and no stored automation references (the config is a JSON blob, the server stores it as base64 text, which the query decodes; a sensor counts as referenced when one `contactSensorQuery` in the config names its home and room and either no device or its accessory name):

```sql
WITH cfg AS (
  -- the config blob holds the JSON as base64 text in quotes (how the server writes it) or as plain JSON
  SELECT CAST(IF(LEFT(s, 1) = '"', CONVERT(FROM_BASE64(JSON_UNQUOTE(s)) USING utf8mb4), s) AS JSON) AS doc
  FROM (SELECT CONVERT(json USING utf8mb4) AS s FROM config) raw
)
SELECT CONCAT(i.roomName, ' / ', i.accessoryName) AS missing
FROM homekitInventory i
WHERE i.mappedType = 'contactSensor'
  AND NOT EXISTS (
    SELECT 1
    FROM cfg,
      JSON_TABLE(JSON_EXTRACT(cfg.doc, '$**.contactSensorQuery'), '$[*]' COLUMNS (
        home VARCHAR(255) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_bin PATH '$.home',
        room VARCHAR(255) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_bin PATH '$.room',
        device VARCHAR(255) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_bin PATH '$.device')) ref
    WHERE ref.home = i.homeName AND ref.room = i.roomName AND (ref.device IS NULL OR ref.device = i.accessoryName))
GROUP BY i.roomName, i.accessoryName
ORDER BY i.roomName, i.accessoryName;
```

Characteristics per room, and how many of them the server maps to none:

```sql
SELECT roomName, COUNT(*) AS characteristics, SUM(mappedType IS NULL) AS unmapped
FROM homekitInventory GROUP BY roomName ORDER BY roomName;
```

The unmapped characteristics of a room, with their values: `SELECT accessoryName, serviceName, characteristicDescription, value FROM homekitInventory WHERE roomName = 'Bad' AND mappedType IS NULL;`

## Device directory

The server builds the directory from each HomeKit inventory (after the inventory is stored, in `DirectorySync`): home, zones, rooms, devices, functions, their features and addresses, and the placements. The AdapterBridge reads it for the queries of the automations (home, room from the open placement, device and function names, ids); the storage and the home manager still key their values by the name key. A failure of the directory leaves the inventory stored and is a warning in the log.

Recognition is without questions (ADR-010). A device's features, strongest first: serial number with manufacturer and model; the Matter node id; room, name and model. Stored and observed device are compared on the strongest feature both have and are the same when it is equal. Only exactly one such device is taken; among several, the current HomeKit address of the accessory breaks the tie; otherwise a new device begins and the old one stays. Accessories with one serial number, manufacturer and model are one device with the functions of all (the doorbell). A function is recognised by its Matter endpoint where HomeKit delivers one, else by its kind, and by its name only when the device has several functions of that kind. A room is recognised by its name within the home.

A move ends the open placement and begins a new one with the time of the inventory; the first inventory begins every placement.

Example queries:

```sql
-- Where did a device stand?
SELECT d.name, r.name AS room, p.startedAt, p.endedAt FROM placements p
JOIN devices d ON d.id = p.deviceId JOIN rooms r ON r.id = p.roomId ORDER BY d.name, p.startedAt;
-- Devices not seen in the last inventory
SELECT name, lastSeen FROM devices WHERE lastSeen < (SELECT MAX(lastSeen) FROM devices);
```

## History move

The command `migrate-history` (`HistoryMoveCommand`) gives every row of `entities` the level it hangs on. Without `--apply` it is a dry run that writes nothing and prints and saves the lists; with `--apply` it writes in one transaction, only rows that have none of the three columns yet, so a second run changes nothing. It never touches `entityChanges` or `entityHourlyAggregates`. A device's single placement begins with the first measurement of its entities (only earlier, never later), and a history under another room than today's becomes an ended placement in that room. The steps, the confirmation and the way back are in the migration plan of spec 001.

```sql
-- Which entities hang on what
SELECT COALESCE(f.name, r.name, h.name, '(none)') AS level, COUNT(*) FROM entities e
LEFT JOIN deviceFunctions f ON f.id = e.functionId LEFT JOIN rooms r ON r.id = e.roomId LEFT JOIN homes h ON h.id = e.homeId
GROUP BY level;
-- Entities the move left for a decision (none of the three, no accessory of that name was undecided)
SELECT HEX(id), characteristicType FROM entities WHERE functionId IS NULL AND roomId IS NULL AND homeId IS NULL;  -- on the old schema also placeId, serviceName
-- The orphaned functions: histories of services HomeKit no longer shows
SELECT f.name, e.characteristicType FROM deviceFunctions f
JOIN entities e ON e.functionId = f.id WHERE f.deviceId IS NULL;
```

## The schema step of ticket 007

`migrate-history` runs on the old shape of `entities` (it reads `placeId`, `serviceName` and `characteristicsName` with SQL, the model no longer knows them) and gives each row its level; the fireplace rows of the room `server` also get the types `fireplaceState` and `fireplaceQuestion`. Rows of several old names that land on the same level and type (a device renamed in HomeKit) stay without a level under "ohne Entscheidung": merge them by hand first. Then the SQL step turns the old shape into the one `InitialSchema` creates: it fills `journal.entityLevel` and `entityOwnerId` from the matching entity, drops the name columns and the old unique key, adds `ownerId`, the CHECK `= 1` and the unique key `uq_entities_owner_type_name` (over `nameKey`; a database without the column `name` gets it first from `scripts/migrations/add-measuring-point-name.sql`). The statements and their checks are in the migration plan (ticket 007); they are tested in `HistoryMoveMySQLTests`.

## Measuring point name for an existing database

A database created before `entities.name` existed gets the column, the generated `nameKey` and the new unique key from
`scripts/migrations/add-measuring-point-name.sql`, run once by hand after a backup (for example `mysql t < scripts/migrations/add-measuring-point-name.sql`).
Existing rows keep `name` `NULL`, so every key without a name finds the rows from before. The way back is in the script's header
and works only while no property has a name. `EntityStorageMySQLTests` runs the script on the old shape and keeps the rows readable.

## Moving data from the old schema

The old tables `entityItems` (wide, one column per characteristic), `automationRuns`, `heatingWrites` and `fireplaceSwitches` are not part of the schema.

- Old `entityItems` rows become `entities` plus `entityChanges` rows (`number` or `text` per characteristic).
- Old `automationRuns` rows become `journal` rows with kind `run`: id and runId are the old id, timestamp is startedAt, title is automationName, detail is the trigger summary, entityPlaceId and entityName are the trigger's place and name, entityCharacteristicsName and entityCharacteristicType are the trigger's, plus triggerKind, outcome, endedAt and errorDescription.
