BEGIN;

-- Planning deliberately has no foreign keys, triggers or revision coupling to
-- cupboard/meal data. A household lock serialises CAS and idempotency checks.
CREATE TABLE IF NOT EXISTS planning_households (
  id text PRIMARY KEY,
  revision bigint NOT NULL DEFAULT 0 CHECK (revision >= 0),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE OR REPLACE FUNCTION planning_valid_date(value text)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
  RETURN value IS NOT NULL AND value ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    AND value::date BETWEEN DATE '1900-01-01' AND DATE '2200-12-31'
    AND to_char(value::date, 'YYYY-MM-DD') = value;
EXCEPTION WHEN OTHERS THEN RETURN false;
END;
$$;

CREATE OR REPLACE FUNCTION planning_valid_days(value jsonb)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE days numeric;
BEGIN
  IF jsonb_typeof(value) IS DISTINCT FROM 'number' THEN RETURN false; END IF;
  days := value::numeric;
  RETURN days BETWEEN 0 AND 366 AND mod(days * 2, 1) = 0;
EXCEPTION WHEN OTHERS THEN RETURN false;
END;
$$;

CREATE OR REPLACE FUNCTION planning_valid_payload(record_kind text, record_id text, p jsonb)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE entry jsonb; date_key text; seen text[] := '{}'; month_start integer; day_start integer;
BEGIN
  IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR octet_length(p::text) > 32768 THEN RETURN false; END IF;
  IF record_kind = 'reminder' THEN
    RETURN jsonb_typeof(p->'title') = 'string' AND char_length(btrim(p->>'title')) BETWEEN 1 AND 240
      AND char_length(p->>'title') <= 240
      AND p->>'person' IN ('zac', 'adiba')
      AND p->>'priority' IN ('high', 'normal', 'low')
      AND jsonb_typeof(p->'completed') = 'boolean'
      AND (p->'dueDate' = 'null'::jsonb OR planning_valid_date(p->>'dueDate'));
  ELSIF record_kind = 'leaveSettings' THEN
    IF p->>'person' NOT IN ('zac', 'adiba') OR record_id <> 'settings-' || (p->>'person')
      OR jsonb_typeof(p->'person') IS DISTINCT FROM 'string'
      OR jsonb_typeof(p->'employer') IS DISTINCT FROM 'string' OR char_length(p->>'employer') > 160
      OR NOT planning_valid_days(p->'annualDays')
      OR jsonb_typeof(p->'yearStartMonth') IS DISTINCT FROM 'number'
      OR jsonb_typeof(p->'yearStartDay') IS DISTINCT FROM 'number'
      OR jsonb_typeof(p->'bankHolidaysExtra') IS DISTINCT FROM 'boolean'
      OR COALESCE(p->>'bankHolidayRegion', '') NOT IN ('england-and-wales', 'scotland', 'northern-ireland')
      OR jsonb_typeof(p->'workdays') IS DISTINCT FROM 'array'
      OR jsonb_typeof(p->'allowanceOverrides') IS DISTINCT FROM 'array'
      OR jsonb_typeof(p->'openingBalances') IS DISTINCT FROM 'array'
    THEN RETURN false; END IF;
    IF (p->>'yearStartMonth')::numeric <> trunc((p->>'yearStartMonth')::numeric)
      OR (p->>'yearStartDay')::numeric <> trunc((p->>'yearStartDay')::numeric) THEN RETURN false; END IF;
    month_start := (p->>'yearStartMonth')::integer; day_start := (p->>'yearStartDay')::integer;
    -- A recurring anniversary must exist in every year, so 29 February is invalid.
    IF month_start NOT BETWEEN 1 AND 12 OR day_start NOT BETWEEN 1 AND 31
      OR NOT planning_valid_date('2001-' || lpad(month_start::text, 2, '0') || '-' || lpad(day_start::text, 2, '0'))
      OR jsonb_array_length(p->'workdays') NOT BETWEEN 1 AND 7
      OR jsonb_array_length(p->'allowanceOverrides') > 100
      OR jsonb_array_length(p->'openingBalances') > 100 THEN RETURN false; END IF;
    FOR entry IN SELECT value FROM jsonb_array_elements(p->'workdays') LOOP
      IF jsonb_typeof(entry) IS DISTINCT FROM 'number' OR entry::text NOT IN ('1','2','3','4','5','6','7')
        OR entry::text = ANY(seen) THEN RETURN false; END IF;
      seen := array_append(seen, entry::text);
    END LOOP;
    seen := '{}';
    FOR entry IN SELECT value FROM jsonb_array_elements(p->'allowanceOverrides') LOOP
      date_key := entry->>'yearStart';
      IF jsonb_typeof(entry) IS DISTINCT FROM 'object' OR NOT planning_valid_date(date_key)
        OR extract(month FROM date_key::date) <> month_start OR extract(day FROM date_key::date) <> day_start
        OR NOT planning_valid_days(entry->'days') OR jsonb_typeof(entry->'estimated') IS DISTINCT FROM 'boolean'
        OR (entry ? 'note' AND (jsonb_typeof(entry->'note') IS DISTINCT FROM 'string' OR char_length(entry->>'note') > 240))
        OR date_key = ANY(seen) THEN RETURN false; END IF;
      seen := array_append(seen, date_key);
    END LOOP;
    seen := '{}';
    FOR entry IN SELECT value FROM jsonb_array_elements(p->'openingBalances') LOOP
      date_key := entry->>'asOf';
      IF jsonb_typeof(entry) IS DISTINCT FROM 'object' OR NOT planning_valid_date(date_key)
        OR NOT planning_valid_days(entry->'days') OR jsonb_typeof(entry->'estimated') IS DISTINCT FROM 'boolean'
        -- Absent means zero for older clients. Preserve the original payload
        -- rather than silently rewriting a user's saved balance or allowance.
        OR (entry ? 'bookedDaysIncluded' AND NOT planning_valid_days(entry->'bookedDaysIncluded'))
        OR date_key = ANY(seen) THEN RETURN false; END IF;
      seen := array_append(seen, date_key);
    END LOOP;
    RETURN true;
  ELSIF record_kind = 'leaveBooking' THEN
    IF jsonb_typeof(p->'title') IS DISTINCT FROM 'string'
      OR char_length(btrim(p->>'title')) NOT BETWEEN 1 AND 240 OR char_length(p->>'title') > 240
      OR jsonb_typeof(p->'people') IS DISTINCT FROM 'array'
      OR jsonb_typeof(p->'halfDay') IS DISTINCT FROM 'boolean' THEN RETURN false; END IF;
    IF jsonb_array_length(p->'people') NOT BETWEEN 1 AND 2 THEN RETURN false; END IF;
    FOR entry IN SELECT value FROM jsonb_array_elements(p->'people') LOOP
      IF entry NOT IN ('"zac"'::jsonb, '"adiba"'::jsonb) OR entry::text = ANY(seen) THEN RETURN false; END IF;
      seen := array_append(seen, entry::text);
    END LOOP;
    IF p->'startDate' = 'null'::jsonb AND p->'endDate' = 'null'::jsonb THEN
      RETURN planning_valid_days(p->'reservedDays') AND (p->>'reservedDays')::numeric > 0
        AND planning_valid_date(p->>'reservedYearStart');
    END IF;
    IF NOT planning_valid_date(p->>'startDate') OR NOT planning_valid_date(p->>'endDate') THEN RETURN false; END IF;
    RETURN (p->>'endDate')::date - (p->>'startDate')::date BETWEEN 0 AND 365
      AND (p->>'halfDay' = 'false' OR p->>'startDate' = p->>'endDate')
      AND p->'reservedDays' = 'null'::jsonb AND p->'reservedYearStart' = 'null'::jsonb;
  END IF;
  RETURN false;
EXCEPTION WHEN OTHERS THEN RETURN false;
END;
$$;

CREATE TABLE IF NOT EXISTS planning_records (
  household_id text NOT NULL REFERENCES planning_households(id) ON DELETE CASCADE,
  id text NOT NULL CHECK (id ~ '^[A-Za-z0-9_-]{1,128}$'),
  kind text NOT NULL CHECK (kind IN ('reminder', 'leaveSettings', 'leaveBooking')),
  payload jsonb NOT NULL,
  revision bigint NOT NULL CHECK (revision > 0),
  deleted boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (household_id, id),
  CHECK (planning_valid_payload(kind, id, payload) IS TRUE)
);

CREATE TABLE IF NOT EXISTS planning_commands (
  household_id text NOT NULL REFERENCES planning_households(id) ON DELETE CASCADE,
  id uuid NOT NULL,
  device_id text NOT NULL,
  device_name text NOT NULL,
  record_id text NOT NULL,
  kind text NOT NULL CHECK (kind IN ('put', 'delete')),
  result jsonb NOT NULL,
  client_created_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (household_id, id)
);

CREATE OR REPLACE FUNCTION planning_record_to_json(r planning_records)
RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('id', r.id, 'kind', r.kind, 'payload', r.payload,
    'revision', r.revision, 'deleted', r.deleted);
$$;

CREATE OR REPLACE FUNCTION planning_snapshot(p_household text)
RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object('revision', COALESCE(h.revision, 0),
    'records', COALESCE((SELECT jsonb_agg(planning_record_to_json(r) ORDER BY r.id)
      FROM planning_records r WHERE r.household_id = p_household), '[]'::jsonb),
    'serverTime', statement_timestamp())
  FROM (SELECT 1) seed LEFT JOIN planning_households h ON h.id = p_household;
$$;

CREATE OR REPLACE FUNCTION planning_apply_command(
  p_household text, p_id uuid, p_device_id text, p_device_name text,
  p_kind text, p_record_id text, p_record_kind text, p_base_revision bigint,
  p_payload jsonb, p_created_at timestamptz
) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE current_record planning_records%ROWTYPE; prior_result jsonb; result jsonb;
  household_revision bigint; record_exists boolean;
BEGIN
  IF p_household IS NULL OR char_length(btrim(p_household)) NOT BETWEEN 1 AND 200 OR p_id IS NULL
    OR p_device_id IS NULL OR char_length(btrim(p_device_id)) NOT BETWEEN 1 AND 128
    OR p_device_name IS NULL OR char_length(btrim(p_device_name)) NOT BETWEEN 1 AND 160
    OR p_kind IS NULL OR p_kind NOT IN ('put', 'delete')
    OR p_record_id IS NULL OR p_record_id !~ '^[A-Za-z0-9_-]{1,128}$'
    OR p_record_kind IS NULL OR p_record_kind NOT IN ('reminder','leaveSettings','leaveBooking')
    OR (p_base_revision IS NOT NULL AND p_base_revision <= 0)
    OR (p_kind = 'delete' AND p_base_revision IS NULL)
    OR p_created_at IS NULL OR NOT isfinite(p_created_at)
  THEN RAISE EXCEPTION 'Invalid planning command' USING ERRCODE = '22023'; END IF;

  INSERT INTO planning_households(id) VALUES (p_household) ON CONFLICT DO NOTHING;
  SELECT revision INTO household_revision FROM planning_households WHERE id = p_household FOR UPDATE;
  SELECT c.result INTO prior_result FROM planning_commands c WHERE c.household_id = p_household AND c.id = p_id;
  IF FOUND THEN RETURN prior_result; END IF;

  IF p_kind = 'put' AND planning_valid_payload(p_record_kind, p_record_id, p_payload) IS NOT TRUE
    THEN RAISE EXCEPTION 'Invalid planning details' USING ERRCODE = '22023'; END IF;
  SELECT * INTO current_record FROM planning_records WHERE household_id = p_household AND id = p_record_id;
  record_exists := FOUND;
  IF (record_exists AND (current_record.deleted OR current_record.kind <> p_record_kind
      OR p_base_revision IS NULL OR current_record.revision <> p_base_revision))
    OR (NOT record_exists AND (p_base_revision IS NOT NULL OR p_kind = 'delete')) THEN
    result := jsonb_build_object('status','conflict','revision',household_revision,
      'record', CASE WHEN record_exists THEN planning_record_to_json(current_record) ELSE NULL END);
  ELSE
    household_revision := household_revision + 1;
    INSERT INTO planning_records(household_id, id, kind, payload, revision, deleted)
      VALUES (p_household, p_record_id, p_record_kind,
        CASE WHEN p_kind = 'delete' THEN current_record.payload ELSE p_payload END, 1, false)
      ON CONFLICT (household_id, id) DO UPDATE SET
        payload = CASE WHEN p_kind = 'put' THEN p_payload ELSE planning_records.payload END,
        revision = planning_records.revision + 1, deleted = (p_kind = 'delete'), updated_at = clock_timestamp()
      RETURNING * INTO current_record;
    UPDATE planning_households SET revision = household_revision, updated_at = clock_timestamp() WHERE id = p_household;
    result := jsonb_build_object('status','accepted','revision',household_revision,'record',planning_record_to_json(current_record));
  END IF;
  INSERT INTO planning_commands(household_id,id,device_id,device_name,record_id,kind,result,client_created_at)
    VALUES (p_household,p_id,p_device_id,p_device_name,p_record_id,p_kind,result,p_created_at);
  RETURN result;
END;
$$;

COMMIT;
