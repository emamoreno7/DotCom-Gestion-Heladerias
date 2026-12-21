-- Synthetic data only. Run in development; rollback.
BEGIN;
DO $$
DECLARE o uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); b2 uuid:=gen_random_uuid(); u uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); p uuid:=gen_random_uuid(); i uuid:=gen_random_uuid(); f uuid:=gen_random_uuid(); l1 uuid:=gen_random_uuid(); l2 uuid:=gen_random_uuid(); l3 uuid:=gen_random_uuid(); reg uuid:=gen_random_uuid();
BEGIN
 INSERT INTO neon_auth."user"(id,name,email,"emailVerified") VALUES(u,'Synthetic owner','test-'||u||'@example.invalid',true),(c,'Synthetic cashier','test-'||c||'@example.invalid',true),(p,'Synthetic counter','test-'||p||'@example.invalid',true);
 INSERT INTO public.organizations(id,name) VALUES(o,'Synthetic');
 INSERT INTO public.branches(org_id,id,name) VALUES(o,b,'A'),(o,b2,'B');
 INSERT INTO public.memberships(org_id,user_id,role) VALUES(o,u,'owner'),(o,c,'cashier'),(o,p,'counter');
 INSERT INTO public.branch_access(org_id,branch_id,user_id) VALUES(o,b,c),(o,b,p);
 INSERT INTO public.items(org_id,id,sku,name,kind,base_unit) VALUES(o,i,'TEST','Chocolate','flavor','g');
 INSERT INTO public.sale_formats(org_id,id,name,kind,target_g,max_flavors) VALUES(o,f,'1/4 kg','fixed_weight',250,3);
 INSERT INTO public.branch_prices(org_id,branch_id,format_id,price_minor) VALUES(o,b,f,500000);
 INSERT INTO public.stock_lots(org_id,branch_id,item_id,id,lot_code,expires_on) VALUES(o,b,i,l1,'first',current_date+2),(o,b,i,l2,'second',current_date+5),(o,b,i,l3,'expired',current_date-10);
 INSERT INTO public.registers(org_id,branch_id,id,name) VALUES(o,b,reg,'Test register');
 PERFORM set_config('cg.test',jsonb_build_object('o',o,'b',b,'b2',b2,'u',u,'c',c,'p',p,'i',i,'f',f,'l1',l1,'l2',l2,'l3',l3,'reg',reg)::text,true);
 PERFORM set_config('chegelato.actor_id',u::text,true);
END $$;
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE t jsonb:=current_setting('cg.test')::jsonb; o uuid:=(t->>'o')::uuid; b uuid:=(t->>'b')::uuid; b2 uuid:=(t->>'b2')::uuid; i uuid:=(t->>'i')::uuid; lot uuid:=(t->>'l2')::uuid; reg uuid:=(t->>'reg')::uuid; sess uuid:=gen_random_uuid(); sk uuid:=gen_random_uuid(); ak uuid:=gen_random_uuid(); ck uuid:=gen_random_uuid(); sid uuid; sid2 uuid; sid3 uuid; sid4 uuid; tk public.preparation_tickets%ROWTYPE; tk2 public.preparation_tickets%ROWTYPE; tk3 public.preparation_tickets%ROWTYPE; tk4 public.preparation_tickets%ROWTYPE; line_id uuid; df jsonb; normal jsonb; pays jsonb; fl jsonb; result jsonb; n integer:=0;
BEGIN
 PERFORM chegelato_private.receive_stock(o,b,i,lot,1000,gen_random_uuid());
 PERFORM chegelato_private.open_cash(o,b,reg,sess,0);
 df:=jsonb_build_array(jsonb_build_object('format_id',t->>'f','units',1,'choose_at_counter',true));
 fl:=jsonb_build_array(jsonb_build_object('item_id',i,'grams',250));
 normal:=jsonb_build_array(jsonb_build_object('format_id',t->>'f','units',1,'flavors',fl));
 pays:='[{"method":"cash","amount_minor":500000}]'::jsonb;
 sid:=chegelato_private.confirm_sale(o,b,sess,sk,df,pays);
 SELECT * INTO STRICT tk FROM public.preparation_tickets WHERE sale_id=sid;
 line_id:=(tk.payload->0->>'line_id')::uuid;
 IF NOT (tk.payload->0->>'choose_at_counter')::boolean OR (SELECT quantity FROM public.stock_balances WHERE org_id=o AND lot_id=lot)<>1000 THEN RAISE EXCEPTION 'Deferred sale consumed stock'; END IF; n:=n+1;
 IF chegelato_private.confirm_sale(o,b,sess,sk,df,pays)<>sid THEN RAISE EXCEPTION 'Deferred replay failed'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.confirm_sale(o,b,sess,gen_random_uuid(),jsonb_build_array(jsonb_build_object('format_id',t->>'f','units',4,'choose_at_counter',true)),'[{"method":"cash","amount_minor":2000000}]'::jsonb); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Insufficient stock for reserved flavors' THEN RAISE; END IF; n:=n+1; END;
 BEGIN
 PERFORM chegelato_private.confirm_sale(o,b,sess,gen_random_uuid(),jsonb_build_array(jsonb_build_object('format_id',t->>'f','units',4,'flavors',jsonb_build_array(jsonb_build_object('item_id',i,'grams',1000)))),'[{"method":"cash","amount_minor":2000000}]'::jsonb); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Insufficient stock for reserved flavors' THEN RAISE; END IF; n:=n+1; END;
 IF (SELECT quantity FROM public.stock_balances WHERE org_id=o AND lot_id=lot)<>1000 OR (SELECT count(*) FROM public.sales WHERE org_id=o)<>1 THEN RAISE EXCEPTION 'Rollback failed'; END IF; n:=n+1;
 PERFORM set_config('chegelato.actor_id',t->>'p',true);
 IF NOT EXISTS(SELECT 1 FROM public.preparation_tickets WHERE id=tk.id) OR EXISTS(SELECT 1 FROM public.sales WHERE id=sid) OR EXISTS(SELECT 1 FROM public.payments WHERE sale_id=sid) THEN RAISE EXCEPTION 'Counter visibility invalid'; END IF; n:=n+1;
 IF NOT EXISTS(SELECT 1 FROM public.items WHERE id=i) OR EXISTS(SELECT 1 FROM public.branches WHERE id=b2) THEN RAISE EXCEPTION 'Counter catalog scope'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.advance_ticket(o,b,tk.scan_token,'preparing',gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Choose flavors before preparation' THEN RAISE; END IF; n:=n+1; END;
 BEGIN
 PERFORM chegelato_private.assign_ticket_flavors(o,b,tk.scan_token,line_id,jsonb_build_array(jsonb_build_object('item_id',i,'grams',200)),gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Flavor grams do not match format' THEN RAISE; END IF; n:=n+1; END;
 result:=chegelato_private.assign_ticket_flavors(o,b,tk.scan_token,line_id,fl,ak);
 IF (result->>'replayed')::boolean THEN RAISE EXCEPTION 'Assign failed'; END IF; n:=n+1;
 IF NOT (chegelato_private.assign_ticket_flavors(o,b,tk.scan_token,line_id,fl,ak)->>'replayed')::boolean THEN RAISE EXCEPTION 'Assign replay failed'; END IF; n:=n+1;
 SELECT * INTO STRICT tk FROM public.preparation_tickets WHERE id=tk.id;
 IF (tk.payload->0->>'choose_at_counter')::boolean OR tk.payload->0->'flavors'->0->>'name'<>'Chocolate' THEN RAISE EXCEPTION 'Payload not updated'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.cancel_pending_cash_sale(o,b,tk.scan_token,'test',gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN insufficient_privilege THEN n:=n+1; END;
 PERFORM chegelato_private.advance_ticket(o,b,tk.scan_token,'preparing',gen_random_uuid());
 PERFORM chegelato_private.advance_ticket(o,b,tk.scan_token,'delivered',gen_random_uuid());
 PERFORM set_config('chegelato.actor_id',t->>'u',true);
 IF (SELECT quantity FROM public.stock_balances WHERE org_id=o AND lot_id=lot)<>750 THEN RAISE EXCEPTION 'Assigned stock incorrect'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.cancel_pending_cash_sale(o,b,tk.scan_token,'test',gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Only pending tickets may be cancelled' THEN RAISE; END IF; n:=n+1; END;
 sid2:=chegelato_private.confirm_sale(o,b,sess,gen_random_uuid(),normal,pays);
 SELECT * INTO STRICT tk2 FROM public.preparation_tickets WHERE sale_id=sid2;
 result:=chegelato_private.cancel_pending_cash_sale(o,b,tk2.scan_token,'Customer cancelled before preparation',ck);
 IF result->>'state'<>'cancelled' OR (SELECT status FROM public.sales WHERE id=sid2)<>'voided' OR (SELECT quantity FROM public.stock_balances WHERE org_id=o AND lot_id=lot)<>750 THEN RAISE EXCEPTION 'Cancel restoration failed'; END IF; n:=n+1;
 IF NOT (chegelato_private.cancel_pending_cash_sale(o,b,tk2.scan_token,'Customer cancelled before preparation',ck)->>'replayed')::boolean OR (SELECT count(*) FROM public.cash_movements WHERE org_id=o AND kind='refund')<>1 THEN RAISE EXCEPTION 'Cancel replay failed'; END IF; n:=n+1;
 BEGIN
 PERFORM chegelato_private.advance_ticket(o,b,tk2.scan_token,'preparing',gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Sale not confirmed' THEN RAISE; END IF; n:=n+1; END;
 sid3:=chegelato_private.confirm_sale(o,b,sess,gen_random_uuid(),df,pays);
 SELECT * INTO STRICT tk3 FROM public.preparation_tickets WHERE sale_id=sid3;
 PERFORM chegelato_private.cancel_pending_cash_sale(o,b,tk3.scan_token,'Unused reservation',gen_random_uuid());
 IF (SELECT quantity FROM public.stock_balances WHERE org_id=o AND lot_id=lot)<>750 THEN RAISE EXCEPTION 'Reservation cancellation changed stock'; END IF; n:=n+1;
 sid4:=chegelato_private.confirm_sale(o,b,sess,gen_random_uuid(),df,'[{"method":"card","amount_minor":500000}]'::jsonb);
 SELECT * INTO STRICT tk4 FROM public.preparation_tickets WHERE sale_id=sid4;
 BEGIN
 PERFORM chegelato_private.cancel_pending_cash_sale(o,b,tk4.scan_token,'Card payment',gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'External payment refund workflow required' THEN RAISE; END IF; n:=n+1; END;
 result:=chegelato_private.daily_ticket_control(o,b,tk.business_date);
 IF (result->>'confirmed_sales')::int<>2 OR (result->>'cancelled_orders')::int<>2 OR (result->>'cancelled_minor')::bigint<>1000000 OR (result->>'delivered')::int<>1 THEN RAISE EXCEPTION 'Daily report mismatch %',result; END IF; n:=n+1;
 result:=chegelato_private.close_cash(o,b,sess,500000);
 IF (result->>'expected_minor')::bigint<>500000 THEN RAISE EXCEPTION 'Cash reconciliation mismatch %',result; END IF; n:=n+1;
 PERFORM set_config('cg.counter_checks',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.counter_checks')::int AS passed;
ROLLBACK;
