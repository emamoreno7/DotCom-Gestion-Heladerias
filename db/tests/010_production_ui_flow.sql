-- Pilot owner required; synthetic production flow, rollback only.
BEGIN;
SELECT set_config('chegelato.actor_id',(SELECT user_id::text FROM public.memberships WHERE role='owner' AND active LIMIT 1),true),set_config('cg.test_org',(SELECT id::text FROM public.organizations LIMIT 1),true),set_config('cg.test_branch',(SELECT id::text FROM public.branches LIMIT 1),true);
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE o uuid:=current_setting('cg.test_org')::uuid;b uuid:=current_setting('cg.test_branch')::uuid; i uuid:=gen_random_uuid();f uuid:=gen_random_uuid();r uuid:=gen_random_uuid();batch uuid:=gen_random_uuid();l1 uuid:=gen_random_uuid();l2 uuid:=gen_random_uuid();day date; inputs jsonb; n int:=0;blocked boolean;actor text:=current_setting('chegelato.actor_id');tag text:=left(batch::text,8);
BEGIN
 SELECT (now() AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=o AND id=b;
 PERFORM chegelato_private.save_catalog_item(o,b,i,'TEST-I-'||tag,'Insumo test','ingredient','g',NULL,true);
 PERFORM chegelato_private.save_catalog_item(o,b,f,'TEST-F-'||tag,'Sabor test','flavor','g',NULL,true);
 PERFORM chegelato_private.inventory_receive(o,b,i,l1,'TEST-1-'||tag,day+2,500,10000,gen_random_uuid());
 PERFORM chegelato_private.inventory_receive(o,b,i,l2,'TEST-2-'||tag,day+4,1000,30000,gen_random_uuid());
 inputs:=jsonb_build_array(jsonb_build_object('item_id',i,'quantity',800));
 PERFORM chegelato_private.create_recipe(o,r,f,1000,inputs);
 IF chegelato_private.create_recipe(o,r,f,1000,inputs)<>r THEN RAISE EXCEPTION 'recipe retry';END IF;n:=n+1;
 IF NOT EXISTS(SELECT 1 FROM public.recipes WHERE id=r AND version=1 AND expected_output=1000) THEN RAISE EXCEPTION 'recipe';END IF;n:=n+1;
 PERFORM chegelato_private.produce_batch(o,b,batch,r,'TEST-B-'||tag,1000,900,day+7,inputs);
 IF chegelato_private.produce_batch(o,b,batch,r,'TEST-B-'||tag,1000,900,day+7,inputs)<>batch THEN RAISE EXCEPTION 'batch retry';END IF;n:=n+1;
 IF (SELECT quantity FROM public.stock_balances WHERE lot_id=l1)<>0 OR (SELECT quantity FROM public.stock_balances WHERE lot_id=l2)<>700 THEN RAISE EXCEPTION 'FEFO';END IF;n:=n+1;
 IF NOT EXISTS(SELECT 1 FROM public.batch_costs WHERE batch_id=batch AND ingredient_cost_minor=19000 AND abs(cost_per_kg_minor-19000::numeric*1000/900)<0.000001) THEN RAISE EXCEPTION 'cost';END IF;n:=n+1;
 IF NOT EXISTS(SELECT 1 FROM public.production_batches p JOIN public.stock_balances s ON (s.org_id,s.branch_id,s.item_id,s.lot_id)=(p.org_id,p.branch_id,p.output_item_id,p.output_lot_id) WHERE p.id=batch AND p.state='completed' AND s.quantity=900) THEN RAISE EXCEPTION 'finished stock';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.produce_batch(o,b,gen_random_uuid(),r,'TEST-OVER-'||tag,1000,900,day+7,inputs);EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Insufficient ingredient stock';END;IF NOT blocked THEN RAISE EXCEPTION 'insufficient';END IF;n:=n+1;
 IF (SELECT quantity FROM public.stock_balances WHERE lot_id=l2)<>700 THEN RAISE EXCEPTION 'atomicity';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',gen_random_uuid()::text,true);
 blocked:=false;BEGIN PERFORM chegelato_private.create_recipe(o,gen_random_uuid(),f,1000,inputs);EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'unauthorized';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',actor,true);
 PERFORM set_config('cg.production_pass',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.production_pass')::int AS passed;
ROLLBACK;
