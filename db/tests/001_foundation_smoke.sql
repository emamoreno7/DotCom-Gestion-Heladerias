-- Run ONLY against a disposable Supabase test project after 001_foundation.sql.
-- All fixtures and changes are rolled back. Expected: all assertions pass.
BEGIN;
DO $$
DECLARE
  names text[] := ARRAY['organizations','branches','memberships','branch_access','items','sale_formats','branch_prices','stock_lots','stock_balances','registers','cash_sessions','sales','sale_lines','sale_flavors','payments','cash_movements','recipes','recipe_ingredients','production_batches','stock_movements','audit_events'];
  t text; a uuid := gen_random_uuid(); b uuid := gen_random_uuid();
  br uuid := gen_random_uuid(); br2 uuid := gen_random_uuid();
  i uuid := gen_random_uuid(); lot uuid := gen_random_uuid(); u uuid := gen_random_uuid();
BEGIN
  FOREACH t IN ARRAY names LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
        WHERE n.nspname='public' AND c.relname=t AND c.relrowsecurity) THEN
      RAISE EXCEPTION 'RLS missing: %',t;
    END IF;
    IF NOT has_table_privilege('authenticated','public.'||t,'SELECT')
      OR has_table_privilege('authenticated','public.'||t,'INSERT,UPDATE,DELETE,TRUNCATE')
      OR has_table_privilege('anon','public.'||t,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') THEN
      RAISE EXCEPTION 'Unexpected API grants: %',t;
    END IF;
  END LOOP;
  FOREACH t IN ARRAY ARRAY['stock_movements','cash_movements','audit_events'] LOOP
    IF has_table_privilege('service_role','public.'||t,'UPDATE,DELETE,TRUNCATE') THEN
      RAISE EXCEPTION 'Ledger mutable through service_role: %',t;
    END IF;
  END LOOP;
  INSERT INTO auth.users(id,email) VALUES(u,'chegelato-test-'||u||'@example.invalid');
  INSERT INTO public.organizations(id,name) VALUES(a,'Test A'),(b,'Test B');
  INSERT INTO public.memberships(org_id,user_id,role) VALUES(a,u,'owner');
  INSERT INTO public.branches(org_id,id,name) VALUES(a,br,'A'),(b,br2,'B');
  INSERT INTO public.items(org_id,id,sku,name,kind,base_unit) VALUES(a,i,'DULCE','Dulce','flavor','g');
  INSERT INTO public.stock_lots(org_id,branch_id,item_id,id,lot_code) VALUES(a,br,i,lot,'L1');
  INSERT INTO public.stock_balances(org_id,branch_id,item_id,lot_id,quantity) VALUES(a,br,i,lot,1000);
  BEGIN
    INSERT INTO public.stock_lots(org_id,branch_id,item_id,lot_code) VALUES(b,br2,i,'bad');
    RAISE EXCEPTION 'Cross-tenant FK unexpectedly accepted';
  EXCEPTION WHEN foreign_key_violation THEN NULL; END;
  BEGIN
    UPDATE public.stock_balances SET quantity=-1 WHERE org_id=a AND branch_id=br AND item_id=i AND lot_id=lot;
    RAISE EXCEPTION 'Negative inventory unexpectedly accepted';
  EXCEPTION WHEN check_violation THEN NULL; END;
  BEGIN
    INSERT INTO public.items(org_id,sku,name,kind,base_unit) VALUES(a,'BAD','Invalid flavor','flavor','ea');
    RAISE EXCEPTION 'Invalid flavor unit unexpectedly accepted';
  EXCEPTION WHEN check_violation THEN NULL; END;
  PERFORM set_config('chegelato.test_org_a',a::text,true);
  PERFORM set_config('chegelato.test_org_b',b::text,true);
  PERFORM set_config('request.jwt.claim.sub',u::text,true);
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','is_anonymous',false)::text,true);
END
$$;
SET LOCAL ROLE authenticated;
DO $$
BEGIN
  IF (SELECT count(*) FROM public.organizations WHERE id=current_setting('chegelato.test_org_a')::uuid) <> 1 THEN
    RAISE EXCEPTION 'Owner cannot read own organization';
  END IF;
  IF EXISTS (SELECT 1 FROM public.organizations WHERE id=current_setting('chegelato.test_org_b')::uuid) THEN
    RAISE EXCEPTION 'Cross-tenant read unexpectedly accepted';
  END IF;
  IF EXISTS (SELECT 1 FROM public.branches WHERE org_id=current_setting('chegelato.test_org_b')::uuid) THEN
    RAISE EXCEPTION 'Cross-tenant branch read unexpectedly accepted';
  END IF;
END
$$;
RESET ROLE;
ROLLBACK;
