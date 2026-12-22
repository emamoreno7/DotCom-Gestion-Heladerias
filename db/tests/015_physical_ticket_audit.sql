-- Isolated synthetic organization; rollback only.
BEGIN;
DO $$ DECLARE u uuid:=gen_random_uuid();o uuid:=gen_random_uuid();b uuid:=gen_random_uuid();r uuid:=gen_random_uuid();BEGIN INSERT INTO neon_auth."user"(id,name,email,"emailVerified") VALUES(u,'Synthetic physical owner',u||'@example.invalid',true);INSERT INTO public.organizations(id,name) VALUES(o,'Physical test');INSERT INTO public.branches(org_id,id,name,timezone) VALUES(o,b,'Test','America/Argentina/Mendoza');INSERT INTO public.memberships(org_id,user_id,role) VALUES(o,u,'owner');INSERT INTO public.registers(org_id,branch_id,id,name) VALUES(o,b,r,'Test cash');PERFORM set_config('chegelato.actor_id',u::text,true);PERFORM set_config('cg.test_org',o::text,true);PERFORM set_config('cg.test_branch',b::text,true);PERFORM set_config('cg.test_register',r::text,true);END $$;
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE o uuid:=current_setting('cg.test_org')::uuid;b uuid:=current_setting('cg.test_branch')::uuid;r uuid:=current_setting('cg.test_register')::uuid;i uuid:=gen_random_uuid();j uuid:=gen_random_uuid();f uuid:=gen_random_uuid();ss uuid:=gen_random_uuid();sale uuid;t public.preparation_tickets%ROWTYPE;d date;audit uuid:=gen_random_uuid();settle uuid:=gen_random_uuid();inputs jsonb;snap jsonb;n int:=0;blocked boolean;
BEGIN
 d:=(now() AT TIME ZONE 'America/Argentina/Mendoza')::date;
 PERFORM chegelato_private.save_catalog_item(o,b,i,'PH-A','Chocolate test','flavor','g',NULL,true);
 PERFORM chegelato_private.save_catalog_item(o,b,j,'PH-B','Vainilla test','flavor','g',NULL,true);
 PERFORM chegelato_private.inventory_receive(o,b,i,gen_random_uuid(),'PH-1',d+7,1000,10000,gen_random_uuid());
 PERFORM chegelato_private.inventory_receive(o,b,j,gen_random_uuid(),'PH-2',d+7,1000,20000,gen_random_uuid());
 PERFORM chegelato_private.save_catalog_format(o,b,f,'Medio test','fixed_weight',500,3,NULL,100000,true);
 PERFORM chegelato_private.open_cash(o,b,r,ss,0);
 sale:=chegelato_private.confirm_sale(o,b,ss,gen_random_uuid(),jsonb_build_array(jsonb_build_object('format_id',f,'units',1,'choose_at_counter',true)),'[{"method":"cash","amount_minor":100000}]'::jsonb);
 SELECT * INTO STRICT t FROM public.preparation_tickets WHERE sale_id=sale;
 blocked:=false;BEGIN PERFORM chegelato_private.physical_reconcile(o,b,gen_random_uuid(),d,'[9999]'::jsonb);EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Unknown or cancelled physical ticket';END;IF NOT blocked THEN RAISE EXCEPTION 'unknown';END IF;n:=n+1;
 PERFORM chegelato_private.physical_reconcile(o,b,audit,d,jsonb_build_array(t.order_number));
 IF chegelato_private.physical_reconcile(o,b,audit,d,jsonb_build_array(t.order_number))<>audit THEN RAISE EXCEPTION 'audit retry';END IF;n:=n+1;
 snap:=chegelato_private.physical_snapshot(o,b,d);
 IF (snap->>'pending_g')::bigint<>500 OR NOT (snap->'tickets'->0->>'checked')::boolean OR (SELECT sum(quantity) FROM public.stock_balances WHERE org_id=o)<>2000 THEN RAISE EXCEPTION 'audit separate from stock';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.cancel_pending_cash_sale(o,b,t.scan_token,'test',gen_random_uuid());EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Ticket already physically audited';END;IF NOT blocked THEN RAISE EXCEPTION 'audit protected';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.settle_physical_stock(o,b,gen_random_uuid(),d,jsonb_build_array(jsonb_build_object('item_id',i,'quantity',499)));EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Physical grams must match sold weight';END;IF NOT blocked THEN RAISE EXCEPTION 'weight check';END IF;n:=n+1;
 inputs:=jsonb_build_array(jsonb_build_object('item_id',i,'quantity',250),jsonb_build_object('item_id',j,'quantity',250));
 PERFORM chegelato_private.settle_physical_stock(o,b,settle,d,inputs);
 IF chegelato_private.settle_physical_stock(o,b,settle,d,inputs)<>settle OR (SELECT sum(quantity) FROM public.stock_balances WHERE org_id=o)<>1500 THEN RAISE EXCEPTION 'stock retry';END IF;n:=n+1;
 IF EXISTS(SELECT 1 FROM public.sale_flavors WHERE sale_id=sale) OR EXISTS(SELECT 1 FROM public.sale_lines WHERE sale_id=sale AND flavors_pending) THEN RAISE EXCEPTION 'no fabricated flavors';END IF;n:=n+1;
 snap:=chegelato_private.finance_snapshot(o,b,d,d);
 IF (snap->>'known_cogs_minor')::numeric<>7500 OR (snap->>'incomplete_cost_orders')::int<>0 OR (snap->>'uncosted_physical_batches')::int<>0 THEN RAISE EXCEPTION 'finance';END IF;n:=n+1;
 IF (chegelato_private.physical_snapshot(o,b,d)->>'pending_g')::bigint<>0 THEN RAISE EXCEPTION 'no pending';END IF;n:=n+1;
 PERFORM set_config('cg.physical_pass',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.physical_pass')::int AS passed;
ROLLBACK;
