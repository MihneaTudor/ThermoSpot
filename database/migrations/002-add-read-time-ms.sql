ALTER TABLE readings
  ADD COLUMN read_time_ms BIGINT UNSIGNED NULL AFTER recorded_at;
