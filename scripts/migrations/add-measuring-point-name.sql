-- Adds the measuring point (ADR-014) to a database created before `entities.name` existed.
-- A new database gets the same shape from `InitialSchema`; run this by hand once on the existing one, after a backup.
--
-- `name` stays NULL for every existing row. MySQL treats NULLs in a unique key as distinct, so the key runs over the
-- generated `nameKey` (the name, '' for none): one property per level, type and name, and still one without a name.
-- Way back (only while no property has a name): drop uq_entities_owner_type_name, nameKey and name, then
-- ADD CONSTRAINT uq_entities_owner_type UNIQUE (ownerId, characteristicType).
ALTER TABLE entities
  ADD COLUMN name VARCHAR(64) NULL,
  ADD COLUMN nameKey VARCHAR(64) GENERATED ALWAYS AS (COALESCE(name, '')) STORED NOT NULL,
  DROP INDEX uq_entities_owner_type,
  ADD CONSTRAINT uq_entities_owner_type_name UNIQUE (ownerId, characteristicType, nameKey);
