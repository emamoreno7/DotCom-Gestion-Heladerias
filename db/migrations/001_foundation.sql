-- Che Gelato! ByDotCom | foundation 001
-- Original schema; independent of external application code.
-- Target: fresh Supabase PostgreSQL 17 project. NOT applied to production.
BEGIN;
CREATE SCHEMA chegelato_private;
REVOKE ALL ON SCHEMA chegelato_private FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA chegelato_private TO authenticated, service_role;

CREATE TABLE public.organizations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 160),
  currency char(3) NOT NULL DEFAULT 'ARS' CHECK (currency ~ '^[A-Z]{3}$'),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.branches (
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (length(btrim(name)) > 0),
  timezone text NOT NULL DEFAULT 'America/Argentina/Mendoza',
  active boolean NOT NULL DEFAULT true,
  PRIMARY KEY (org_id,id),
  UNIQUE (org_id,name)
);
CREATE TABLE public.memberships (
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  user_id uuid NOT NULL REFERENCES auth.users(id),
  role text NOT NULL CHECK (role IN ('owner','manager','cashier','production','stock')),
  active boolean NOT NULL DEFAULT true,
  PRIMARY KEY (org_id,user_id)
);
CREATE INDEX memberships_user_idx ON public.memberships(user_id,org_id) WHERE active;
CREATE TABLE public.branch_access (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  user_id uuid NOT NULL,
  PRIMARY KEY (org_id,branch_id,user_id),
  FOREIGN KEY (org_id,branch_id) REFERENCES public.branches(org_id,id),
  FOREIGN KEY (org_id,user_id) REFERENCES public.memberships(org_id,user_id)
);
CREATE INDEX branch_access_user_idx ON public.branch_access(user_id,org_id,branch_id);

CREATE TABLE public.items (
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  sku text NOT NULL CHECK (length(btrim(sku)) > 0),
  name text NOT NULL CHECK (length(btrim(name)) > 0),
  kind text NOT NULL CHECK (kind IN ('ingredient','flavor','packaging','retail')),
  base_unit text NOT NULL CHECK (base_unit IN ('g','ml','ea')),
  barcode text,
  active boolean NOT NULL DEFAULT true,
  PRIMARY KEY (org_id,id),
  UNIQUE (org_id,sku),
  UNIQUE (org_id,barcode),
  CHECK (kind <> 'flavor' OR base_unit='g')
);
CREATE TABLE public.sale_formats (
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (length(btrim(name)) > 0),
  kind text NOT NULL CHECK (kind IN ('fixed_weight','variable_weight','unit')),
  target_g integer,
  max_flavors integer NOT NULL DEFAULT 0 CHECK (max_flavors BETWEEN 0 AND 20),
  retail_item_id uuid,
  active boolean NOT NULL DEFAULT true,
  PRIMARY KEY (org_id,id),
  UNIQUE (org_id,name),
  FOREIGN KEY (org_id,retail_item_id) REFERENCES public.items(org_id,id),
  CHECK ((kind='fixed_weight' AND target_g IS NOT NULL AND target_g>0 AND max_flavors>0 AND retail_item_id IS NULL)
     OR (kind='variable_weight' AND target_g IS NULL AND max_flavors>0 AND retail_item_id IS NULL)
     OR (kind='unit' AND target_g IS NULL AND max_flavors=0 AND retail_item_id IS NOT NULL))
);
CREATE TABLE public.branch_prices (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  format_id uuid NOT NULL,
  price_minor bigint NOT NULL CHECK (price_minor>=0),
  PRIMARY KEY (org_id,branch_id,format_id),
  FOREIGN KEY (org_id,branch_id) REFERENCES public.branches(org_id,id),
  FOREIGN KEY (org_id,format_id) REFERENCES public.sale_formats(org_id,id)
);
COMMENT ON COLUMN public.branch_prices.price_minor IS 'Minor currency units; for variable_weight, price per 1000 grams.';
CREATE TABLE public.stock_lots (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  item_id uuid NOT NULL,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  lot_code text NOT NULL CHECK (length(btrim(lot_code)) > 0),
  received_at timestamptz NOT NULL DEFAULT now(),
  expires_on date,
  PRIMARY KEY (org_id,branch_id,item_id,id),
  UNIQUE (org_id,branch_id,item_id,lot_code),
  FOREIGN KEY (org_id,branch_id) REFERENCES public.branches(org_id,id),
  FOREIGN KEY (org_id,item_id) REFERENCES public.items(org_id,id)
);
CREATE INDEX stock_lots_fefo_idx ON public.stock_lots(org_id,branch_id,item_id,expires_on,id);
CREATE TABLE public.stock_balances (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  item_id uuid NOT NULL,
  lot_id uuid NOT NULL,
  quantity bigint NOT NULL DEFAULT 0 CHECK (quantity>=0),
  PRIMARY KEY (org_id,branch_id,item_id,lot_id),
  FOREIGN KEY (org_id,branch_id,item_id,lot_id) REFERENCES public.stock_lots(org_id,branch_id,item_id,id)
);

CREATE TABLE public.registers (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  name text NOT NULL CHECK (length(btrim(name)) > 0),
  active boolean NOT NULL DEFAULT true,
  PRIMARY KEY (org_id,branch_id,id),
  UNIQUE (org_id,branch_id,name),
  FOREIGN KEY (org_id,branch_id) REFERENCES public.branches(org_id,id)
);
CREATE TABLE public.cash_sessions (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  register_id uuid NOT NULL,
  opened_by uuid NOT NULL,
  opened_at timestamptz NOT NULL DEFAULT now(),
  opening_minor bigint NOT NULL CHECK (opening_minor>=0),
  closed_by uuid,
  closed_at timestamptz,
  counted_minor bigint CHECK (counted_minor>=0),
  PRIMARY KEY (org_id,branch_id,id),
  FOREIGN KEY (org_id,branch_id,register_id) REFERENCES public.registers(org_id,branch_id,id),
  FOREIGN KEY (org_id,opened_by) REFERENCES public.memberships(org_id,user_id),
  FOREIGN KEY (org_id,closed_by) REFERENCES public.memberships(org_id,user_id),
  CHECK ((closed_at IS NULL AND closed_by IS NULL AND counted_minor IS NULL)
      OR (closed_at IS NOT NULL AND closed_at>=opened_at AND closed_by IS NOT NULL AND counted_minor IS NOT NULL))
);
CREATE UNIQUE INDEX cash_one_open_idx ON public.cash_sessions(org_id,branch_id,register_id) WHERE closed_at IS NULL;
CREATE TABLE public.sales (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  session_id uuid NOT NULL,
  cashier_id uuid NOT NULL,
  idempotency_key uuid NOT NULL,
  request_hash text NOT NULL CHECK (request_hash ~ '^[0-9a-f]{64}$'),
  currency char(3) NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','confirmed','voided')),
  total_minor bigint NOT NULL CHECK (total_minor>=0),
  occurred_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (org_id,branch_id,id),
  UNIQUE (org_id,idempotency_key),
  FOREIGN KEY (org_id,branch_id,session_id) REFERENCES public.cash_sessions(org_id,branch_id,id),
  FOREIGN KEY (org_id,cashier_id) REFERENCES public.memberships(org_id,user_id)
);
CREATE INDEX sales_branch_time_idx ON public.sales(org_id,branch_id,occurred_at DESC);
CREATE TABLE public.sale_lines (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  sale_id uuid NOT NULL,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  format_id uuid NOT NULL,
  format_name text NOT NULL,
  units integer NOT NULL CHECK (units>0),
  measured_g bigint CHECK (measured_g>0),
  unit_price_minor bigint NOT NULL CHECK (unit_price_minor>=0),
  subtotal_minor bigint NOT NULL CHECK (subtotal_minor>=0),
  discount_minor bigint NOT NULL DEFAULT 0 CHECK (discount_minor>=0 AND discount_minor<=subtotal_minor),
  total_minor bigint GENERATED ALWAYS AS (subtotal_minor-discount_minor) STORED,
  PRIMARY KEY (org_id,branch_id,sale_id,id),
  FOREIGN KEY (org_id,branch_id,sale_id) REFERENCES public.sales(org_id,branch_id,id),
  FOREIGN KEY (org_id,format_id) REFERENCES public.sale_formats(org_id,id)
);
CREATE TABLE public.sale_flavors (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  sale_id uuid NOT NULL,
  line_id uuid NOT NULL,
  flavor_id uuid NOT NULL,
  grams bigint NOT NULL CHECK (grams>0),
  measured boolean NOT NULL DEFAULT false,
  PRIMARY KEY (org_id,branch_id,sale_id,line_id,flavor_id),
  FOREIGN KEY (org_id,branch_id,sale_id,line_id) REFERENCES public.sale_lines(org_id,branch_id,sale_id,id),
  FOREIGN KEY (org_id,flavor_id) REFERENCES public.items(org_id,id)
);
CREATE TABLE public.payments (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  sale_id uuid NOT NULL,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  method text NOT NULL CHECK (method IN ('cash','card','transfer','qr','other')),
  amount_minor bigint NOT NULL CHECK (amount_minor>0),
  external_reference text,
  recorded_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (org_id,branch_id,sale_id,id),
  FOREIGN KEY (org_id,branch_id,sale_id) REFERENCES public.sales(org_id,branch_id,id)
);
CREATE TABLE public.cash_movements (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  session_id uuid NOT NULL,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  actor_id uuid NOT NULL,
  kind text NOT NULL CHECK (kind IN ('sale','refund','deposit','withdrawal','expense')),
  delta_minor bigint NOT NULL CHECK (delta_minor<>0),
  reason text NOT NULL CHECK (length(btrim(reason))>0),
  idempotency_key uuid NOT NULL,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (org_id,branch_id,session_id,id),
  UNIQUE (org_id,idempotency_key),
  FOREIGN KEY (org_id,branch_id,session_id) REFERENCES public.cash_sessions(org_id,branch_id,id),
  FOREIGN KEY (org_id,actor_id) REFERENCES public.memberships(org_id,user_id),
  CHECK ((kind IN ('sale','deposit') AND delta_minor>0) OR (kind IN ('refund','withdrawal','expense') AND delta_minor<0))
);

CREATE TABLE public.recipes (
  org_id uuid NOT NULL,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  output_item_id uuid NOT NULL,
  version integer NOT NULL CHECK (version>0),
  expected_output bigint NOT NULL CHECK (expected_output>0),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (org_id,id),
  UNIQUE (org_id,output_item_id,version),
  FOREIGN KEY (org_id,output_item_id) REFERENCES public.items(org_id,id)
);
CREATE TABLE public.recipe_ingredients (
  org_id uuid NOT NULL,
  recipe_id uuid NOT NULL,
  item_id uuid NOT NULL,
  quantity bigint NOT NULL CHECK (quantity>0),
  PRIMARY KEY (org_id,recipe_id,item_id),
  FOREIGN KEY (org_id,recipe_id) REFERENCES public.recipes(org_id,id),
  FOREIGN KEY (org_id,item_id) REFERENCES public.items(org_id,id)
);
CREATE TABLE public.production_batches (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  recipe_id uuid NOT NULL,
  batch_code text NOT NULL CHECK (length(btrim(batch_code))>0),
  planned_output bigint NOT NULL CHECK (planned_output>0),
  actual_output bigint CHECK (actual_output>0),
  state text NOT NULL DEFAULT 'planned' CHECK (state IN ('planned','completed','cancelled')),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (org_id,branch_id,id),
  UNIQUE (org_id,branch_id,batch_code),
  FOREIGN KEY (org_id,branch_id) REFERENCES public.branches(org_id,id),
  FOREIGN KEY (org_id,recipe_id) REFERENCES public.recipes(org_id,id),
  CHECK (state<>'completed' OR actual_output IS NOT NULL)
);
CREATE TABLE public.stock_movements (
  org_id uuid NOT NULL,
  branch_id uuid NOT NULL,
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  item_id uuid NOT NULL,
  lot_id uuid NOT NULL,
  actor_id uuid NOT NULL,
  kind text NOT NULL CHECK (kind IN ('receipt','sale','return','waste','adjustment','production_input','production_output','transfer_in','transfer_out')),
  delta bigint NOT NULL CHECK (delta<>0),
  sale_id uuid,
  production_id uuid,
  idempotency_key uuid NOT NULL,
  reason text NOT NULL CHECK (length(btrim(reason))>0),
  occurred_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (org_id,branch_id,id),
  UNIQUE (org_id,idempotency_key),
  FOREIGN KEY (org_id,branch_id,item_id,lot_id) REFERENCES public.stock_lots(org_id,branch_id,item_id,id),
  FOREIGN KEY (org_id,actor_id) REFERENCES public.memberships(org_id,user_id),
  FOREIGN KEY (org_id,branch_id,sale_id) REFERENCES public.sales(org_id,branch_id,id),
  FOREIGN KEY (org_id,branch_id,production_id) REFERENCES public.production_batches(org_id,branch_id,id),
  CHECK ((kind IN ('sale','return') AND sale_id IS NOT NULL AND production_id IS NULL)
      OR (kind IN ('production_input','production_output') AND production_id IS NOT NULL AND sale_id IS NULL)
      OR (kind NOT IN ('sale','return','production_input','production_output') AND sale_id IS NULL AND production_id IS NULL)),
  CHECK ((kind IN ('receipt','return','production_output','transfer_in') AND delta>0)
      OR (kind IN ('sale','waste','production_input','transfer_out') AND delta<0)
      OR kind='adjustment')
);
CREATE INDEX stock_movements_lot_time_idx ON public.stock_movements(org_id,branch_id,item_id,lot_id,occurred_at);
CREATE TABLE public.audit_events (
  org_id uuid NOT NULL REFERENCES public.organizations(id),
  id uuid NOT NULL DEFAULT gen_random_uuid(),
  branch_id uuid,
  actor_id uuid NOT NULL,
  action text NOT NULL CHECK (length(btrim(action))>0),
  entity_type text NOT NULL,
  entity_id uuid NOT NULL,
  detail jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(detail)='object'),
  occurred_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (org_id,id),
  FOREIGN KEY (org_id,branch_id) REFERENCES public.branches(org_id,id),
  FOREIGN KEY (org_id,actor_id) REFERENCES public.memberships(org_id,user_id)
);

-- Private authorization helpers avoid recursive membership policies.
CREATE FUNCTION chegelato_private.has_org(p_org uuid, p_roles text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT EXISTS (SELECT 1 FROM public.memberships m
  WHERE m.org_id=p_org AND m.user_id=(SELECT auth.uid()) AND m.active
    AND m.role=ANY(p_roles) AND NOT COALESCE((auth.jwt()->>'is_anonymous')::boolean,false))
$$;
CREATE FUNCTION chegelato_private.has_branch(p_org uuid,p_branch uuid,p_roles text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $$
 SELECT EXISTS (SELECT 1 FROM public.memberships m
  WHERE m.org_id=p_org AND m.user_id=(SELECT auth.uid()) AND m.active
   AND m.role=ANY(p_roles) AND NOT COALESCE((auth.jwt()->>'is_anonymous')::boolean,false)
   AND (m.role='owner' OR EXISTS (SELECT 1 FROM public.branch_access b
      WHERE b.org_id=p_org AND b.branch_id=p_branch AND b.user_id=m.user_id)))
$$;
REVOKE ALL ON FUNCTION chegelato_private.has_org(uuid,text[]) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION chegelato_private.has_branch(uuid,uuid,text[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION chegelato_private.has_org(uuid,text[]),chegelato_private.has_branch(uuid,uuid,text[]) TO authenticated;

-- Foundation deliberately denies client writes. Mutating RPCs are a separate migration.
ALTER TABLE public.organizations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.organizations FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.organizations TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.organizations TO service_role;
CREATE POLICY organizations_read ON public.organizations FOR SELECT TO authenticated USING (chegelato_private.has_org(id,ARRAY['owner','manager','cashier','production','stock']::text[]));

ALTER TABLE public.branches ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.branches FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.branches TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.branches TO service_role;
CREATE POLICY branches_read ON public.branches FOR SELECT TO authenticated USING (chegelato_private.has_branch(org_id,id,ARRAY['owner','manager','cashier','production','stock']::text[]));

ALTER TABLE public.memberships ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.memberships FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.memberships TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.memberships TO service_role;
CREATE POLICY memberships_read ON public.memberships FOR SELECT TO authenticated USING ((chegelato_private.has_org(org_id,ARRAY['owner']::text[]) OR (user_id=(SELECT auth.uid()) AND chegelato_private.has_org(org_id,ARRAY['owner','manager','cashier','production','stock']::text[]))));

ALTER TABLE public.branch_access ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.branch_access FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.branch_access TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.branch_access TO service_role;
CREATE POLICY branch_access_read ON public.branch_access FOR SELECT TO authenticated USING ((chegelato_private.has_org(org_id,ARRAY['owner']::text[]) OR (user_id=(SELECT auth.uid()) AND chegelato_private.has_org(org_id,ARRAY['owner','manager','cashier','production','stock']::text[]))));

ALTER TABLE public.items ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.items FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.items TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.items TO service_role;
CREATE POLICY items_read ON public.items FOR SELECT TO authenticated USING (chegelato_private.has_org(org_id,ARRAY['owner','manager','cashier','production','stock']::text[]));

ALTER TABLE public.sale_formats ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.sale_formats FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.sale_formats TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.sale_formats TO service_role;
CREATE POLICY sale_formats_read ON public.sale_formats FOR SELECT TO authenticated USING (chegelato_private.has_org(org_id,ARRAY['owner','manager','cashier','production','stock']::text[]));

ALTER TABLE public.branch_prices ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.branch_prices FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.branch_prices TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.branch_prices TO service_role;
CREATE POLICY branch_prices_read ON public.branch_prices FOR SELECT TO authenticated USING (chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager','cashier','production','stock']::text[]));

ALTER TABLE public.stock_lots ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.stock_lots FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.stock_lots TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.stock_lots TO service_role;
CREATE POLICY stock_lots_read ON public.stock_lots FOR SELECT TO authenticated USING (chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager','production','stock']::text[]));

ALTER TABLE public.stock_balances ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.stock_balances FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.stock_balances TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.stock_balances TO service_role;
CREATE POLICY stock_balances_read ON public.stock_balances FOR SELECT TO authenticated USING (chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager','production','stock']::text[]));

ALTER TABLE public.registers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.registers FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.registers TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.registers TO service_role;
CREATE POLICY registers_read ON public.registers FOR SELECT TO authenticated USING (chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager','cashier']::text[]));

ALTER TABLE public.cash_sessions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.cash_sessions FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.cash_sessions TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.cash_sessions TO service_role;
CREATE POLICY cash_sessions_read ON public.cash_sessions FOR SELECT TO authenticated USING ((chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']::text[]) OR (chegelato_private.has_branch(org_id,branch_id,ARRAY['cashier']::text[]) AND opened_by=(SELECT auth.uid()))));

ALTER TABLE public.sales ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.sales FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.sales TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.sales TO service_role;
CREATE POLICY sales_read ON public.sales FOR SELECT TO authenticated USING ((chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']::text[]) OR (chegelato_private.has_branch(org_id,branch_id,ARRAY['cashier']::text[]) AND cashier_id=(SELECT auth.uid()))));

ALTER TABLE public.sale_lines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.sale_lines FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.sale_lines TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.sale_lines TO service_role;
CREATE POLICY sale_lines_read ON public.sale_lines FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.sales s WHERE s.org_id=sale_lines.org_id AND s.branch_id=sale_lines.branch_id AND s.id=sale_lines.sale_id));

ALTER TABLE public.sale_flavors ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.sale_flavors FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.sale_flavors TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.sale_flavors TO service_role;
CREATE POLICY sale_flavors_read ON public.sale_flavors FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.sales s WHERE s.org_id=sale_flavors.org_id AND s.branch_id=sale_flavors.branch_id AND s.id=sale_flavors.sale_id));

ALTER TABLE public.payments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.payments FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.payments TO authenticated;
GRANT SELECT,INSERT ON TABLE public.payments TO service_role;
CREATE POLICY payments_read ON public.payments FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM public.sales s WHERE s.org_id=payments.org_id AND s.branch_id=payments.branch_id AND s.id=payments.sale_id));

ALTER TABLE public.cash_movements ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.cash_movements FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.cash_movements TO authenticated;
GRANT SELECT,INSERT ON TABLE public.cash_movements TO service_role;
CREATE POLICY cash_movements_read ON public.cash_movements FOR SELECT TO authenticated USING (chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']::text[]));

ALTER TABLE public.recipes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.recipes FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.recipes TO authenticated;
GRANT SELECT,INSERT ON TABLE public.recipes TO service_role;
CREATE POLICY recipes_read ON public.recipes FOR SELECT TO authenticated USING (chegelato_private.has_org(org_id,ARRAY['owner','manager','production']::text[]));

ALTER TABLE public.recipe_ingredients ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.recipe_ingredients FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.recipe_ingredients TO authenticated;
GRANT SELECT,INSERT ON TABLE public.recipe_ingredients TO service_role;
CREATE POLICY recipe_ingredients_read ON public.recipe_ingredients FOR SELECT TO authenticated USING (chegelato_private.has_org(org_id,ARRAY['owner','manager','production']::text[]));

ALTER TABLE public.production_batches ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.production_batches FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.production_batches TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.production_batches TO service_role;
CREATE POLICY production_batches_read ON public.production_batches FOR SELECT TO authenticated USING (chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager','production']::text[]));

ALTER TABLE public.stock_movements ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.stock_movements FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.stock_movements TO authenticated;
GRANT SELECT,INSERT ON TABLE public.stock_movements TO service_role;
CREATE POLICY stock_movements_read ON public.stock_movements FOR SELECT TO authenticated USING (chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager','production','stock']::text[]));

ALTER TABLE public.audit_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.audit_events FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON TABLE public.audit_events TO authenticated;
GRANT SELECT,INSERT ON TABLE public.audit_events TO service_role;
CREATE POLICY audit_events_read ON public.audit_events FOR SELECT TO authenticated USING (chegelato_private.has_org(org_id,ARRAY['owner']::text[]));

COMMIT;
