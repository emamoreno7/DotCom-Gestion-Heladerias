-- Synthetic isolated organization, rollback only.
BEGIN;
DO $$ DECLARE u uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); r uuid:=gen_random_uuid(); BEGIN INSERT INTO neon_auth."user"(id,name,email,"emailVerified") VALUES(u,'Synthetic finance owner',u||'@example.invalid',true); INSERT INTO public.organizations(id,name) VALUES(o,'Finance test'); INSERT INTO public.branches(org_id,id,name) VALUES(o,b,'Test local'); INSERT INTO public.memberships(org_id,user_id,role) VALUES(o,u,'owner'); INSERT INTO public.registers(org_id,branch_id,id,name) VALUES(o,b,r,'Test cash'); PERFORM set_config('chegelato.actor_id',u::text,true); PERFORM set_config('cg.test_org',o::text,true);PERFORM set_config('cg.test_branch',b::text,true);PERFORM set_config('cg.test_register',r::text,true); END $$;
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE o uuid:=current_setting('cg.test_org')::uuid;b uuid:=current_setting('cg.test_branch')::uuid;reg uuid:=current_setting('cg.test_register')::uuid; i uuid:=gen_random_uuid();f uuid:=gen_random_uuid();sess uuid:=gen_random_uuid(); sid uuid;k uuid:=gen_random_uuid(); day date; snap jsonb; n int:=0;blocked boolean;actor text:=current_setting('chegelato.actor_id');
BEGIN
 day:=(now() AT TIME ZONE 'America/Argentina/Mendoza')::date;
 PERFORM chegelato_private.save_catalog_item(o,b,i,'FIN-TEST','Agua test','retail','ea',NULL,true);
 PERFORM chegelato_private.inventory_receive(o,b,i,gen_random_uuid(),'FIN-LOT',day+10,10,10000,gen_random_uuid());
 PERFORM chegelato_private.save_catalog_format(o,b,f,'Agua test','unit',NULL,0,i,3000,true);
 PERFORM chegelato_private.open_cash(o,b,reg,sess,10000);
 sid:=chegelato_private.confirm_sale(o,b,sess,gen_random_uuid(),jsonb_build_array(jsonb_build_object('format_id',f,'units',2)),'[{"method":"cash","amount_minor":4000},{"method":"card","amount_minor":2000}]'::jsonb);
 PERFORM chegelato_private.record_finance_operation(o,b,k,'expense','cash',500,'services','Test cash expense',sess);
 PERFORM chegelato_private.record_finance_operation(o,b,k,'expense','cash',500,'services','Test cash expense',sess);
 PERFORM chegelato_private.record_finance_operation(o,b,gen_random_uuid(),'expense','transfer',200,'electricity','Test external expense',NULL);
 PERFORM chegelato_private.record_finance_operation(o,b,gen_random_uuid(),'deposit','cash',1000,'cash_transfer','Test deposit',sess);
 PERFORM chegelato_private.record_finance_operation(o,b,gen_random_uuid(),'withdrawal','cash',2000,'cash_transfer','Test withdrawal',sess);
 snap:=chegelato_private.finance_snapshot(o,b,day,day);
 IF (snap->>'sales_minor')::bigint<>6000 OR (snap->>'orders')::int<>1 THEN RAISE EXCEPTION 'sales';END IF;n:=n+1;
 IF (SELECT sum((v->>'amount_minor')::bigint) FROM jsonb_array_elements(snap->'payments') v)<>6000 THEN RAISE EXCEPTION 'payment total';END IF;n:=n+1;
 IF (snap->>'known_cogs_minor')::numeric<>2000 OR (snap->>'incomplete_cost_orders')::int<>0 THEN RAISE EXCEPTION 'costs';END IF;n:=n+1;
 IF (snap->>'expense_minor')::bigint<>700 OR jsonb_array_length(snap->'operations')<>4 THEN RAISE EXCEPTION 'expense or idempotency';END IF;n:=n+1;
 IF (snap->'sessions'->0->>'expected_minor')::bigint<>12500 THEN RAISE EXCEPTION 'cash balance';END IF;n:=n+1;
 IF (snap->'cash'->>'net_movement_minor')::bigint<>2500 THEN RAISE EXCEPTION 'cash movement';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.record_finance_operation(o,b,gen_random_uuid(),'withdrawal','cash',12501,'cash_transfer','Overdraw',sess);EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Insufficient cash balance';END;IF NOT blocked THEN RAISE EXCEPTION 'overdraw';END IF;n:=n+1;
 IF (snap->'previous'->>'sales_minor')::bigint<>0 OR jsonb_array_length(snap->'daily')<>1 THEN RAISE EXCEPTION 'period';END IF;n:=n+1;
 PERFORM chegelato_private.close_cash(o,b,sess,12500);
 IF NOT EXISTS(SELECT 1 FROM public.cash_sessions WHERE id=sess AND difference_minor=0) THEN RAISE EXCEPTION 'reconciliation';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.record_finance_operation(o,b,gen_random_uuid(),'expense','cash',1,'other','Closed',sess);EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Cash session not open';END;IF NOT blocked THEN RAISE EXCEPTION 'closed session';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',gen_random_uuid()::text,true);
 blocked:=false;BEGIN PERFORM chegelato_private.finance_snapshot(o,b,day,day);EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'permission';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',actor,true);
 PERFORM set_config('cg.finance_pass',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.finance_pass')::int AS passed;
ROLLBACK;
