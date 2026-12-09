-- ============================================================================
-- Ticket 002 — Seeds: default bank parameters + one MVP district placeholder.
--
-- ALL VALUES BELOW ARE PLACEHOLDERS. Exact numbers are banker-tunable via
-- bank_parameters and are playtest tuning items (architecture §3 open
-- question 3). Nothing here is a rate of record; every knob is a row.
--
-- District grid placeholder: we seed ONE district row (MVP Plaza, 64×64 via
-- the size parameter). We deliberately do NOT seed 4,096 grey pixel rows —
-- empty cells are represented by the absence of a pixel row and rendered from
-- districts.base_color (middle grey). Pixels are created lazily by the
-- placement RPC (ticket 004). Seeding empty rows would bloat the DB and add a
-- migration-time cost for zero information.
-- ============================================================================

insert into public.bank_parameters (key, description, value_type, value_integer) values
  ('starter_grant_ink',
   'PLACEHOLDER: ink granted to a new player at signup (principle 12).',
   'integer', 2000),
  ('starter_grant_tokens',
   'PLACEHOLDER: tokens granted to a new player at signup.',
   'integer', 100),
  ('ink_buy_price_tokens',
   'PLACEHOLDER: tokens per 1 ink unit when buying from the bank.',
   'integer', 10),
  ('place_tax_percent',
   'PLACEHOLDER: percent of deployed value taxed when placing ink.',
   'integer', 5),
  ('reclaim_tax_percent',
   'PLACEHOLDER: percent taxed when reclaiming ink. Combined place+reclaim tax must stay below what deployed-ink rent pays over a reasonable horizon (concept principle 4).',
   'integer', 5),
  ('rent_yield_percent',
   'PLACEHOLDER: percent yield on deployed ink value per accrual tick.',
   'integer', 1),
  ('district_size',
   'PLACEHOLDER: default district grid size (world parameter — never a constant in code, architecture §F).',
   'integer', 64),
  ('claim_window_hours',
   'PLACEHOLDER: hours a claim stays pending before resolution/auction (concept §4a).',
   'integer', 48),
  ('auction_reserve_tokens',
   'PLACEHOLDER: default bank-set auction reserve, in tokens (concept §4a).',
   'integer', 100),
  ('auction_extend_minutes',
   'PLACEHOLDER: anti-snipe timer extension per new bid, in minutes (concept §4a).',
   'integer', 10);

insert into public.districts (name, size, zone_type, base_color)
values ('MVP Plaza', 64, 'public', '808080');