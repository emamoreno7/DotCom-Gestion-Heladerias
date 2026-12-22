-- Synthetic identities; requires verified pilot owner; rollback only.
BEGIN;
SELECT set_config('chegelato.actor_id',(SELECT user_id::text FROM public.memberships WHERE role='owner' AND active LIMIT 1),true),set_config('cg.test_org',(SELECT id::text FROM public.organizations LIMIT 1),true),set_config('cg.test_branch',(SELECT id::text FROM public.branches LIMIT 1),true),set_config('cg.test_staff',gen_random_uuid()::text,true),set_config('cg.test_unverified',gen_random_uuid()::text,true);
INSERT INTO neon_auth."user"(id,name,email,"emailVerified") VALUES(current_setting('cg.test_staff')::uuid,'Synthetic staff',current_setting('cg.test_staff')||'@example.invalid',true),(current_setting('cg.test_unverified')::uuid,'Synthetic unverified',current_setting('cg.test_unverified')||'@example.invalid',false);
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE o uuid:=current_setting('cg.test_org')::uuid;b uuid:=current_setting('cg.test_branch')::uuid;u uuid:=current_setting('cg.test_staff')::uuid;email text:=u::text||'@example.invalid'; actor text:=current_setting('chegelato.actor_id');n int:=0;blocked boolean;snap jsonb;i uuid:=gen_random_uuid();l uuid:=gen_random_uuid();day date;
BEGIN
 PERFORM chegelato_private.staff_save(o,b,email,'cashier',true);
 IF NOT EXISTS(SELECT 1 FROM public.memberships WHERE user_id=u AND role='cashier' AND active) OR NOT EXISTS(SELECT 1 FROM public.branch_access WHERE user_id=u AND branch_id=b) THEN RAISE EXCEPTION 'staff activation';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.staff_save(o,b,current_setting('cg.test_unverified')||'@example.invalid','cashier',true);EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Staff email unavailable';END;IF NOT blocked THEN RAISE EXCEPTION 'unverified';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.staff_save(o,b,email,'owner',true);EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Invalid staff data';END;IF NOT blocked THEN RAISE EXCEPTION 'owner escalation';END IF;n:=n+1;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(chegelato_private.staff_list(o,b)) v WHERE v->>'id'=u::text) THEN RAISE EXCEPTION 'list';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',u::text,true);
 blocked:=false;BEGIN PERFORM chegelato_private.staff_list(o,b);EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'cashier list';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.staff_save(o,b,email,'manager',true);EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'cashier escalation';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',actor,true);
 day:=(chegelato_private.inventory_snapshot(o,b)->>'date')::date;
 PERFORM chegelato_private.save_catalog_item(o,b,i,'TEST-'||left(i::text,8),'Staff cost test','ingredient','g',NULL,true);
 PERFORM chegelato_private.inventory_receive(o,b,i,l,'TEST-'||left(l::text,8),day+7,1000,10000,gen_random_uuid());
 PERFORM chegelato_private.staff_save(o,b,email,'stock',true);
 PERFORM set_config('chegelato.actor_id',u::text,true);
 snap:=chegelato_private.inventory_snapshot(o,b);
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(snap->'lots') v WHERE v->>'id'=l::text AND v->>'total_cost_minor' IS NULL AND v->>'unit_cost_minor' IS NULL) THEN RAISE EXCEPTION 'stock cost redaction';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.inventory_receive(o,b,i,gen_random_uuid(),'forbidden',day+7,10,10,gen_random_uuid());EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'stock receive denied';END IF;n:=n+1;
 PERFORM chegelato_private.record_waste(o,b,i,l,100,'Test merma',gen_random_uuid());
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(chegelato_private.inventory_snapshot(o,b)->'lots') v WHERE v->>'id'=l::text AND (v->>'quantity')::bigint=900) THEN RAISE EXCEPTION 'stock waste';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',actor,true);
 PERFORM chegelato_private.staff_save(o,b,email,'stock',false);
 IF EXISTS(SELECT 1 FROM public.branch_access WHERE user_id=u) OR EXISTS(SELECT 1 FROM public.memberships WHERE user_id=u AND active) THEN RAISE EXCEPTION 'suspend';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',u::text,true);
 blocked:=false;BEGIN PERFORM chegelato_private.inventory_snapshot(o,b);EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'suspended access';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',actor,true);
 PERFORM set_config('cg.staff_pass',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.staff_pass')::int AS passed;
ROLLBACK;
