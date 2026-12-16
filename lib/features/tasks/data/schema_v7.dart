/// SQL of local schema version 7: the recoverable Trash (ADR 0005).
///
/// * `projects` and `tasks` get `trashed_at` and `trash_batch_id` (both NULL, or
///   both set by one trash action). A trashed row is not deleted: it keeps its
///   id, its parent and its archived status, and is restored from the Trash.
/// * `sync_outbox` is rebuilt (SQLite cannot widen a CHECK) so `op_type` also
///   accepts `trash` and `restore`. Rows are copied with their sequence numbers;
///   indexes and triggers are recreated unchanged.
/// * A build older than version 7 refuses the file untouched.
library;

const List<String> schemaV7Statements = [
  'ALTER TABLE projects ADD COLUMN trashed_at TEXT NULL',
  'ALTER TABLE projects ADD COLUMN trash_batch_id TEXT NULL',
  'ALTER TABLE tasks ADD COLUMN trashed_at TEXT NULL',
  'ALTER TABLE tasks ADD COLUMN trash_batch_id TEXT NULL',
  '''
CREATE TABLE sync_outbox_v7 (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  operation_id TEXT NOT NULL UNIQUE,
  entity_type TEXT NOT NULL CHECK (entity_type IN ('project', 'task')),
  entity_id TEXT NOT NULL,
  op_type TEXT NOT NULL CHECK (op_type IN ('create', 'update', 'delete', 'trash', 'restore')),
  observed_base_version INTEGER NOT NULL CHECK (observed_base_version >= 0),
  base_version INTEGER NULL CHECK (base_version IS NULL OR base_version >= 0),
  payload_json TEXT NOT NULL,
  payload_bytes INTEGER NOT NULL CHECK (payload_bytes BETWEEN 1 AND 229376),
  created_at_utc TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'pending'
    CHECK (state IN ('pending', 'in_flight', 'applied', 'conflict', 'rejected')),
  attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  last_error TEXT NULL,
  request_id TEXT NULL,
  sent_at TEXT NULL,
  server_result_json TEXT NULL,
  applied_version INTEGER NULL,
  version_before INTEGER NULL,
  error_code TEXT NULL,
  conflict_id TEXT NULL,
  handled_at_utc TEXT NULL,
  depends_on_seq INTEGER NULL REFERENCES sync_outbox (seq),
  CHECK (op_type <> 'create' OR (observed_base_version = 0 AND (base_version IS NULL OR base_version = 0))),
  CHECK (op_type = 'create' OR observed_base_version > 0 OR depends_on_seq IS NOT NULL),
  CHECK (op_type = 'create' OR base_version IS NULL OR base_version >= 1)
)
''',
  '''
INSERT INTO sync_outbox_v7 (seq, operation_id, entity_type, entity_id, op_type, observed_base_version, base_version, payload_json, payload_bytes, created_at_utc, state, attempts, last_error, request_id, sent_at, server_result_json, applied_version, version_before, error_code, conflict_id, handled_at_utc, depends_on_seq)
SELECT seq, operation_id, entity_type, entity_id, op_type, observed_base_version, base_version, payload_json, payload_bytes, created_at_utc, state, attempts, last_error, request_id, sent_at, server_result_json, applied_version, version_before, error_code, conflict_id, handled_at_utc, depends_on_seq FROM sync_outbox
''',
  'DROP TABLE sync_outbox',
  'ALTER TABLE sync_outbox_v7 RENAME TO sync_outbox',
  'CREATE INDEX sync_outbox_by_entity ON sync_outbox (entity_type, entity_id, seq)',
  'CREATE INDEX sync_outbox_by_state ON sync_outbox (state, seq)',
  '''
CREATE UNIQUE INDEX sync_one_inflight ON sync_outbox (entity_type, entity_id)
  WHERE state = 'in_flight'
''',
  '''
CREATE UNIQUE INDEX sync_one_live_create ON sync_outbox (entity_type, entity_id)
  WHERE op_type = 'create' AND state IN ('pending', 'in_flight', 'applied')
''',
  '''
CREATE TRIGGER sync_outbox_identity_immutable
BEFORE UPDATE OF operation_id, entity_type, entity_id, op_type, observed_base_version, created_at_utc, seq
ON sync_outbox
WHEN NEW.operation_id IS NOT OLD.operation_id OR NEW.entity_type IS NOT OLD.entity_type
  OR NEW.entity_id IS NOT OLD.entity_id OR NEW.op_type IS NOT OLD.op_type
  OR NEW.observed_base_version IS NOT OLD.observed_base_version
  OR NEW.created_at_utc IS NOT OLD.created_at_utc OR NEW.seq IS NOT OLD.seq
BEGIN SELECT RAISE(ABORT, 'outbox operation identity is immutable'); END
''',
  '''
CREATE TRIGGER sync_outbox_claimed_immutable
BEFORE UPDATE OF payload_json, payload_bytes, base_version ON sync_outbox
WHEN OLD.base_version IS NOT NULL
  AND (NEW.payload_json IS NOT OLD.payload_json OR NEW.payload_bytes IS NOT OLD.payload_bytes
       OR NEW.base_version IS NOT OLD.base_version)
BEGIN SELECT RAISE(ABORT, 'a claimed outbox operation is immutable'); END
''',
  '''
CREATE TRIGGER sync_outbox_state_machine
BEFORE UPDATE OF state ON sync_outbox
WHEN NEW.state IS NOT OLD.state AND NOT (
  (OLD.state = 'pending' AND NEW.state = 'in_flight')
  OR (OLD.state = 'in_flight' AND NEW.state IN ('pending', 'applied', 'conflict', 'rejected')))
BEGIN SELECT RAISE(ABORT, 'illegal outbox state transition'); END
''',
  '''
CREATE TRIGGER sync_outbox_result_write_once
BEFORE UPDATE OF server_result_json, applied_version, version_before, error_code, conflict_id ON sync_outbox
WHEN OLD.state IN ('applied', 'conflict', 'rejected')
  AND (NEW.server_result_json IS NOT OLD.server_result_json OR NEW.applied_version IS NOT OLD.applied_version
       OR NEW.version_before IS NOT OLD.version_before OR NEW.error_code IS NOT OLD.error_code
       OR NEW.conflict_id IS NOT OLD.conflict_id)
BEGIN SELECT RAISE(ABORT, 'an outbox result is written once'); END
''',
  '''
CREATE TRIGGER sync_outbox_handled_write_once
BEFORE UPDATE OF handled_at_utc ON sync_outbox
WHEN NEW.handled_at_utc IS NOT OLD.handled_at_utc
  AND (OLD.handled_at_utc IS NOT NULL OR OLD.state NOT IN ('conflict', 'rejected'))
BEGIN SELECT RAISE(ABORT, 'handled marker is written once, for conflict or rejected operations only'); END
''',
  '''
CREATE TRIGGER sync_outbox_no_delete_claimed
BEFORE DELETE ON sync_outbox
WHEN OLD.state <> 'pending' OR OLD.base_version IS NOT NULL
BEGIN SELECT RAISE(ABORT, 'claimed outbox operations are never deleted'); END
''',
];
