-- Synthetic fixtures, rolled back.
BEGIN;
DO $$
DECLARE o uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); b2 uuid:=gen_random_uuid(); u uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); p uuid:=gen_random_uuid(); i uuid:=gen_random_uuid(); f uuid:=gen_random_uuid(); l1 uuid:=gen_random_uuid(); l2 uuid:=gen_random_uuid(); l3 uuid:=gen_random_uuid(); reg uuid:=gen_random_uuid(); ing uuid:=gen_random_uuid();
BEGIN
 INSERT INTO neon_auth."user"(id,name,email,"emailVerified") VALUES(u,'Synthetic owner','test-'||u||'@example.invalid',true),(c,'Synthetic cashier','test-'||c||'@example.invalid',true),(p,'Synthetic counter','test-'||p||'@example.invalid',true);
 INSERT INTO public.organizations(id,name) VALUES(o,'Synthetic');
 INSERT INTO public.branches(org_id,id,name) VALUES(o,b,'A'),(o,b2,'B');
 INSERT INTO public.memberships(org_id,user_id,role) VALUES(o,u,'owner'),(o,c,'cashier'),(o,p,'production');
 INSERT INTO public.branch_access(org_id,branch_id,user_id) VALUES(o,b,c),(o,b,p);
 INSERT INTO public.items(org_id,id,sku,name,kind,base_unit) VALUES(o,i,'TEST','Chocolate','flavor','g');
 INSERT INTO public.items(org_id,id,sku,name,kind,base_unit) VALUES(o,ing,'MILK','Leche','ingredient','ml');
 INSERT INTO public.sale_formats(org_id,id,name,kind,target_g,max_flavors) VALUES(o,f,'1/4 kg','fixed_weight',250,3);
 INSERT INTO public.branch_prices(org_id,branch_id,format_id,price_minor) VALUES(o,b,f,500000);
 INSERT INTO public.stock_lots(org_id,branch_id,item_id,id,lot_code,expires_on) VALUES(o,b,i,l1,'first',current_date+2),(o,b,i,l2,'second',current_date+5),(o,b,i,l3,'expired',current_date-10);
 INSERT INTO public.registers(org_id,branch_id,id,name) VALUES(o,b,reg,'Test register');
 PERFORM set_config('cg.test',jsonb_build_object('o',o,'b',b,'b2',b2,'u',u,'c',c,'p',p,'i',i,'ing',ing,'f',f,'l1',l1,'l2',l2,'l3',l3,'reg',reg)::text,true);
 PERFORM set_config('chegelato.actor_id',u::text,true);
END $$;
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE t jsonb:=current_setting('cg.test')::jsonb; o uuid:=(t->>'o')::uuid; b uuid:=(t->>'b')::uuid; b2 uuid:=(t->>'b2')::uuid; i uuid:=(t->>'i')::uuid; ing uuid:=(t->>'ing')::uuid; r uuid:=gen_random_uuid(); r2 uuid:=gen_random_uuid(); batch uuid:=gen_random_uuid(); l1 uuid:=gen_random_uuid(); l2 uuid:=gen_random_uuid(); l3 uuid:=gen_random_uuid(); k uuid:=gen_random_uuid(); wk uuid:=gen_random_uuid(); outlot uuid; sess uuid:=gen_random_uuid(); day date; inputs jsonb; recipe jsonb; summary jsonb; n int:=0;
BEGIN
 SELECT (clock_timestamp() AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=o AND id=b;
 recipe:=jsonb_build_array(jsonb_build_object('item_id',ing,'quantity',1500));
 inputs:=recipe;
 PERFORM chegelato_private.create_recipe(o,r,i,1500,recipe);
 IF chegelato_private.create_recipe(o,r,i,1500,recipe)<>r THEN RAISE EXCEPTION 'recipe replay'; END IF; n:=n+1;
 PERFORM chegelato_private.create_recipe(o,r2,i,1600,recipe);
 IF (SELECT version FROM public.recipes WHERE id=r2)<>2 OR (SELECT expected_output FROM public.recipes WHERE id=r)<>1500 THEN RAISE EXCEPTION 'recipe version'; END IF; n:=n+1;
 PERFORM chegelato_private.receive_costed_lot(o,b,ing,l1,'Milk A',day+2,1000,100000,k);
 PERFORM chegelato_private.receive_costed_lot(o,b,ing,l1,'Milk A',day+2,1000,100000,k);
 IF (SELECT quantity FROM public.stock_balances WHERE lot_id=l1)<>1000 THEN RAISE EXCEPTION 'receipt replay'; END IF; n:=n+1;
 PERFORM chegelato_private.receive_costed_lot(o,b,ing,l2,'Milk B',day+5,1000,200000,gen_random_uuid());
 PERFORM chegelato_private.receive_costed_lot(o,b,ing,l3,'Expired',day-1,5000,100000,gen_random_uuid());
 BEGIN
 PERFORM chegelato_private.receive_stock(o,b,ing,l1,1,gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Costed lot cannot receive uncosted stock' THEN RAISE; END IF; n:=n+1; END;
 PERFORM set_config('chegelato.actor_id',t->>'p',true);
 IF EXISTS(SELECT 1 FROM public.lot_costs WHERE org_id=o) THEN RAISE EXCEPTION 'cost visibility'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.create_recipe(o,gen_random_uuid(),i,1500,recipe); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN insufficient_privilege THEN n:=n+1; END;
 PERFORM chegelato_private.produce_batch(o,b,batch,r,'Batch A',1500,1200,day+10,inputs);
 IF chegelato_private.produce_batch(o,b,batch,r,'Batch A',1500,1200,day+10,inputs)<>batch THEN RAISE EXCEPTION 'batch replay'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.produce_batch(o,b,gen_random_uuid(),r,'Batch B',1500,1200,day+10,inputs); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Insufficient ingredient stock' THEN RAISE; END IF; n:=n+1; END;
 IF EXISTS(SELECT 1 FROM public.batch_costs WHERE org_id=o) THEN RAISE EXCEPTION 'batch cost visibility'; END IF; n:=n+1;
 PERFORM set_config('chegelato.actor_id',t->>'u',true);
 SELECT output_lot_id INTO STRICT outlot FROM public.production_batches WHERE id=batch;
 IF (SELECT quantity FROM public.stock_balances WHERE lot_id=l1)<>0 OR (SELECT quantity FROM public.stock_balances WHERE lot_id=l2)<>500 OR (SELECT quantity FROM public.stock_balances WHERE lot_id=l3)<>5000 THEN RAISE EXCEPTION 'FEFO and rollback'; END IF; n:=n+1;
 IF (SELECT count(*) FROM public.production_batches WHERE org_id=o)<>1 OR (SELECT quantity FROM public.stock_balances WHERE lot_id=outlot)<>1200 THEN RAISE EXCEPTION 'output and replay'; END IF; n:=n+1;
 IF (SELECT ingredient_cost_minor FROM public.batch_costs WHERE batch_id=batch)<>200000 OR round((SELECT cost_per_kg_minor FROM public.batch_costs WHERE batch_id=batch),2)<>166666.67 THEN RAISE EXCEPTION 'actual cost'; END IF; n:=n+1;
 IF (SELECT total_cost_minor FROM public.lot_costs WHERE lot_id=outlot)<>200000 THEN RAISE EXCEPTION 'output valuation'; END IF; n:=n+1;
 PERFORM chegelato_private.open_cash(o,b,(t->>'reg')::uuid,sess,0);
 PERFORM chegelato_private.confirm_sale(o,b,sess,gen_random_uuid(),jsonb_build_array(jsonb_build_object('format_id',t->>'f','units',4,'choose_at_counter',true)),'[{"method":"cash","amount_minor":2000000}]'::jsonb);
 BEGIN
 PERFORM chegelato_private.record_waste(o,b,i,outlot,300,'Spoilage',gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Insufficient stock for reserved flavors' THEN RAISE; END IF; n:=n+1; END;
 PERFORM chegelato_private.record_waste(o,b,i,outlot,100,'Spoilage',wk);
 PERFORM chegelato_private.record_waste(o,b,i,outlot,100,'Spoilage',wk);
 IF (SELECT quantity FROM public.stock_balances WHERE lot_id=outlot)<>1100 OR (SELECT count(*) FROM public.stock_movements WHERE org_id=o AND kind='waste')<>1 THEN RAISE EXCEPTION 'waste replay'; END IF; n:=n+1;
 summary:=chegelato_private.production_summary(o,b,day,day);
 IF (summary->>'batches')::int<>1 OR (summary->>'planned_g')::int<>1500 OR (summary->>'actual_g')::int<>1200 OR (summary->>'ingredient_cost_minor')::numeric<>200000 OR round((summary->>'known_waste_cost_minor')::numeric,2)<>16666.67 THEN RAISE EXCEPTION 'summary %',summary; END IF; n:=n+1;
 PERFORM set_config('chegelato.actor_id',t->>'c',true);
 BEGIN
 PERFORM chegelato_private.record_waste(o,b,i,outlot,1,'bad',gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN insufficient_privilege THEN n:=n+1; END;
 IF EXISTS(SELECT 1 FROM public.lot_costs WHERE org_id=o) THEN RAISE EXCEPTION 'cashier cost leak'; END IF; n:=n+1;
 IF has_table_privilege(current_user,'public.batch_costs','INSERT,UPDATE,DELETE') OR has_table_privilege(current_user,'public.lot_costs','INSERT,UPDATE,DELETE') THEN RAISE EXCEPTION 'cost grants'; END IF; n:=n+1;
 PERFORM set_config('cg.production_checks',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.production_checks')::int AS passed;
ROLLBACK;
