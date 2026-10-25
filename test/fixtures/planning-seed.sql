-- Synthetic test fixtures, not user records or application defaults.
-- Dates and quantities exercise leave-year boundaries and estimated balances.
-- Override the isolated test household with SET cupboard.household_id = 'test-id';
-- Insert-only semantics preserve existing edits and tombstones on reruns.
BEGIN;
DO $$
DECLARE target_household text := COALESCE(NULLIF(current_setting('cupboard.household_id', true), ''), 'az-cupboard');
  seed record;
BEGIN
  INSERT INTO planning_households(id) VALUES(target_household) ON CONFLICT DO NOTHING;
  PERFORM 1 FROM planning_households WHERE id = target_household FOR UPDATE;
  FOR seed IN SELECT * FROM (VALUES
    ('55d2cc68-31bc-4110-8c94-000000000001'::uuid, 'settings-zac', 'leaveSettings',
      '{"person":"zac","employer":"Example employer","annualDays":30,"yearStartMonth":9,"yearStartDay":1,"workdays":[1,2,3,4,5],"bankHolidayRegion":"england-and-wales","bankHolidaysExtra":true,"allowanceOverrides":[{"yearStart":"2026-09-01","days":28,"estimated":true}],"openingBalances":[]}'::jsonb),
    ('55d2cc68-31bc-4110-8c94-000000000002'::uuid, 'settings-adiba', 'leaveSettings',
      '{"person":"adiba","employer":"Example employer","annualDays":26,"yearStartMonth":1,"yearStartDay":1,"workdays":[1,2,3,4,5],"bankHolidayRegion":"england-and-wales","bankHolidaysExtra":true,"allowanceOverrides":[{"yearStart":"2027-01-01","days":29,"estimated":false,"note":"Includes 3 days carried over"}],"openingBalances":[{"asOf":"2026-10-25","days":6,"estimated":false,"bookedDaysIncluded":5}]}'::jsonb),
    ('55d2cc68-31bc-4110-8c94-000000000003'::uuid, 'booking-winter-break', 'leaveBooking',
      '{"title":"Winter break","people":["zac","adiba"],"startDate":"2026-12-07","endDate":"2026-12-11","halfDay":false,"reservedDays":null,"reservedYearStart":null}'::jsonb),
    ('55d2cc68-31bc-4110-8c94-000000000004'::uuid, 'booking-year-end-trip', 'leaveBooking',
      '{"title":"Year-end trip","people":["zac","adiba"],"startDate":"2026-12-29","endDate":"2027-01-15","halfDay":false,"reservedDays":null,"reservedYearStart":null}'::jsonb),
    ('55d2cc68-31bc-4110-8c94-000000000005'::uuid, 'booking-summer-event', 'leaveBooking',
      '{"title":"Summer event","people":["zac","adiba"],"startDate":"2027-06-23","endDate":"2027-06-25","halfDay":false,"reservedDays":null,"reservedYearStart":null}'::jsonb),
    ('55d2cc68-31bc-4110-8c94-000000000006'::uuid, 'booking-reserved-day', 'leaveBooking',
      '{"title":"Reserved day","people":["zac"],"startDate":null,"endDate":null,"halfDay":false,"reservedDays":1,"reservedYearStart":"2026-09-01"}'::jsonb)
  ) AS records(command_id, id, kind, payload) LOOP
    IF NOT EXISTS (SELECT 1 FROM planning_records WHERE household_id = target_household AND id = seed.id) THEN
      PERFORM planning_apply_command(target_household, seed.command_id, 'planning-test-fixture', 'Synthetic test fixture',
        'put', seed.id, seed.kind, NULL, seed.payload, '2026-10-25T00:00:00Z'::timestamptz);
    END IF;
  END LOOP;
END;
$$;
COMMIT;
