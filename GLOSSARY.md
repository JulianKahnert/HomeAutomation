# Glossary

Domain language of HomeAutomation's heating control. German UI terms in parentheses.

**Report** (Meldung)
One state of one property as a source sends it to the server (`HomeEvent.change(Reading)`: the property's key, the value, and the place the device stands at at that moment, resolved once when the report arrives). A source may report as often as it wants, also a value it reported before; the server alone decides whether a report is a change. A report whose values differ from the property's current state, or the first report of a property the server has never seen, is a change: it is stored and reaches the automations.
_Avoid_: event (for a single report), update

**Replay** (Wiederholung)
A report whose values equal the entity's current state; only its timestamp differs. A replay is no change, however long ago the last change was: it is not stored and triggers no automation. It still counts as a sign of life for HomeKit and is still checked against the last command, so a command the device did not take can be sent again. The server holds the current state of every entity in memory for as long as the process lives.

An older report is neither: a report with origin `homekit` whose timestamp is older than the timestamp of the entity's current state, when that state also has origin `homekit`, is dropped. It is not stored, triggers no automation and leaves the current state as it is, so a late answer from HomeKit (a slow read of a resync) cannot overwrite a newer one. Reports of different origins are not compared, because adapter and server have their own clocks; an equal timestamp is not older.

**Room** (Raum)
A room of HomeKit in which devices stand; it belongs to exactly one home. Automations name rooms in queries (`home`, `room`), no longer entity ids. Garage and garden are rooms without heating.
_Avoid_: area

**Heating room** (Heizraum)
A room with a heating configuration: its radiators are controlled together and one heating automation is the only writer of its radiator targets. Every heating room is a room, not every room a heating room. Radiators, window contacts and sensors of a heating room are found by queries.

**Radiator** (Heizkörper)
One thermostat valve device, e.g. an Eve Thermo. A room has one or more.

**Plan** (Plan, Zeitplan)
The schedule of a room: switch points per weekday group. Lives in the configuration, not at runtime.

**Switch point** (Schaltpunkt)
A time of day with a target temperature in a plan. The server writes only at switch points and on events.

**Plan target** (Plan-Soll)
The target temperature the plan defines for a room at a moment, without any calibration offset of a radiator.

**Actual** (Ist)
The room's temperature: the room sensor if the room has one, otherwise the mean of its radiators' own measurements. Its source is always shown.

**Δ (delta)**
Actual minus plan target. The comfort band is ±0.5 K.

**Off** (aus)
A radiator that is not heating, written as `Active = 0`; frost and valve protection stay with the thermostat itself.

**Window-off** (Fenster-aus)
All radiators of a room are off while any of its window contacts has been open for the configured delay; when the last one closes, the room returns to its plan target at once.

**Contact** (Kontakt)
A sensor of a room that switches radiators off while it is open: a window contact or the fireplace mode (`RoomContact.window`, `RoomContact.fireplace`). A room names its contacts explicitly; an unreachable contact counts as closed. A window affects every radiator of the room; the fireplace affects the radiators listed with it (`.fireplace(radiators: [...])`), all of them when it lists none. Precedence is per radiator: a radiator is off while any contact that affects it is open, whatever the cause. It goes off when the first such contact has reached its own delay (the window delay for a window, counted from that contact's last state change so a restart does not restart it; none for the fireplace) and returns to its plan target at once when the last one closes, but only if the server switched it off: the room's own last write to the radiator is an off write, whichever contact's reason it carries (a duplicate off is not recorded, so after a handover between two contacts it can carry the earlier one's). An off write that failed and still waits for its retry counts as switched off too: a contact that closes before the retry went through writes the plan, and that command replaces the queued off. A contact that closes within the delay, or one the adapter re-sends as closed after a restart, writes nothing, however old its stored open row is. The off write carries the reason of the contact that took the radiator off (`window` or `fireplace`); the return to the plan carries the reason of the contact that just closed. A switch point or deploy while a contact is open leaves the radiators it affects off and records the new plan target for them without sending it (see plan history).

**Plan history** (Planverlauf)
The plan line of the room detail follows the stored states of the room's plan target (a server-owned property of the room). At a switch point while a radiator is off nothing is sent to it, but the server still reports the new plan target, so the plan line and Δ follow the plan. That report is no state of the radiator: it is no event, no observed change and not the "last write" that decides whether the radiator returns to the plan.

**Fireplace mode** (Kamin-Modus)
The configured radiators are off while the fireplace is on: every radiator of a room that lists the fireplace as a contact, or only the radiators listed with it. The fireplace mode is a server-owned property of the room the fireplace stands in (`fireplaceState` on a `.room` key, named in the configuration by a `FireplaceRoom`); no HomeKit property stands behind it, and there are as many fireplaces as the configuration names rooms for. It counts like an open window contact, but without the window delay. Only rooms that list a fireplace as a contact follow it, and they react at once: every change of the property reaches them as a `HomeEvent.change`. It is switched only from the FlowKit Controller app, the Heizung tab (toolbar button), the answer "Ja" of the fireplace reminder and the answer "Nein" of the fireplace question, never from Siri, the Home app or a HomeKit scene. The app switches it through `PUT /entities/state`; the new state holds at once, and `GET /heating/fireplaces` lists the fireplaces with their room ids and says for each whether it is on, since when, when the server asks (`asksAt`, `isAsking`) and when it ends without an answer. A repeated "on" does not restart the two hours.

**Fireplace reminder** (Kamin-Erinnerung)
Asks "Ist der Kamin an?" with a Live Activity on every device, started by push with an alert (`FireplaceReminder`); there is no plain push any more. It is sent when the temperature of the fireplace room's sensor has risen by the *rise* (default 1,0 K) within the *window* (default 30 minutes), measured against the lowest reading in the window. It is not sent while the fireplace is on, and not again within the *minimum interval* (default 2 hours, counted from the last reminder of this server process). Its buttons answer without opening the app: "Ja" switches the fireplace on, "Nein" changes nothing. The first answer on any device ends the Live Activity on every device. Without an answer it disappears after 30 minutes and changes nothing; a reminder swiped away counts as no answer and is not sent again. The server keeps no state of it: the server never switches the fireplace by itself, and the app shows no reminder outside the Live Activity. The reminder and the fireplace question share one Live Activity type, as they never run at once: the reminder only while the fireplace is off, the question only while it is on. This holds for one fireplace per house; with two configured fireplaces the reminder of one could replace or end the question of the other. A server restart within the 30 minutes loses the end, as the server keeps no state of the reminder: it then stays stale on the devices, without countdown, until iOS removes it.

**Fireplace state** (Kamin-Zustand)
The state of a server-owned fireplace property; a fireplace never switched is off. It does not depend on HomeKit: a degraded HomeKit (`HomeKitHealth.degraded`) stops the radiator writes, which are retried, not the fire, so the state stays what the owner switched. A switch the database could not save still holds in the server process, so an end stays an end. The history of the former Homebridge switch `Keller_Kamin_switcher` was carried over once; its old rows stay, but nothing reads them for the fireplace. The fireplace question and its end bound the damage of a fireplace left on.

**Fireplace question** (Kamin-Rückfrage)
Two hours (`Fireplace.maxDuration`) after the fireplace went on, and two hours after each answer "Ja", the `FireplaceTimeout` automation asks "Ist der Kamin noch an?" with a Live Activity on every device (`FireplaceAttributes`, started by push with an alert). Its buttons "Ja, noch an" and "Nein, aus" answer through `POST /heating/fireplaces/{roomId}/answer` without opening the app (the Live Activity carries the room id): "Nein" switches the fireplace off, "Ja" sets the next question two hours ahead. Once one resident answered, or the fireplace went off another way, the server ends the Live Activity on every device. The question is the server-owned deadline `fireplaceQuestion` of the same room: `running(until:)` is the next question after a "Ja", `overdue(since:)` the open question; one older than the switch-on belongs to an earlier fire and counts as none. The times are measured from the stored values, so a restart neither restarts nor skips them.

**Fireplace end** (Kamin-Ende)
Without an answer the `FireplaceTimeout` automation ends the fireplace 30 minutes (`Fireplace.answerTimeout`) after it asked, by setting the server's state, and sends the push "Kamin aus". The push goes out only from the run that switched it off, so once per question nobody answered.

**Send notification** (Benachrichtigung senden)
A generic push (`SendNotification`) with a title and a message, sent when a condition over states holds. The condition is a tree of `isOn` (a switch or a fireplace), `isOpen` (a contact), `all` and `any`; an unreadable part counts as false. It triggers only on a report that arms a part of the condition (a property that is now on or now open) and only if the whole condition holds afterwards: the fireplace going on while a window is open, a window opening while the fireplace is on, and a second window opening while the first is open each send a push; a window closing, the fireplace going off, a clock or sun event or a server start never do. There is no minimum interval and no repeat; the push id is `send-notification|` plus the automation's name. Its `interruptionLevel` (default `active`) says how hard the push tries to reach the user: `passive` is silent, held back by Focus and Do Not Disturb and does not wake the screen; `active` plays the sound unless the phone is muted and is held back by Focus; `timeSensitive` breaks through Focus and Do Not Disturb with sound and stays on the lock screen longer, still respecting the mute switch (relevance score 1.0). There is no `critical` level: it needs an Apple entitlement and would bypass the mute switch. With `retractWhenCleared` (default off) the push is retracted ("zurückgezogen") from the phones when a report clears the condition after this automation sent it: the last relevant window closing or the fireplace going off. The retract is a silent background push (`content-available`, no alert) carrying the push id; the Controller app removes the delivered notifications of that id from its notification centre. Whether the push was sent is remembered in memory only, so after a server restart nothing is retracted.

**Restart and deploy** (Neustart und Deploy)
On a server start each room re-applies only its overrides (a window open, the fireplace on) from the stored contact states and the stored fireplace state, without waiting for the adapter to re-send them, and writes no plan target: manual values survive. After a configuration deploy each room writes its current plan target once (reason `system`).

**Reason** (Grund)
Why the server wrote a radiator target: `plan`, `window`, `fireplace` or `system`. Stored with each write in the action log.

**Observed change** (beobachtet)
A radiator's target differs from the value the server wrote last. Derived for display; the server does not react to it.

**Heating write** (Heizungs-Schreibvorgang)
One command of the server to a radiator, a row of the journal with its reason (`plan`, `window`, `fireplace` or `system`) and the written value. The events of the Heizung tab are built from these rows; the plan target comes from the plan target entity's history. Written by `HomeManager` for every executed radiator command that runs inside a `HeatingWriteContext`; kept for good (the rows are small, and SQL queries over the long term are the point), no cleanup job deletes them.

**Global configuration** (globale Konfiguration)
The values every room shares unless it overrides them: the standard plan and the window delay. Built once in the configuration repository and handed to each room automation.

**Server start / config deploy** (Serverstart / Konfigurations-Deploy)
Two separate events for automations (`HomeEvent.serverStarted`, `.configDeployed`). A server start writes nothing to the radiators, so manual changes at a radiator survive it; it sets up again what the adapter's resync no longer triggers, because a replay is no change: an open window is registered with the opening time of its stored state, and motion still held in the dark switches the light on. A deploy makes every room write its current plan target once, with reason `system`.


**Time grid** (Zeitraster)
The samples of a room detail: one every 5 minutes (30 minutes for 7 days), ending now. Each sample holds the last stored value at or before its time, because values are only stored when they change. Actual value and valves are `null` when the last reading is older than the sensor failure limit (6 hours unless configured otherwise) or when there is none yet.

**Gap** (Lücke)
Two meanings, kept apart. In the data: a stretch of the time grid without an actual value; lines are not drawn across it. In the chart: the area between the actual line and the plan line, coloured by Δ (blue too cold, grey in the comfort band, orange too warm).

**Room detail** (Raumdetail)
What `GET /heating/rooms/{roomId}?range=2h|24h|7d` answers and the Heizung tab draws for one room: actual, plan target, Δ and one valve percentage per radiator on the time grid. The plan target comes from the stored states of the room's plan target and falls back to the room's plan before the first state in the range.

**Overview** (Übersicht)
The first view of the Heizung tab: one Δ bar per room, coldest first, rooms without an actual value last. Per room the server answers actual, plan target, Δ and the source of the actual value (`GET /heating/overview`); the room's name and axis label come from the optional `displayName` and `shortLabel` of its `RoomHeating` (the room name and a label derived from it without them); sorting is derived in the Controller, and bars and selection are matched by room id (`RoomID`), never by label. The bars run on a fixed scale of ±3 K; a bar beyond it runs off the end of the plot instead of rescaling it.

**Heatmap cell** (Heatmap-Zelle)
One cell of the week heatmap: the mean Δ of one room over one six-hour segment (0–6, 6–12, 12–18, 18–24 o'clock) of a local day in Europe/Berlin, computed from the 30-minute grid of the room detail. A cell is `null` (hatched in the app) when more than half of the samples of its segment have no actual value (exactly half still counts). Days and segments follow the local clock, so a day with 23 or 25 hours has shorter or longer segments. The overview endpoint carries the cells of the last seven local days, today included; the current segment counts only the samples up to now.

**Week heatmap** (Wochen-Heatmap)
The card "Woche" of the Heizung tab: rooms × days × four segments as rounded cells, coloured like the bars (blue too cold, grey in the comfort band, orange too warm, deeper tint for a larger Δ), hatched without actual value. The value appears only on tap or hover; there is no legend.

**Heating event** (Ereignis)
Something that happened in a room, in the room detail's `events` (`source`, title, reason, real `start`, optional `end`, `pin`): `plan` (a plan switch, from the plan writes), `window` and `fireplace` (from the contact's history, for the fireplace the history of its entity, with a duration; a window counts only when the server wrote for it, the fireplace the server switched off because nobody answered says the timeout ended it), `observed` and `system` (see observed change and heating write reason). An event that began before the range keeps its real start and its `pin` sits at the range start; events outside the range are dropped. Several radiators written within a minute are one event.

**Pin** (Pin)
The small SF Symbol above the room detail's chart for one event: `calendar` plan, `window.vertical.open` window, `flame` fireplace, `hand.raised` observed, `gearshape` system. At most two rows; a pin that finds both rows taken joins the last pin of the second row as a "+n" pin that lists all of them. Plan pins show up to 24 h only. Tapping or hovering shows the reason, as a popover on Mac and iPad and as an inline card on iPhone. Window and fireplace events with a duration also draw an area over the plot. There is no legend.

## Home model

Terms of the home model (ADR-009, ADR-010, ADR-011), aligned with the knowledge base glossary. The names the code uses: `HomeName`, `RoomName`, `DeviceName` and `FunctionName` (what HomeKit calls them; a query names them), `HomeID`, `RoomID`, `DeviceID` and `FunctionID` (the server's own identities), `PropertyKey` (the level a property hangs on plus its type), `Place` (where a device stands at the moment of a report), `Reading` (a report with key and place), `DeviceQuery`, `FunctionQuery` (`matches(_:)` decides on a `Reading` alone). A home names its location in the configuration (`HomeLocation`); a home without an entry has no location, and nothing that needs the sun or the weather runs there (there is no standard location).

**Home** (Zuhause)
A home of HomeKit, the top level. Every room belongs to exactly one home, and the home is part of the identity of everything below it.

**Zone** (Zone)
A named group of rooms of a home (EG, OG, UG, Außen). It only groups and is no part of an identity.

**Device** (Gerät)
Mostly one physical product in a room, otherwise a virtual switch; it has one or more functions. Its identity is the server's; name, room and serial number are traits that may change.

**Function** (Funktion)
A part of a device that does something on its own, e.g. the motion sensor and the battery of an Eve Motion. In HomeKit a service. Every property of a device belongs to exactly one function.

**Placement** (Aufstellung)
The time span in which a device stands in a room: device, room, from, to. The measurements hang on the device, the placement says for which room they counted at which time. A placement is never deleted, it only ends. The adapter reports a room change as soon as HomeKit knows it; the server then pulls the inventory and ends the open placement.

**Orphaned function** (verwaiste Funktion)
A function without a device (`deviceFunctions.deviceId` is NULL): the history of a service that HomeKit no longer shows. The move of the histories creates one per such service so its values stay readable; it has no placement and no room.

**Property** (Eigenschaft)
A single measurement or state: motion, battery level, price, plan target. It hangs on one level of the model, a home, a room or a function, and is addressed by its `PropertyKey`: the level with its own id type (`HomeID`, `RoomID`, `FunctionID`) plus the type of the property. Its origin does not change that. The old `EntityId` (room, accessory and service names) and `PlaceId` are gone.

**Measuring point** (Messstelle)
The optional name of a property (`PropertyKey.name`) when a room or a home holds several values of one type, for example the flow and the return temperature of the heat pump in the cellar (`genericTemperature`, named "Vorlauf" and "Rücklauf"). Without a measuring point a property is unique by level and type; with one, the name is part of its identity, its coding and its description (ADR-014, extending ADR-010). A payload without a name is read without one. It exists only for server-owned properties, and `GET /properties` and the history query filter by it.

**Query** (Abfrage)
How an automation names places: home, room, a kind of property and optionally a device and a function (`FunctionQuery`; the configuration writes a `DeviceQuery` without the kind, each device class adds its kind). A query is resolved at each event and each command against the current state of the model, never stored as an entity id. Several hits are the normal case: every hit triggers, every hit is commanded; "is it open" means any hit. A query without a hit refuses a deploy (HTTP 422, the queries are named). A device moved to another room no longer fits the queries of its old room, from its next report on.
_Avoid_: entity id (for what an automation names)

## Server core

Terms of the server core after the levers. Entries describe the target form; they are in force once the ticket that builds them is done.

**Deadline** (Frist)
A value kind with three cases: none, running until a moment, overdue. One stored row holds it: the number for the end, the text for the case.

**Fensterschließzeit**
The end of a window's deadline: the moment by which an open window has to be closed. Once it has passed, the deadline is overdue (überschritten).

**Projection** (Projektion)
An automation without own state and without waiting: it reads entities and hands a computed result over as a delivery. For a projection events are worked through in order, none is replaced or collapsed, so no alert is lost. The window projection computes the Live Activity content.

**Delivery** (Zustellung)
A push the server hands to the notification adapter, which executes deliveries in the order they were handed over and knows no feature. Automations reach it through one method at the `HomeManager`, not through `perform`. A delivery is an alert push, a retract of an alert push, or a Live Activity start, update or end.

**Value kind** (Werttyp)
The kind of value a state carries: Bool, number or text, with one descriptor per kind that names unit, display and storage rule. Not the storage policy's `StorageKind`, which only groups characteristic types by retention and rollup rules.

**Unit** (Einheit)
The physical unit a number of a characteristic type is stored in, named by the type's descriptor (m³, kWh, bar, °C, EUR/kWh). One per type and fixed: the stored number never carries its own unit. A type stands for a meaning, not a unit; two types may share a unit (gas and water meter reading, both m³).

**Origin** (Herkunft)
Where a change came from: `homekit`, `server`, `app`, or the name of a polling job. Only `homekit` counts as a sign of life of HomeKit.

**Report** (Meldung)
Telling the `HomeManager` a new state: an adapter reports what a device says, the server reports what it owns itself. A report is checked and set at once, tells the caller whether it changed, and a repeat changes nothing. It is not a command; the command path stays reserved for devices (ADR-003).

**Server-owned property** (servereigene Eigenschaft)
A property no device stands behind: the server keeps its state itself and reports it with origin `server` or, when the app sets it, `app`. Examples: the fireplace, a window's deadline, the plan target of a room. It hangs on the home (outdoor temperature, electricity price, hot water temperature and water pressure of an external heating appliance: each home has its own, the location comes from the configuration at the home), a room (plan target, fireplace state and question, the setpoint of an external heating appliance) or a function (a window's deadline, on the contact's function). There is no room `server`; the property key says where it hangs (`PropertyKey.isServerOwned`).

**External heating appliance** (externes Heizgerät)
A boiler or heat pump that regulates itself and that a plugin reads from outside HomeKit. Its values are server-owned and carry the plugin job's name as origin: `heatingSetPoint` (what the appliance currently targets for a room, in °C; hangs on the room, never the plan target `targetTemperature`), `hotWaterTemperature` (°C) and `waterPressure` (bar), both on the home. The room's `temperatureSensor` may be reported the same way. No automation reads them yet; they are stored and shown like any value kind.

**Meter reading** (Zählerstand)
The cumulative reading of a meter that a plugin job reads from outside HomeKit, as a server-owned number on the home with the job's name as origin: `gasMeterReading` (m³), `electricityImportReading` (kWh drawn from the grid, Bezug) and `electricityExportReading` (kWh fed into the grid, Einspeisung). The export reading is not the PV yield: what the house uses of its own PV power never passes the meter. Only the reading is stored, never a rate or a consumption. The server judges plausibility itself, not the device (its verdict is ignored): from the device's recent raw readings it stores only a value that is at least the stored one, at most the stored one plus the meter's maximum rate times the elapsed time, and seen at least twice within a window, the smallest such value (a camera misreads the same dial the same wrong way again and again, and a misread upwards would lock in). A standing meter is healthy. When for two hours every reading is outside those bounds (all below the stored value, or all above its rate bound), the stored value was a misread or a placeholder and the smallest value seen twice in that span replaces it; no stored row is deleted. The timestamp is the server's, never the device's. When the meter is replaced, the reading starts again low; the consumption across that point counts 0. Kept raw forever.
_Avoid_: counter value, meter value

**Consumption** (Verbrauch)
What a meter measured in a period, computed from its readings and never stored (`MeterConsumption`): linear between two readings, unknown where no reading covers the period and partial where they cover only a part of it, such as the running month. Its cost takes each stretch at the electricity price of the time.

**Delivered energy** (gelieferte Energie)
The energy a source delivered within one period, as a server-owned number on the home in kWh (`energyDelivered`), reported by a plugin job with the timestamp of the period (for example one hour). Not a meter reading: it does not accumulate. Heating and hot water are told apart by the measuring point.

**Generic state** (generischer Zustand)
One state of an appliance or system as a text (`genericState`, for example an operating mode or status), as a server-owned value on the home. Several are told apart by the measuring point.

**Job state** (Job-Zustand)
The one `Codable` value a scheduled job keeps under its job name between runs, stored as JSON with its update time in the table `jobStates`, so a server restart loses nothing. A job reaches only its own through the plugin context (`jobState(for:)`). A stored value that no longer decodes counts as no state. It is not a property: nothing of it appears in the history or the API.
_Avoid_: job storage, checkpoint

**Consumption** (Verbrauch)
The difference of two meter readings over a period, in the meter's unit or converted. Always derived when read, never stored.

**Gas conversion factor** (Gas-Umrechnungsfaktor)
The factor that turns m³ of gas into kWh: Zustandszahl × Brennwert from the gas bill. It changes with every bill, so it applies when a consumption is read, never to a stored reading.

**Server plugin** (Server-Plugin)
A private Swift package that links `ServerKit`, starts the server with itself and contributes scheduled jobs. It reads its settings from the environment; it never sees the configuration of the config repo.
_Avoid_: private job

**Scheduled job** (geplanter Job)
Work the scheduler runs on a cadence of whole minutes, built in or contributed by a server plugin. A polling job is a scheduled job.

**Job status** (Job-Status)
What the scheduler knows about one scheduled job, in memory only (gone after a restart): last run, last success, consecutive failures and last error. Every run ends with an outcome the job chooses (ok, failed, degraded, server-degraded; a thrown error is failed). A job is green after ok, yellow after failed, and red after degraded or server-degraded; the job escalates itself from the context the scheduler gives it (last success, failures in a row, server start). A red job raises the alert: the `HealthCheck` automation pings healthchecks.io `/fail` with the job's reason. Only a server-degraded job also makes `/health` answer 503 (and so the container unhealthy); no job is server-degraded today. The status board in the Controller app shows the adapter link and every job's status.

**Degraded** (beeinträchtigt)
The server runs but something it is responsible for does not: the adapter link is down, HomeKit is degraded, or a job is red. The healthchecks.io ping turns into a failure with the reason; `/health` answers 503 only for the adapter link, HomeKit and a server-degraded job, not for a merely degraded job.

**Polling job** (Polling-Job)
A job of the scheduler with a cadence that polls a source (valves, weather, price), feeds the result into the event stream with the job's name as origin and logs an error once per disturbance.

**Polled characteristic** (aktiv gelesene Eigenschaft)
A HomeKit characteristic the adapter reads itself instead of waiting for a notification: battery level, temperature and humidity. It is read on every full resync and every three hours and sent as a normal report with origin `homekit`. The battery is not subscribed, because more subscriptions make HomeKit drop notifications.

**HomeKit inventory** (HomeKit-Bestand)
The list of everything HomeKit has, one row per characteristic, mapped to our model or not, in the table `homekitInventory`. The server pulls it from the adapter after each connect and once a day; it is the query surface for "what does HomeKit have that our automations do not use". Not the same as the entities, which are only the mapped characteristics that reported.

**Lane** (Spur)
The queue of events one automation works through in order. A slow automation delays only its own lane. When several changes of the same entity wait in one lane only the newest stays; events without a state (button press, clock, sun, server start, deploy) are never collapsed.

**Journal** (Journal)
The one record of runs, commands and pushes, one table with an entry per kind. A command entry carries its reason (`plan`, `window`, `fireplace`, `system`).
