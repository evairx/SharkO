-- Versions database (Turso). turso_record.py runs this before each record; every statement is
-- IF NOT EXISTS, so it only creates what is missing.
CREATE TABLE IF NOT EXISTS environments (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  code TEXT NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS sources (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  code TEXT NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS actors (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  identifier TEXT NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS statuses (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  code TEXT NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS platforms (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  code TEXT NOT NULL UNIQUE
);

CREATE TABLE IF NOT EXISTS note_categories (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  code TEXT NOT NULL UNIQUE
);

-- A version belongs to one environment: dev and prod count on their own, so both can have a 0.0.1,
-- each with its own artifacts.
CREATE TABLE IF NOT EXISTS versions (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  tag TEXT NOT NULL,
  environment_id INTEGER NOT NULL,
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  UNIQUE (tag, environment_id),
  FOREIGN KEY (environment_id) REFERENCES environments(id) ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS version_notes (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  version_id INTEGER NOT NULL,
  category_id INTEGER NOT NULL,
  content TEXT NOT NULL,
  created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (version_id) REFERENCES versions(id) ON DELETE CASCADE,
  FOREIGN KEY (category_id) REFERENCES note_categories(id) ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS artifacts (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  version_id INTEGER NOT NULL,
  platform_id INTEGER NOT NULL,
  url TEXT NOT NULL,
  checksum_sha256 TEXT NOT NULL,
  size_bytes INTEGER NOT NULL CHECK (size_bytes >= 0),
  UNIQUE (version_id, platform_id, checksum_sha256),
  FOREIGN KEY (version_id) REFERENCES versions(id) ON DELETE CASCADE,
  FOREIGN KEY (platform_id) REFERENCES platforms(id) ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS deployments (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  version_id INTEGER NOT NULL,
  environment_id INTEGER NOT NULL,
  source_id INTEGER NOT NULL,
  actor_id INTEGER NOT NULL,
  reason TEXT NOT NULL,
  deployed_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (version_id) REFERENCES versions(id) ON DELETE RESTRICT,
  FOREIGN KEY (environment_id) REFERENCES environments(id) ON DELETE RESTRICT,
  FOREIGN KEY (source_id) REFERENCES sources(id) ON DELETE RESTRICT,
  FOREIGN KEY (actor_id) REFERENCES actors(id) ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS deployment_git_refs (
  deployment_id INTEGER PRIMARY KEY,
  commit_sha TEXT NOT NULL,
  branch TEXT NOT NULL,
  ci_run_id TEXT,
  FOREIGN KEY (deployment_id) REFERENCES deployments(id) ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS deployment_status_logs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  deployment_id INTEGER NOT NULL,
  status_id INTEGER NOT NULL,
  actor_id INTEGER NOT NULL,
  reason TEXT,
  changed_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (deployment_id) REFERENCES deployments(id) ON DELETE CASCADE,
  FOREIGN KEY (status_id) REFERENCES statuses(id) ON DELETE RESTRICT,
  FOREIGN KEY (actor_id) REFERENCES actors(id) ON DELETE RESTRICT
);

CREATE TABLE IF NOT EXISTS environment_current_deployments (
  environment_id INTEGER PRIMARY KEY,
  deployment_id INTEGER NOT NULL UNIQUE,
  updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
  FOREIGN KEY (environment_id) REFERENCES environments(id) ON DELETE RESTRICT,
  FOREIGN KEY (deployment_id) REFERENCES deployments(id) ON DELETE RESTRICT
);

CREATE INDEX IF NOT EXISTS idx_versions_environment_id ON versions (environment_id);
CREATE INDEX IF NOT EXISTS idx_version_notes_version_id ON version_notes (version_id);
CREATE INDEX IF NOT EXISTS idx_version_notes_category_id ON version_notes (category_id);
CREATE INDEX IF NOT EXISTS idx_artifacts_version_id ON artifacts (version_id);
CREATE INDEX IF NOT EXISTS idx_artifacts_platform_id ON artifacts (platform_id);
CREATE INDEX IF NOT EXISTS idx_deployments_version_id ON deployments (version_id);
CREATE INDEX IF NOT EXISTS idx_deployments_env_date ON deployments (environment_id, deployed_at DESC);
CREATE INDEX IF NOT EXISTS idx_deployments_source_id ON deployments (source_id);
CREATE INDEX IF NOT EXISTS idx_deployments_actor_id ON deployments (actor_id);
CREATE INDEX IF NOT EXISTS idx_deployment_status_logs_deployment_date ON deployment_status_logs (deployment_id, changed_at DESC);
CREATE INDEX IF NOT EXISTS idx_deployment_status_logs_status_id ON deployment_status_logs (status_id);
CREATE INDEX IF NOT EXISTS idx_deployment_status_logs_actor_id ON deployment_status_logs (actor_id);

-- The contracts of a version (src/launcher/abi.zig), which the Worker publishes with it: the exe's
-- host contract it was built with, the oldest exe its core runs on, the engine's contract and the
-- oldest engine its core runs with.
CREATE TABLE IF NOT EXISTS version_contracts (
  version_id INTEGER PRIMARY KEY,
  exe_contract INTEGER NOT NULL,
  min_exe INTEGER NOT NULL,
  engine_contract INTEGER NOT NULL,
  min_engine INTEGER NOT NULL,
  FOREIGN KEY (version_id) REFERENCES versions(id) ON DELETE CASCADE
);
