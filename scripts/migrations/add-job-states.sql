-- Adds the job state table (Spec 004) to a database created before `jobStates` existed.
-- A new database gets the same shape from `InitialSchema`; run this by hand once on the existing one, after a backup.
-- The binary collation matches the other text tables: job names compare exactly as Swift does.
-- Way back: DROP TABLE jobStates (the jobs that use it then start without state).
CREATE TABLE IF NOT EXISTS jobStates (
  jobName VARCHAR(64) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_bin NOT NULL,
  json LONGBLOB NOT NULL,
  updatedAt DATETIME(6) NOT NULL,
  PRIMARY KEY (jobName)
);
