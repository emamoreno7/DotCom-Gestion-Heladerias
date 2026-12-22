-- Synthetic fixtures only, execute in disposable development branch.
BEGIN;
DO $$
DECLARE o uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); b2 uuid:=gen_random_uuid(); u uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); i uuid:=gen_random_uuid(); f uuid:=gen_random_uuid(); l1 uuid:=gen_random_uuid(); l2 uuid:=gen_random_uuid(); l3 uuid:=gen_random_uuid(); reg uuid:=gen_random_uuid();
BEGIN
 INSERT INTO neon_auth."user"(id,name,email,"emailVerified") VALUES(u,'Synthetic owner','test-'||u||'@example.invalid',true),(c,'Synthetic cashier','test-'||c||'@example.invalid',true);
 INSERT INTO public.organizations(id,name) VALUES(o,'Synthetic');
 INSERT INTO public.branches(org_id,id,name) VALUES(o,b,'A'),(o,b2,'B');
 INSERT INTO public.memberships(org_id,user_id,role) VALUES(o,u,'owner'),(o,c,'cashier');
 INSERT INTO public.branch_access(org_id,branch_id,user_id) VALUES(o,b,c);
 INSERT INTO public.items(org_id,id,sku,name,kind,base_unit) VALUES(o,i,'TEST','Chocolate','flavor','g');
 INSERT INTO public.sale_formats(org_id,id,name,kind,target_g,max_flavors) VALUES(o,f,'1/4 kg','fixed_weight',250,3);
 INSERT INTO public.branch_prices(org_id,branch_id,format_id,price_minor) VALUES(o,b,f,500000);
 INSERT INTO public.stock_lots(org_id,branch_id,item_id,id,lot_code,expires_on) VALUES(o,b,i,l1,'first',current_date+2),(o,b,i,l2,'second',current_date+5),(o,b,i,l3,'expired',current_date-10);
 INSERT INTO public.registers(org_id,branch_id,id,name) VALUES(o,b,reg,'Test register');
 PERFORM set_config('cg.test',jsonb_build_object('o',o,'b',b,'b2',b2,'u',u,'c',c,'i',i,'f',f,'l1',l1,'l2',l2,'l3',l3,'reg',reg)::text,true);
 PERFORM set_config('chegelato.actor_id',u::text,true);
END $$;
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE t jsonb:=current_setting('cg.test')::jsonb; o uuid:=(t->>'o')::uuid; b uuid:=(t->>'b')::uuid; i uuid:=(t->>'i')::uuid; l1 uuid:=(t->>'l1')::uuid; l2 uuid:=(t->>'l2')::uuid; l3 uuid:=(t->>'l3')::uuid; reg uuid:=(t->>'reg')::uuid; session_id uuid:=gen_random_uuid(); k uuid:=gen_random_uuid(); sale_key uuid:=gen_random_uuid(); sid uuid; lines jsonb; pays jsonb; closing jsonb; n integer:=0;
BEGIN
 PERFORM chegelato_private.receive_stock(o,b,i,l1,100,k);
 PERFORM chegelato_private.receive_stock(o,b,i,l1,100,k);
 IF (SELECT quantity FROM public.stock_balances WHERE org_id=o AND lot_id=l1) IS DISTINCT FROM 100::bigint THEN RAISE EXCEPTION 'receipt replay failed'; END IF; n:=n+1;
 PERFORM chegelato_private.receive_stock(o,b,i,l2,500,gen_random_uuid());
 PERFORM chegelato_private.receive_stock(o,b,i,l3,500,gen_random_uuid());
 PERFORM chegelato_private.open_cash(o,b,reg,session_id,100000);
 IF chegelato_private.open_cash(o,b,reg,session_id,100000)<>session_id THEN RAISE EXCEPTION 'open replay failed'; END IF; n:=n+1;
 BEGIN
  PERFORM chegelato_private.open_cash(o,b,reg,gen_random_uuid(),100000);
  RAISE EXCEPTION 'duplicate register open accepted';
 EXCEPTION WHEN unique_violation THEN n:=n+1; END;
 lines:=jsonb_build_array(jsonb_build_object('format_id',t->>'f','units',1,'flavors',jsonb_build_array(jsonb_build_object('item_id',i,'grams',250))));
 pays:='[{"method":"cash","amount_minor":200000},{"method":"card","amount_minor":300000}]'::jsonb;
 sid:=chegelato_private.confirm_sale(o,b,session_id,sale_key,lines,pays);
 IF (SELECT total_minor FROM public.sales WHERE id=sid) IS DISTINCT FROM 500000::bigint THEN RAISE EXCEPTION 'incorrect server price'; END IF; n:=n+1;
 IF chegelato_private.confirm_sale(o,b,session_id,sale_key,lines,pays)<>sid OR (SELECT count(*) FROM public.sales WHERE org_id=o)<>1 THEN RAISE EXCEPTION 'sale replay failed'; END IF; n:=n+1;
 IF (SELECT quantity FROM public.stock_balances WHERE org_id=o AND lot_id=l1) IS DISTINCT FROM 0::bigint OR (SELECT quantity FROM public.stock_balances WHERE org_id=o AND lot_id=l2) IS DISTINCT FROM 350::bigint OR (SELECT quantity FROM public.stock_balances WHERE org_id=o AND lot_id=l3) IS DISTINCT FROM 500::bigint THEN RAISE EXCEPTION 'FEFO failed'; END IF; n:=n+1;
 IF (SELECT count(*) FROM public.payments WHERE sale_id=sid)<>2 OR (SELECT sum(amount_minor) FROM public.payments WHERE sale_id=sid)<>500000 THEN RAISE EXCEPTION 'split payment failed'; END IF; n:=n+1;
 BEGIN
  PERFORM chegelato_private.confirm_sale(o,b,session_id,sale_key,lines,'[]'::jsonb);
  RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Idempotency conflict' THEN RAISE; END IF; n:=n+1; END;
 BEGIN
  PERFORM chegelato_private.confirm_sale(o,b,session_id,gen_random_uuid(),lines,'[]'::jsonb);
  RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Payments do not match sale' THEN RAISE; END IF; n:=n+1; END;
 IF (SELECT quantity FROM public.stock_balances WHERE org_id=o AND lot_id=l2) IS DISTINCT FROM 350::bigint OR (SELECT count(*) FROM public.sales WHERE org_id=o)<>1 THEN RAISE EXCEPTION 'atomic rollback failed'; END IF; n:=n+1;
 BEGIN
  PERFORM chegelato_private.confirm_sale(o,b,session_id,gen_random_uuid(),jsonb_build_array(jsonb_build_object('format_id',t->>'f','units',2,'flavors',jsonb_build_array(jsonb_build_object('item_id',i,'grams',500)))),'[]'::jsonb);
  RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Insufficient unexpired stock' THEN RAISE; END IF; n:=n+1; END;
 IF (SELECT quantity FROM public.stock_balances WHERE org_id=o AND lot_id=l2) IS DISTINCT FROM 350::bigint THEN RAISE EXCEPTION 'stock rollback failed'; END IF; n:=n+1;
 closing:=chegelato_private.close_cash(o,b,session_id,299000);
 IF closing IS DISTINCT FROM '{"expected_minor":300000,"counted_minor":299000,"difference_minor":-1000}'::jsonb THEN RAISE EXCEPTION 'cash reconciliation failed %',closing; END IF; n:=n+1;
 IF chegelato_private.close_cash(o,b,session_id,299000)<>closing THEN RAISE EXCEPTION 'close replay failed'; END IF; n:=n+1;
 BEGIN
  PERFORM chegelato_private.confirm_sale(o,b,session_id,gen_random_uuid(),lines,pays);
  RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Cash session not open' THEN RAISE; END IF; n:=n+1; END;
 PERFORM set_config('chegelato.actor_id',t->>'c',true);
 BEGIN
  PERFORM chegelato_private.open_cash(o,(t->>'b2')::uuid,reg,gen_random_uuid(),0);
  RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN insufficient_privilege THEN n:=n+1; END;
 BEGIN
  PERFORM chegelato_private.receive_stock(o,b,i,l2,1,gen_random_uuid());
  RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN insufficient_privilege THEN n:=n+1; END;
 IF has_function_privilege(current_user,'chegelato_private.consume_for_sale(uuid,uuid,uuid,bigint,uuid)','EXECUTE') THEN RAISE EXCEPTION 'private helper exposed'; END IF; n:=n+1;
 PERFORM set_config('cg.checks',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.checks')::integer AS passed;
ROLLBACK;
