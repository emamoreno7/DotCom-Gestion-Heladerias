-- Synthetic data only. Rolled back.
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
DECLARE t jsonb:=current_setting('cg.test')::jsonb; o uuid:=(t->>'o')::uuid; b uuid:=(t->>'b')::uuid; b2 uuid:=(t->>'b2')::uuid; ing uuid:=(t->>'ing')::uuid; i uuid:=(t->>'i')::uuid; sup uuid:=gen_random_uuid(); po uuid:=gen_random_uuid(); po2 uuid:=gen_random_uuid(); po3 uuid:=gen_random_uuid(); r1 uuid:=gen_random_uuid(); r2 uuid:=gen_random_uuid(); r3 uuid:=gen_random_uuid(); lot1 uuid:=gen_random_uuid(); lot2 uuid:=gen_random_uuid(); lot3 uuid:=gen_random_uuid(); lot4 uuid:=gen_random_uuid(); badlot uuid:=gen_random_uuid(); key uuid:=gen_random_uuid(); recipe uuid:=gen_random_uuid(); batch uuid:=gen_random_uuid(); day date; lines jsonb; part jsonb; summary jsonb; n int:=0;
BEGIN
 SELECT (clock_timestamp() AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=o AND id=b;
 PERFORM chegelato_private.create_supplier(o,sup,'Synthetic dairy','TEST-TAX',NULL,NULL,NULL);
 IF chegelato_private.create_supplier(o,sup,'Synthetic dairy','TEST-TAX',NULL,NULL,NULL)<>sup OR (SELECT count(*) FROM public.suppliers WHERE org_id=o)<>1 THEN RAISE EXCEPTION 'Supplier replay'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.create_supplier(o,gen_random_uuid(),'Duplicate','TEST-TAX',NULL,NULL,NULL); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN unique_violation THEN n:=n+1; END;
 lines:=jsonb_build_array(jsonb_build_object('item_id',ing,'quantity',3000,'total_cost_minor',100001));
 PERFORM chegelato_private.open_purchase_order(o,b,po,sup,day+1,lines);
 IF chegelato_private.open_purchase_order(o,b,po,sup,day+1,lines)<>po OR (SELECT order_number FROM public.purchase_orders WHERE id=po)<>1 THEN RAISE EXCEPTION 'Order replay'; END IF; n:=n+1;
 IF EXISTS(SELECT 1 FROM public.purchase_receipts WHERE org_id=o) THEN RAISE EXCEPTION 'Order creates receipt'; END IF; n:=n+1;
 part:=jsonb_build_array(jsonb_build_object('item_id',ing,'lot_id',lot1,'quantity',1000,'supplier_lot_code','A','expires_on',day+3));
 PERFORM chegelato_private.receive_purchase(o,b,po,r1,'REMIT-A',part);
 IF chegelato_private.receive_purchase(o,b,po,r1,'REMIT-A',part)<>r1 OR (SELECT quantity FROM public.stock_balances WHERE lot_id=lot1)<>1000 THEN RAISE EXCEPTION 'Receipt replay'; END IF; n:=n+1;
 IF (SELECT status FROM public.purchase_orders WHERE id=po)<>'partial' OR (SELECT received_qty FROM public.purchase_order_lines WHERE order_id=po)<>1000 OR (SELECT total_cost_minor FROM public.lot_costs WHERE lot_id=lot1)<>33334 THEN RAISE EXCEPTION 'Partial cost'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.receive_purchase(o,b,po,gen_random_uuid(),'REMIT-A',part); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN unique_violation THEN n:=n+1; END;
 BEGIN
 PERFORM chegelato_private.receive_purchase(o,b,po,gen_random_uuid(),'BAD',jsonb_build_array(jsonb_build_object('item_id',ing,'lot_id',badlot,'quantity',1000,'supplier_lot_code','B','expires_on',day+3),jsonb_build_object('item_id',ing,'lot_id',gen_random_uuid(),'quantity',2000,'supplier_lot_code','C','expires_on',day+4))); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Receipt exceeds order' THEN RAISE; END IF; n:=n+1; END;
 IF EXISTS(SELECT 1 FROM public.stock_lots WHERE id=badlot) OR (SELECT received_qty FROM public.purchase_order_lines WHERE order_id=po)<>1000 OR (SELECT count(*) FROM public.purchase_receipts WHERE order_id=po)<>1 THEN RAISE EXCEPTION 'Atomic receipt rollback'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.receive_purchase(o,b,po,gen_random_uuid(),'EXPIRED',jsonb_build_array(jsonb_build_object('item_id',ing,'lot_id',gen_random_uuid(),'quantity',1,'supplier_lot_code','EXP','expires_on',day-1))); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Expired purchase lot' THEN RAISE; END IF; n:=n+1; END;
 BEGIN
 PERFORM chegelato_private.receive_purchase(o,b,po,gen_random_uuid(),'NO-EXP',jsonb_build_array(jsonb_build_object('item_id',ing,'lot_id',gen_random_uuid(),'quantity',1,'supplier_lot_code','N'))); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Food lot expiry required' THEN RAISE; END IF; n:=n+1; END;
 BEGIN
 PERFORM chegelato_private.receive_purchase(o,b2,po,gen_random_uuid(),'WRONG-BRANCH',part); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Order not receivable' THEN RAISE; END IF; n:=n+1; END;
 PERFORM chegelato_private.receive_purchase(o,b,po,r2,'REMIT-B',jsonb_build_array(jsonb_build_object('item_id',ing,'lot_id',lot2,'quantity',1000,'supplier_lot_code','B','expires_on',day+4),jsonb_build_object('item_id',ing,'lot_id',lot3,'quantity',1000,'supplier_lot_code','C','expires_on',day+5)));
 IF (SELECT status FROM public.purchase_orders WHERE id=po)<>'received' OR (SELECT received_cost_minor FROM public.purchase_order_lines WHERE order_id=po)<>100001 OR (SELECT sum(cost_minor) FROM public.purchase_receipt_lines WHERE order_id=po)<>100001 THEN RAISE EXCEPTION 'Completed cost reconciliation'; END IF; n:=n+1;
 IF (SELECT total_cost_minor FROM public.lot_costs WHERE lot_id=lot2)<>33333 OR (SELECT total_cost_minor FROM public.lot_costs WHERE lot_id=lot3)<>33334 THEN RAISE EXCEPTION 'Rounding'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.receive_purchase(o,b,po,gen_random_uuid(),'EXTRA',part); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Order not receivable' THEN RAISE; END IF; n:=n+1; END;
 PERFORM chegelato_private.open_purchase_order(o,b,po2,sup,day+1,lines);
 PERFORM chegelato_private.receive_purchase(o,b,po2,r3,'REMIT-C',jsonb_build_array(jsonb_build_object('item_id',ing,'lot_id',lot4,'quantity',1000,'supplier_lot_code','D','expires_on',day+6)));
 IF chegelato_private.close_purchase_balance(o,b,po2,'Supplier cannot deliver remainder',key)<>'closed_partial' OR chegelato_private.close_purchase_balance(o,b,po2,'Supplier cannot deliver remainder',key)<>'closed_partial' THEN RAISE EXCEPTION 'Close partial'; END IF; n:=n+1;
 IF (SELECT quantity FROM public.stock_balances WHERE lot_id=lot4)<>1000 THEN RAISE EXCEPTION 'Closure erased received stock'; END IF; n:=n+1;
 PERFORM chegelato_private.open_purchase_order(o,b,po3,sup,day+1,lines);
 IF chegelato_private.close_purchase_balance(o,b,po3,'Not needed',gen_random_uuid())<>'cancelled' THEN RAISE EXCEPTION 'Cancel open'; END IF; n:=n+1;
 summary:=chegelato_private.purchase_summary(o,b);
 IF (summary->>'received_orders')::int<>1 OR (summary->>'closed_partial_orders')::int<>1 OR (summary->>'cancelled_orders')::int<>1 OR (summary->>'received_cost_minor')::bigint<>133335 OR (summary->>'outstanding_order_cost_minor')::bigint<>0 THEN RAISE EXCEPTION 'Summary %',summary; END IF; n:=n+1;
 PERFORM chegelato_private.create_recipe(o,recipe,i,1000,jsonb_build_array(jsonb_build_object('item_id',ing,'quantity',1000)));
 PERFORM chegelato_private.produce_batch(o,b,batch,recipe,'Purchase cost test',1000,1000,day+8,jsonb_build_array(jsonb_build_object('item_id',ing,'quantity',1000)));
 IF (SELECT ingredient_cost_minor FROM public.batch_costs WHERE batch_id=batch)<>33334 OR (SELECT quantity FROM public.stock_balances WHERE lot_id=lot1)<>0 THEN RAISE EXCEPTION 'Procurement-production integration'; END IF; n:=n+1;
 PERFORM set_config('chegelato.actor_id',t->>'c',true);
 IF EXISTS(SELECT 1 FROM public.suppliers WHERE org_id=o) OR EXISTS(SELECT 1 FROM public.purchase_order_lines WHERE org_id=o) OR EXISTS(SELECT 1 FROM public.purchase_receipt_lines WHERE org_id=o) THEN RAISE EXCEPTION 'Purchase data leak'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.open_purchase_order(o,b,gen_random_uuid(),sup,day,lines); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN insufficient_privilege THEN n:=n+1; END;
 IF has_table_privilege(current_user,'public.purchase_order_lines','INSERT,UPDATE,DELETE') OR has_table_privilege(current_user,'public.purchase_receipts','INSERT,UPDATE,DELETE') THEN RAISE EXCEPTION 'Direct grants'; END IF; n:=n+1;
 PERFORM set_config('cg.procurement_checks',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.procurement_checks')::int AS passed;
ROLLBACK;
