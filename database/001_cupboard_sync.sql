BEGIN;

CREATE TABLE IF NOT EXISTS cupboard_households (
  id text PRIMARY KEY,
  revision bigint NOT NULL DEFAULT 0 CHECK (revision >= 0),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE IF NOT EXISTS cupboard_items (
  household_id text NOT NULL REFERENCES cupboard_households(id) ON DELETE CASCADE,
  id text NOT NULL,
  name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 120),
  quantity_milliunits bigint NOT NULL CHECK (quantity_milliunits >= 0),
  low_level_milliunits bigint NOT NULL,
  category text NOT NULL CHECK (char_length(category) BETWEEN 1 AND 80),
  revision bigint NOT NULL CHECK (revision > 0),
  deleted_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (household_id, id)
);

CREATE TABLE IF NOT EXISTS cupboard_commands (
  household_id text NOT NULL REFERENCES cupboard_households(id) ON DELETE CASCADE,
  id text NOT NULL,
  device_id text NOT NULL CHECK (char_length(device_id) BETWEEN 1 AND 200),
  device_name text NOT NULL CHECK (char_length(device_name) BETWEEN 1 AND 200),
  kind text NOT NULL CHECK (
    kind IN (
      'createItem',
      'adjustQuantity',
      'setQuantity',
      'patchItem',
      'deleteItem',
      'restoreItem'
    )
  ),
  item_id text NOT NULL,
  item_name text,
  base_item_revision bigint,
  payload jsonb NOT NULL,
  status text NOT NULL CHECK (status IN ('accepted', 'conflict')),
  household_revision bigint NOT NULL CHECK (household_revision >= 0),
  result jsonb NOT NULL,
  client_created_at timestamptz NOT NULL,
  accepted_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (household_id, id)
);

CREATE INDEX IF NOT EXISTS cupboard_commands_activity_idx
  ON cupboard_commands (household_id, accepted_at DESC, id DESC);

CREATE TABLE IF NOT EXISTS cupboard_meals (
  household_id text NOT NULL REFERENCES cupboard_households(id) ON DELETE CASCADE,
  day_key date NOT NULL,
  meal_kind text NOT NULL CHECK (meal_kind IN ('lunch', 'dinner')),
  title text NOT NULL CHECK (char_length(title) BETWEEN 1 AND 240),
  audience text NOT NULL CHECK (audience IN ('both', 'zac', 'adiba')),
  recipe_url text CHECK (
    recipe_url IS NULL OR (
      char_length(recipe_url) BETWEEN 1 AND 2048
      AND recipe_url ~* '^https?://'
    )
  ),
  revision bigint NOT NULL CHECK (revision > 0),
  deleted_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (household_id, day_key, meal_kind)
);

CREATE TABLE IF NOT EXISTS cupboard_meal_commands (
  household_id text NOT NULL REFERENCES cupboard_households(id) ON DELETE CASCADE,
  id text NOT NULL,
  device_id text NOT NULL CHECK (char_length(device_id) BETWEEN 1 AND 200),
  device_name text NOT NULL CHECK (char_length(device_name) BETWEEN 1 AND 200),
  kind text NOT NULL CHECK (kind IN ('setMeal', 'clearMeal')),
  day_key date NOT NULL,
  meal_kind text NOT NULL CHECK (meal_kind IN ('lunch', 'dinner')),
  base_meal_revision bigint,
  title text,
  audience text,
  recipe_url text CHECK (
    recipe_url IS NULL OR (
      char_length(recipe_url) BETWEEN 1 AND 2048
      AND recipe_url ~* '^https?://'
    )
  ),
  status text NOT NULL CHECK (status IN ('accepted', 'conflict')),
  household_revision bigint NOT NULL CHECK (household_revision >= 0),
  result jsonb NOT NULL,
  client_created_at timestamptz NOT NULL,
  accepted_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (household_id, id)
);

ALTER TABLE cupboard_meals
  ADD COLUMN IF NOT EXISTS recipe_url text CHECK (
    recipe_url IS NULL OR (
      char_length(recipe_url) BETWEEN 1 AND 2048
      AND recipe_url ~* '^https?://'
    )
  );

ALTER TABLE cupboard_meal_commands
  ADD COLUMN IF NOT EXISTS recipe_url text CHECK (
    recipe_url IS NULL OR (
      char_length(recipe_url) BETWEEN 1 AND 2048
      AND recipe_url ~* '^https?://'
    )
  );

CREATE INDEX IF NOT EXISTS cupboard_meal_commands_activity_idx
  ON cupboard_meal_commands (household_id, accepted_at DESC, id DESC);

CREATE OR REPLACE FUNCTION cupboard_item_to_json(p_item cupboard_items)
RETURNS jsonb
LANGUAGE sql
STABLE
AS $$
  SELECT CASE
    WHEN p_item.household_id IS NULL THEN NULL
    ELSE jsonb_build_object(
      'id', p_item.id,
      'name', p_item.name,
      'quantityMilliunits', p_item.quantity_milliunits,
      'lowLevelMilliunits', p_item.low_level_milliunits,
      'category', p_item.category,
      'revision', p_item.revision,
      'deletedAt', p_item.deleted_at,
      'updatedAt', p_item.updated_at
    )
  END
$$;

CREATE OR REPLACE FUNCTION cupboard_meal_to_json(p_meal cupboard_meals)
RETURNS jsonb
LANGUAGE sql
STABLE
AS $$
  SELECT CASE
    WHEN p_meal.household_id IS NULL THEN NULL
    ELSE jsonb_build_object(
      'dayKey', to_char(p_meal.day_key, 'YYYY-MM-DD'),
      'kind', p_meal.meal_kind,
      'title', p_meal.title,
      'audience', p_meal.audience,
      'recipeUrl', p_meal.recipe_url,
      'revision', p_meal.revision,
      'deletedAt', p_meal.deleted_at,
      'updatedAt', p_meal.updated_at
    )
  END
$$;

CREATE OR REPLACE FUNCTION cupboard_apply_command(
  p_household_id text,
  p_command_id text,
  p_device_id text,
  p_device_name text,
  p_kind text,
  p_item_id text,
  p_base_item_revision bigint,
  p_payload jsonb,
  p_client_created_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
AS $$
DECLARE
  v_now timestamptz := clock_timestamp();
  v_household_revision bigint;
  v_existing cupboard_commands%ROWTYPE;
  v_item cupboard_items%ROWTYPE;
  v_item_found boolean := false;
  v_result jsonb;
  v_conflict_reason text;
  v_name text;
  v_category text;
  v_quantity bigint;
  v_low_level bigint;
  v_delta bigint;
  v_patch jsonb;
  v_intervening_count bigint;
  v_has_overlap boolean;
BEGIN
  IF p_household_id IS NULL OR btrim(p_household_id) = '' THEN
    RAISE EXCEPTION 'Household ID is required.' USING ERRCODE = '22023';
  END IF;
  IF p_command_id IS NULL OR char_length(p_command_id) < 8 OR char_length(p_command_id) > 200 THEN
    RAISE EXCEPTION 'Command ID is invalid.' USING ERRCODE = '22023';
  END IF;
  IF p_device_id IS NULL OR char_length(p_device_id) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Device ID is invalid.' USING ERRCODE = '22023';
  END IF;
  IF p_device_name IS NULL OR char_length(p_device_name) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Device name is invalid.' USING ERRCODE = '22023';
  END IF;
  IF p_item_id IS NULL OR btrim(p_item_id) = '' OR char_length(p_item_id) > 200 THEN
    RAISE EXCEPTION 'Item ID is invalid.' USING ERRCODE = '22023';
  END IF;
  IF p_kind NOT IN (
    'createItem',
    'adjustQuantity',
    'setQuantity',
    'patchItem',
    'deleteItem',
    'restoreItem'
  ) THEN
    RAISE EXCEPTION 'Command kind is invalid.' USING ERRCODE = '22023';
  END IF;
  IF p_payload IS NULL OR jsonb_typeof(p_payload) <> 'object' THEN
    RAISE EXCEPTION 'Command payload must be an object.' USING ERRCODE = '22023';
  END IF;

  IF p_kind = 'createItem' THEN
    IF jsonb_typeof(p_payload->'item') <> 'object' THEN
      RAISE EXCEPTION 'Create commands require an item.' USING ERRCODE = '22023';
    END IF;
    IF p_payload->'item'->>'id' IS DISTINCT FROM p_item_id THEN
      RAISE EXCEPTION 'Item ID does not match the command.' USING ERRCODE = '22023';
    END IF;
    IF jsonb_typeof(p_payload->'item'->'name') <> 'string'
      OR jsonb_typeof(p_payload->'item'->'category') <> 'string'
      OR COALESCE(p_payload->'item'->>'quantityMilliunits', '') !~ '^[0-9]+$'
      OR COALESCE(p_payload->'item'->>'lowLevelMilliunits', '') !~ '^-?[0-9]+$' THEN
      RAISE EXCEPTION 'Create item fields are invalid.' USING ERRCODE = '22023';
    END IF;
    v_name := btrim(p_payload->'item'->>'name');
    v_category := btrim(p_payload->'item'->>'category');
    v_quantity := (p_payload->'item'->>'quantityMilliunits')::bigint;
    v_low_level := (p_payload->'item'->>'lowLevelMilliunits')::bigint;
    IF char_length(v_name) NOT BETWEEN 1 AND 120
      OR char_length(v_category) NOT BETWEEN 1 AND 80 THEN
      RAISE EXCEPTION 'Create item text fields are invalid.' USING ERRCODE = '22023';
    END IF;
  ELSIF p_kind = 'adjustQuantity' THEN
    IF COALESCE(p_payload->>'deltaMilliunits', '') !~ '^-?[0-9]+$' THEN
      RAISE EXCEPTION 'Quantity adjustment must be an integer.' USING ERRCODE = '22023';
    END IF;
    v_delta := (p_payload->>'deltaMilliunits')::bigint;
    IF v_delta = 0 THEN
      RAISE EXCEPTION 'Quantity adjustment cannot be zero.' USING ERRCODE = '22023';
    END IF;
  ELSIF p_kind = 'setQuantity' THEN
    IF COALESCE(p_payload->>'quantityMilliunits', '') !~ '^[0-9]+$' THEN
      RAISE EXCEPTION 'Quantity must be a non-negative integer.' USING ERRCODE = '22023';
    END IF;
    v_quantity := (p_payload->>'quantityMilliunits')::bigint;
  ELSIF p_kind = 'patchItem' THEN
    v_patch := p_payload->'patch';
    IF jsonb_typeof(v_patch) <> 'object'
      OR v_patch = '{}'::jsonb
      OR (v_patch - 'name' - 'quantityMilliunits' - 'lowLevelMilliunits' - 'category') <> '{}'::jsonb THEN
      RAISE EXCEPTION 'Item patch is invalid.' USING ERRCODE = '22023';
    END IF;
    IF v_patch ? 'name' AND jsonb_typeof(v_patch->'name') <> 'string' THEN
      RAISE EXCEPTION 'Item name is invalid.' USING ERRCODE = '22023';
    END IF;
    IF v_patch ? 'category' AND jsonb_typeof(v_patch->'category') <> 'string' THEN
      RAISE EXCEPTION 'Item category is invalid.' USING ERRCODE = '22023';
    END IF;
    IF v_patch ? 'quantityMilliunits'
      AND COALESCE(v_patch->>'quantityMilliunits', '') !~ '^[0-9]+$' THEN
      RAISE EXCEPTION 'Item quantity is invalid.' USING ERRCODE = '22023';
    END IF;
    IF v_patch ? 'lowLevelMilliunits'
      AND COALESCE(v_patch->>'lowLevelMilliunits', '') !~ '^-?[0-9]+$' THEN
      RAISE EXCEPTION 'Item low level is invalid.' USING ERRCODE = '22023';
    END IF;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_household_id, 0));

  INSERT INTO cupboard_households (id)
  VALUES (p_household_id)
  ON CONFLICT (id) DO NOTHING;

  SELECT * INTO v_existing
  FROM cupboard_commands
  WHERE household_id = p_household_id AND id = p_command_id;

  IF FOUND THEN
    IF v_existing.device_id IS DISTINCT FROM p_device_id
      OR v_existing.kind IS DISTINCT FROM p_kind
      OR v_existing.item_id IS DISTINCT FROM p_item_id
      OR v_existing.base_item_revision IS DISTINCT FROM p_base_item_revision
      OR v_existing.payload IS DISTINCT FROM p_payload THEN
      RAISE EXCEPTION 'Command ID was reused with different contents.' USING ERRCODE = '22023';
    END IF;

    IF v_existing.status = 'accepted' THEN
      RETURN jsonb_set(v_existing.result, '{status}', '"duplicate"'::jsonb);
    END IF;
    RETURN v_existing.result;
  END IF;

  SELECT revision INTO v_household_revision
  FROM cupboard_households
  WHERE id = p_household_id;

  SELECT * INTO v_item
  FROM cupboard_items
  WHERE household_id = p_household_id AND id = p_item_id
  FOR UPDATE;
  v_item_found := FOUND;

  IF p_kind = 'createItem' AND v_item_found THEN
    v_conflict_reason := 'An item with this ID already exists.';
  ELSIF p_kind <> 'createItem' AND NOT v_item_found THEN
    v_conflict_reason := 'This item no longer exists in the shared cupboard.';
  ELSIF p_kind IN ('adjustQuantity', 'setQuantity', 'patchItem', 'deleteItem')
    AND v_item.deleted_at IS NOT NULL THEN
    v_conflict_reason := 'This item was removed on another iPhone.';
  ELSIF p_kind = 'restoreItem' AND v_item.deleted_at IS NULL THEN
    v_conflict_reason := 'This item is already in the cupboard.';
  END IF;

  IF v_conflict_reason IS NULL
    AND p_kind IN ('setQuantity', 'patchItem')
    AND p_base_item_revision IS DISTINCT FROM v_item.revision THEN
    IF p_base_item_revision IS NULL OR p_base_item_revision >= v_item.revision THEN
      v_conflict_reason := 'This item changed on another iPhone.';
    ELSE
      SELECT
        count(*),
        COALESCE(bool_or(
          CASE
            WHEN p_kind = 'setQuantity' THEN
              c.kind IN ('adjustQuantity', 'setQuantity', 'deleteItem', 'restoreItem')
              OR (c.kind = 'patchItem' AND c.payload->'patch' ? 'quantityMilliunits')
            ELSE
              c.kind IN ('deleteItem', 'restoreItem')
              OR (
                v_patch ? 'quantityMilliunits'
                AND c.kind IN ('adjustQuantity', 'setQuantity')
              )
              OR (
                c.kind = 'patchItem'
                AND (
                  (v_patch ? 'name' AND c.payload->'patch' ? 'name')
                  OR (v_patch ? 'quantityMilliunits' AND c.payload->'patch' ? 'quantityMilliunits')
                  OR (v_patch ? 'lowLevelMilliunits' AND c.payload->'patch' ? 'lowLevelMilliunits')
                  OR (v_patch ? 'category' AND c.payload->'patch' ? 'category')
                )
              )
          END
        ), false)
      INTO v_intervening_count, v_has_overlap
      FROM cupboard_commands c
      WHERE c.household_id = p_household_id
        AND c.item_id = p_item_id
        AND c.status = 'accepted'
        AND (c.result->'item'->>'revision')::bigint > p_base_item_revision;

      IF v_intervening_count IS DISTINCT FROM v_item.revision - p_base_item_revision
        OR v_has_overlap THEN
        v_conflict_reason := 'This item changed on another iPhone.';
      END IF;
    END IF;
  END IF;

  IF v_conflict_reason IS NULL
    AND p_kind IN ('deleteItem', 'restoreItem')
    AND p_base_item_revision IS DISTINCT FROM v_item.revision THEN
    v_conflict_reason := 'This item changed on another iPhone.';
  END IF;

  IF v_conflict_reason IS NOT NULL THEN
    v_result := jsonb_build_object(
      'status', 'conflict',
      'commandId', p_command_id,
      'householdRevision', v_household_revision,
      'item', NULL,
      'conflict', jsonb_build_object(
        'reason', v_conflict_reason,
        'currentItem', CASE WHEN v_item_found THEN cupboard_item_to_json(v_item) ELSE NULL END
      ),
      'acceptedAt', v_now
    );

    INSERT INTO cupboard_commands (
      household_id, id, device_id, device_name, kind, item_id, item_name,
      base_item_revision, payload, status, household_revision, result,
      client_created_at, accepted_at
    ) VALUES (
      p_household_id, p_command_id, p_device_id, p_device_name, p_kind, p_item_id,
      CASE WHEN v_item_found THEN v_item.name ELSE v_name END,
      p_base_item_revision, p_payload, 'conflict', v_household_revision, v_result,
      p_client_created_at, v_now
    );
    RETURN v_result;
  END IF;

  UPDATE cupboard_households
  SET revision = revision + 1, updated_at = v_now
  WHERE id = p_household_id
  RETURNING revision INTO v_household_revision;

  IF p_kind = 'createItem' THEN
    INSERT INTO cupboard_items (
      household_id, id, name, quantity_milliunits, low_level_milliunits,
      category, revision, deleted_at, updated_at
    ) VALUES (
      p_household_id, p_item_id, v_name, v_quantity, v_low_level,
      v_category, 1, NULL, v_now
    )
    RETURNING * INTO v_item;
  ELSIF p_kind = 'adjustQuantity' THEN
    UPDATE cupboard_items
    SET quantity_milliunits = GREATEST(0, quantity_milliunits + v_delta),
        revision = revision + 1,
        updated_at = v_now
    WHERE household_id = p_household_id AND id = p_item_id
    RETURNING * INTO v_item;
  ELSIF p_kind = 'setQuantity' THEN
    UPDATE cupboard_items
    SET quantity_milliunits = v_quantity,
        revision = revision + 1,
        updated_at = v_now
    WHERE household_id = p_household_id AND id = p_item_id
    RETURNING * INTO v_item;
  ELSIF p_kind = 'patchItem' THEN
    v_name := CASE WHEN v_patch ? 'name' THEN btrim(v_patch->>'name') ELSE v_item.name END;
    v_category := CASE WHEN v_patch ? 'category' THEN btrim(v_patch->>'category') ELSE v_item.category END;
    v_quantity := CASE
      WHEN v_patch ? 'quantityMilliunits' THEN (v_patch->>'quantityMilliunits')::bigint
      ELSE v_item.quantity_milliunits
    END;
    v_low_level := CASE
      WHEN v_patch ? 'lowLevelMilliunits' THEN (v_patch->>'lowLevelMilliunits')::bigint
      ELSE v_item.low_level_milliunits
    END;
    IF char_length(v_name) NOT BETWEEN 1 AND 120
      OR char_length(v_category) NOT BETWEEN 1 AND 80 THEN
      RAISE EXCEPTION 'Patched text fields are invalid.' USING ERRCODE = '22023';
    END IF;
    UPDATE cupboard_items
    SET name = v_name,
        quantity_milliunits = v_quantity,
        low_level_milliunits = v_low_level,
        category = v_category,
        revision = revision + 1,
        updated_at = v_now
    WHERE household_id = p_household_id AND id = p_item_id
    RETURNING * INTO v_item;
  ELSIF p_kind = 'deleteItem' THEN
    UPDATE cupboard_items
    SET deleted_at = v_now,
        revision = revision + 1,
        updated_at = v_now
    WHERE household_id = p_household_id AND id = p_item_id
    RETURNING * INTO v_item;
  ELSIF p_kind = 'restoreItem' THEN
    UPDATE cupboard_items
    SET deleted_at = NULL,
        revision = revision + 1,
        updated_at = v_now
    WHERE household_id = p_household_id AND id = p_item_id
    RETURNING * INTO v_item;
  END IF;

  v_result := jsonb_build_object(
    'status', 'accepted',
    'commandId', p_command_id,
    'householdRevision', v_household_revision,
    'item', cupboard_item_to_json(v_item),
    'conflict', NULL,
    'acceptedAt', v_now
  );

  INSERT INTO cupboard_commands (
    household_id, id, device_id, device_name, kind, item_id, item_name,
    base_item_revision, payload, status, household_revision, result,
    client_created_at, accepted_at
  ) VALUES (
    p_household_id, p_command_id, p_device_id, p_device_name, p_kind, p_item_id,
    v_item.name, p_base_item_revision, p_payload, 'accepted',
    v_household_revision, v_result, p_client_created_at, v_now
  );

  RETURN v_result;
END;
$$;

CREATE OR REPLACE FUNCTION cupboard_apply_meal_command(
  p_household_id text,
  p_command_id text,
  p_device_id text,
  p_device_name text,
  p_kind text,
  p_day_key date,
  p_meal_kind text,
  p_base_meal_revision bigint,
  p_title text,
  p_audience text,
  p_recipe_url text,
  p_client_created_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
AS $$
DECLARE
  v_now timestamptz := clock_timestamp();
  v_household_revision bigint;
  v_existing cupboard_meal_commands%ROWTYPE;
  v_meal cupboard_meals%ROWTYPE;
  v_meal_found boolean := false;
  v_result jsonb;
  v_conflict_reason text;
  v_title text := btrim(p_title);
  v_recipe_url text := nullif(btrim(p_recipe_url), '');
BEGIN
  IF p_household_id IS NULL OR btrim(p_household_id) = '' THEN
    RAISE EXCEPTION 'Household ID is required.' USING ERRCODE = '22023';
  END IF;
  IF p_command_id IS NULL OR char_length(p_command_id) NOT BETWEEN 8 AND 200 THEN
    RAISE EXCEPTION 'Command ID is invalid.' USING ERRCODE = '22023';
  END IF;
  IF p_device_id IS NULL OR char_length(p_device_id) NOT BETWEEN 1 AND 200
    OR p_device_name IS NULL OR char_length(p_device_name) NOT BETWEEN 1 AND 200 THEN
    RAISE EXCEPTION 'Device identity is invalid.' USING ERRCODE = '22023';
  END IF;
  IF p_kind NOT IN ('setMeal', 'clearMeal') OR p_meal_kind NOT IN ('lunch', 'dinner') THEN
    RAISE EXCEPTION 'Meal command is invalid.' USING ERRCODE = '22023';
  END IF;
  IF p_day_key IS NULL THEN
    RAISE EXCEPTION 'Meal date is required.' USING ERRCODE = '22023';
  END IF;
  IF p_kind = 'setMeal' AND (
    char_length(v_title) NOT BETWEEN 1 AND 240
    OR p_audience NOT IN ('both', 'zac', 'adiba')
    OR (
      v_recipe_url IS NOT NULL
      AND (char_length(v_recipe_url) > 2048 OR v_recipe_url !~* '^https?://')
    )
  ) THEN
    RAISE EXCEPTION 'Meal details are invalid.' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_household_id, 0));
  INSERT INTO cupboard_households (id) VALUES (p_household_id)
  ON CONFLICT (id) DO NOTHING;

  SELECT * INTO v_existing
  FROM cupboard_meal_commands
  WHERE household_id = p_household_id AND id = p_command_id;
  IF FOUND THEN
    IF v_existing.device_id IS DISTINCT FROM p_device_id
      OR v_existing.kind IS DISTINCT FROM p_kind
      OR v_existing.day_key IS DISTINCT FROM p_day_key
      OR v_existing.meal_kind IS DISTINCT FROM p_meal_kind
      OR v_existing.base_meal_revision IS DISTINCT FROM p_base_meal_revision
      OR v_existing.title IS DISTINCT FROM (CASE WHEN p_kind = 'setMeal' THEN v_title ELSE NULL END)
      OR v_existing.audience IS DISTINCT FROM (CASE WHEN p_kind = 'setMeal' THEN p_audience ELSE NULL END)
      OR v_existing.recipe_url IS DISTINCT FROM (CASE WHEN p_kind = 'setMeal' THEN v_recipe_url ELSE NULL END) THEN
      RAISE EXCEPTION 'Command ID was reused with different contents.' USING ERRCODE = '22023';
    END IF;
    IF v_existing.status = 'accepted' THEN
      RETURN jsonb_set(v_existing.result, '{status}', '"duplicate"'::jsonb);
    END IF;
    RETURN v_existing.result;
  END IF;

  SELECT revision INTO v_household_revision
  FROM cupboard_households WHERE id = p_household_id;
  SELECT * INTO v_meal
  FROM cupboard_meals
  WHERE household_id = p_household_id AND day_key = p_day_key AND meal_kind = p_meal_kind
  FOR UPDATE;
  v_meal_found := FOUND;

  IF p_kind = 'setMeal' AND NOT v_meal_found AND p_base_meal_revision IS NOT NULL THEN
    v_conflict_reason := 'That meal changed on the other iPhone.';
  ELSIF p_kind = 'setMeal' AND v_meal_found
    AND p_base_meal_revision IS DISTINCT FROM v_meal.revision THEN
    v_conflict_reason := 'That meal changed on the other iPhone.';
  ELSIF p_kind = 'clearMeal' AND (
    NOT v_meal_found OR v_meal.deleted_at IS NOT NULL
    OR p_base_meal_revision IS DISTINCT FROM v_meal.revision
  ) THEN
    v_conflict_reason := 'That meal changed on the other iPhone.';
  END IF;

  IF v_conflict_reason IS NOT NULL THEN
    v_result := jsonb_build_object(
      'status', 'conflict', 'commandId', p_command_id,
      'householdRevision', v_household_revision, 'meal', NULL,
      'conflict', jsonb_build_object(
        'reason', v_conflict_reason,
        'currentMeal', CASE WHEN v_meal_found THEN cupboard_meal_to_json(v_meal) ELSE NULL END
      ),
      'acceptedAt', v_now
    );
    INSERT INTO cupboard_meal_commands (
      household_id, id, device_id, device_name, kind, day_key, meal_kind,
      base_meal_revision, title, audience, recipe_url, status, household_revision, result,
      client_created_at, accepted_at
    ) VALUES (
      p_household_id, p_command_id, p_device_id, p_device_name, p_kind, p_day_key,
      p_meal_kind, p_base_meal_revision,
      CASE WHEN p_kind = 'setMeal' THEN v_title ELSE NULL END,
      CASE WHEN p_kind = 'setMeal' THEN p_audience ELSE NULL END,
      CASE WHEN p_kind = 'setMeal' THEN v_recipe_url ELSE NULL END,
      'conflict', v_household_revision, v_result, p_client_created_at, v_now
    );
    RETURN v_result;
  END IF;

  UPDATE cupboard_households
  SET revision = revision + 1, updated_at = v_now
  WHERE id = p_household_id RETURNING revision INTO v_household_revision;

  IF p_kind = 'setMeal' AND NOT v_meal_found THEN
    INSERT INTO cupboard_meals (
      household_id, day_key, meal_kind, title, audience, recipe_url,
      revision, deleted_at, updated_at
    ) VALUES (
      p_household_id, p_day_key, p_meal_kind, v_title, p_audience, v_recipe_url,
      1, NULL, v_now
    ) RETURNING * INTO v_meal;
  ELSIF p_kind = 'setMeal' THEN
    UPDATE cupboard_meals
    SET title = v_title, audience = p_audience, recipe_url = v_recipe_url,
        revision = revision + 1,
        deleted_at = NULL, updated_at = v_now
    WHERE household_id = p_household_id AND day_key = p_day_key AND meal_kind = p_meal_kind
    RETURNING * INTO v_meal;
  ELSE
    UPDATE cupboard_meals
    SET revision = revision + 1, deleted_at = v_now, updated_at = v_now
    WHERE household_id = p_household_id AND day_key = p_day_key AND meal_kind = p_meal_kind
    RETURNING * INTO v_meal;
  END IF;

  v_result := jsonb_build_object(
    'status', 'accepted', 'commandId', p_command_id,
    'householdRevision', v_household_revision, 'meal', cupboard_meal_to_json(v_meal),
    'conflict', NULL, 'acceptedAt', v_now
  );
  INSERT INTO cupboard_meal_commands (
    household_id, id, device_id, device_name, kind, day_key, meal_kind,
    base_meal_revision, title, audience, recipe_url, status, household_revision, result,
    client_created_at, accepted_at
  ) VALUES (
    p_household_id, p_command_id, p_device_id, p_device_name, p_kind, p_day_key,
    p_meal_kind, p_base_meal_revision,
    CASE WHEN p_kind = 'setMeal' THEN v_title ELSE NULL END,
    CASE WHEN p_kind = 'setMeal' THEN p_audience ELSE NULL END,
    CASE WHEN p_kind = 'setMeal' THEN v_recipe_url ELSE NULL END,
    'accepted', v_household_revision, v_result, p_client_created_at, v_now
  );
  RETURN v_result;
END;
$$;

-- Keep the previous API contract working during the database-first rollout.
CREATE OR REPLACE FUNCTION cupboard_apply_meal_command(
  p_household_id text,
  p_command_id text,
  p_device_id text,
  p_device_name text,
  p_kind text,
  p_day_key date,
  p_meal_kind text,
  p_base_meal_revision bigint,
  p_title text,
  p_audience text,
  p_client_created_at timestamptz
)
RETURNS jsonb
LANGUAGE sql
AS $$
  SELECT cupboard_apply_meal_command(
    p_household_id,
    p_command_id,
    p_device_id,
    p_device_name,
    p_kind,
    p_day_key,
    p_meal_kind,
    p_base_meal_revision,
    p_title,
    p_audience,
    NULL,
    p_client_created_at
  )
$$;

COMMIT;
