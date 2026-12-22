-- Verified pilot owner required. Synthetic purchasing flow, rollback only.
BEGIN;
SELECT set_config('chegelato.actor_id',(SELECT user_id::text FROM public.memberships WHERE role='owner' AND active LIMIT 1),true),set_config('cg.test_org',(SELECT id::text FROM public.organizations LIMIT 1),true),set_config('cg.test_branch',(SELECT id::text FROM public.branches LIMIT 1),true);
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE o uuid:=current_setting('cg.test_org')::uuid;b uuid:=current_setting('cg.test_branch')::uuid;i uuid:=gen_random_uuid();s uuid:=gen_random_uuid();p uuid:=gen_random_uuid();p2 uuid:=gen_random_uuid();r uuid:=gen_random_uuid();l uuid:=gen_random_uuid();l2 uuid:=gen_random_uuid();d date;lines jsonb;rec jsonb;n int:=0;blocked boolean;actor text:=current_setting('chegelato.actor_id');
BEGIN
 SELECT (now() AT TIME ZONE timezone)::date INTO d FROM public.branches WHERE org_id=o AND id=b;
 PERFORM chegelato_private.save_catalog_item(o,b,i,'TEST-'||left(i::text,8),'Insumo compra test','ingredient','g',NULL,true);
 PERFORM chegelato_private.create_supplier(o,s,'Proveedor test',NULL,NULL,NULL,NULL);
 IF chegelato_private.create_supplier(o,s,'Proveedor test',NULL,NULL,NULL,NULL)<>s THEN RAISE EXCEPTION 'supplier replay';END IF;n:=n+1;
 lines:=jsonb_build_array(jsonb_build_object('item_id',i,'quantity',3000,'total_cost_minor',10001));
 PERFORM chegelato_private.open_purchase_order(o,b,p,s,d+1,lines);
 IF chegelato_private.open_purchase_order(o,b,p,s,d+1,lines)<>p THEN RAISE EXCEPTION 'order replay';END IF;n:=n+1;
 rec:=jsonb_build_array(jsonb_build_object('item_id',i,'lot_id',l,'quantity',1000,'supplier_lot_code','TEST-1','expires_on',d+7));
 PERFORM chegelato_private.receive_purchase(o,b,p,r,'TEST-1',rec);
 IF chegelato_private.receive_purchase(o,b,p,r,'TEST-1',rec)<>r THEN RAISE EXCEPTION 'receipt replay';END IF;n:=n+1;
 IF NOT EXISTS(SELECT 1 FROM public.purchase_orders WHERE id=p AND status='partial') OR NOT EXISTS(SELECT 1 FROM public.purchase_order_lines WHERE order_id=p AND received_qty=1000 AND received_cost_minor=3334) OR NOT EXISTS(SELECT 1 FROM public.stock_balances WHERE lot_id=l AND quantity=1000) THEN RAISE EXCEPTION 'partial';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.receive_purchase(o,b,p,gen_random_uuid(),'TEST-over',jsonb_build_array(jsonb_build_object('item_id',i,'lot_id',gen_random_uuid(),'quantity',2001,'supplier_lot_code','OVER','expires_on',d+7)));EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Receipt exceeds order';END;IF NOT blocked THEN RAISE EXCEPTION 'overreceipt';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.receive_purchase(o,b,p,gen_random_uuid(),'TEST-exp',jsonb_build_array(jsonb_build_object('item_id',i,'lot_id',gen_random_uuid(),'quantity',2000,'supplier_lot_code','EXP','expires_on',d-1)));EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Expired purchase lot';END;IF NOT blocked THEN RAISE EXCEPTION 'expiry';END IF;n:=n+1;
 PERFORM chegelato_private.receive_purchase(o,b,p,gen_random_uuid(),'TEST-2',jsonb_build_array(jsonb_build_object('item_id',i,'lot_id',l2,'quantity',2000,'supplier_lot_code','TEST-2','expires_on',d+7)));
 IF NOT EXISTS(SELECT 1 FROM public.purchase_orders WHERE id=p AND status='received') OR NOT EXISTS(SELECT 1 FROM public.purchase_order_lines WHERE order_id=p AND received_qty=3000 AND received_cost_minor=10001) OR (SELECT sum(total_cost_minor) FROM public.lot_costs WHERE lot_id IN(l,l2))<>10001 THEN RAISE EXCEPTION 'full cost';END IF;n:=n+1;
 PERFORM chegelato_private.open_purchase_order(o,b,p2,s,NULL,lines);
 PERFORM chegelato_private.receive_purchase(o,b,p2,gen_random_uuid(),'TEST-PART',jsonb_build_array(jsonb_build_object('item_id',i,'lot_id',gen_random_uuid(),'quantity',1000,'supplier_lot_code','PART','expires_on',d+7)));
 IF chegelato_private.close_purchase_balance(o,b,p2,'Cancelación saldo',gen_random_uuid())<>'closed_partial' THEN RAISE EXCEPTION 'close partial';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',gen_random_uuid()::text,true);
 blocked:=false;BEGIN PERFORM chegelato_private.purchase_summary(o,b);EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'unauthorized';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',actor,true);
 PERFORM set_config('cg.purchase_pass',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.purchase_pass')::int AS passed;
ROLLBACK;
