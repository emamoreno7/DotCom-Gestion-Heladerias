-- Full ticket regression plus owner-only daily reconciliation. Synthetic fixtures rolled back.
BEGIN;
DO $$
DECLARE o uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); b2 uuid:=gen_random_uuid(); u uuid:=gen_random_uuid(); c uuid:=gen_random_uuid(); p uuid:=gen_random_uuid(); i uuid:=gen_random_uuid(); f uuid:=gen_random_uuid(); l1 uuid:=gen_random_uuid(); l2 uuid:=gen_random_uuid(); l3 uuid:=gen_random_uuid(); reg uuid:=gen_random_uuid();
BEGIN
 INSERT INTO neon_auth."user"(id,name,email,"emailVerified") VALUES(u,'Synthetic owner','test-'||u||'@example.invalid',true),(c,'Synthetic cashier','test-'||c||'@example.invalid',true),(p,'Synthetic counter','test-'||p||'@example.invalid',true);
 INSERT INTO public.organizations(id,name) VALUES(o,'Synthetic');
 INSERT INTO public.branches(org_id,id,name) VALUES(o,b,'A'),(o,b2,'B');
 INSERT INTO public.memberships(org_id,user_id,role) VALUES(o,u,'owner'),(o,c,'cashier'),(o,p,'production');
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
DECLARE t jsonb:=current_setting('cg.test')::jsonb; o uuid:=(t->>'o')::uuid; b uuid:=(t->>'b')::uuid; b2 uuid:=(t->>'b2')::uuid; i uuid:=(t->>'i')::uuid; reg uuid:=(t->>'reg')::uuid;
 session_id uuid:=gen_random_uuid(); sk uuid:=gen_random_uuid(); sid uuid; sid2 uuid; ticket public.preparation_tickets%ROWTYPE; tk2 public.preparation_tickets%ROWTYPE; k uuid:=gen_random_uuid(); dk uuid:=gen_random_uuid(); lines jsonb; pays jsonb; result jsonb; n integer:=0;
BEGIN
 PERFORM chegelato_private.receive_stock(o,b,i,(t->>'l2')::uuid,1000,gen_random_uuid());
 PERFORM chegelato_private.open_cash(o,b,reg,session_id,0);
 lines:=jsonb_build_array(jsonb_build_object('format_id',t->>'f','units',1,'flavors',jsonb_build_array(jsonb_build_object('item_id',i,'grams',250))));
 pays:='[{"method":"cash","amount_minor":500000}]'::jsonb;
 BEGIN
  PERFORM chegelato_private.confirm_sale(o,b,session_id,gen_random_uuid(),lines,'[]'::jsonb); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Payments do not match sale' THEN RAISE; END IF; END;
 IF EXISTS(SELECT 1 FROM public.preparation_tickets WHERE org_id=o) THEN RAISE EXCEPTION 'Unpaid ticket'; END IF; n:=n+1;
 sid:=chegelato_private.confirm_sale(o,b,session_id,sk,lines,pays);
 SELECT * INTO STRICT ticket FROM public.preparation_tickets WHERE sale_id=sid;
 IF ticket.state<>'pending' OR ticket.order_number<>1 OR ticket.payload->0->>'format'<>'1/4 kg' OR ticket.payload->0->'flavors'->0->>'name'<>'Chocolate' THEN RAISE EXCEPTION 'Invalid ticket snapshot'; END IF; n:=n+1;
 PERFORM chegelato_private.confirm_sale(o,b,session_id,sk,lines,pays);
 IF (SELECT count(*) FROM public.preparation_tickets WHERE sale_id=sid)<>1 THEN RAISE EXCEPTION 'Duplicate ticket'; END IF; n:=n+1;
 sid2:=chegelato_private.confirm_sale(o,b,session_id,gen_random_uuid(),lines,pays);
 SELECT * INTO STRICT tk2 FROM public.preparation_tickets WHERE sale_id=sid2;
 IF tk2.order_number<>2 OR tk2.scan_token=ticket.scan_token THEN RAISE EXCEPTION 'Invalid ticket sequence'; END IF; n:=n+1;
 result:=chegelato_private.request_ticket_print(o,b,ticket.id,k);
 IF (result->>'copy_number')::int<>1 OR (result->>'reprint')::boolean THEN RAISE EXCEPTION 'First print invalid'; END IF; n:=n+1;
 IF (chegelato_private.request_ticket_print(o,b,ticket.id,k)->>'copy_number')::int<>1 THEN RAISE EXCEPTION 'Print replay invalid'; END IF; n:=n+1;
 result:=chegelato_private.request_ticket_print(o,b,ticket.id,gen_random_uuid());
 IF (result->>'copy_number')::int<>2 OR NOT (result->>'reprint')::boolean OR (result->>'scan_token')::uuid<>ticket.scan_token THEN RAISE EXCEPTION 'Reprint invalid'; END IF; n:=n+1;
 PERFORM set_config('chegelato.actor_id',t->>'c',true);
 BEGIN
  PERFORM chegelato_private.advance_ticket(o,b,ticket.scan_token,'preparing',gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN insufficient_privilege THEN n:=n+1; END;
 IF EXISTS(SELECT 1 FROM public.preparation_tickets WHERE sale_id=sid) THEN RAISE EXCEPTION 'Other cashier ticket exposed'; END IF; n:=n+1;
 PERFORM set_config('chegelato.actor_id',t->>'p',true);
 IF NOT EXISTS(SELECT 1 FROM public.preparation_tickets WHERE sale_id=sid) OR EXISTS(SELECT 1 FROM public.sales WHERE id=sid) THEN RAISE EXCEPTION 'Counter visibility invalid'; END IF; n:=n+1;
 BEGIN
  PERFORM chegelato_private.advance_ticket(o,b2,ticket.scan_token,'preparing',gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN insufficient_privilege THEN n:=n+1; END;
 BEGIN
  PERFORM chegelato_private.request_ticket_print(o,b,ticket.id,gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN insufficient_privilege THEN n:=n+1; END;
 BEGIN
  PERFORM chegelato_private.advance_ticket(o,b,ticket.scan_token,'delivered',gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Invalid transition' THEN RAISE; END IF; n:=n+1; END;
 result:=chegelato_private.advance_ticket(o,b,ticket.scan_token,'preparing',gen_random_uuid());
 IF result->>'state'<>'preparing' THEN RAISE EXCEPTION 'Preparation failed'; END IF; n:=n+1;
 result:=chegelato_private.advance_ticket(o,b,ticket.scan_token,'delivered',dk);
 IF result->>'state'<>'delivered' THEN RAISE EXCEPTION 'Delivery failed'; END IF; n:=n+1;
 IF NOT (chegelato_private.advance_ticket(o,b,ticket.scan_token,'delivered',dk)->>'replayed')::boolean THEN RAISE EXCEPTION 'Delivery replay failed'; END IF; n:=n+1;
 BEGIN
  PERFORM chegelato_private.advance_ticket(o,b,ticket.scan_token,'delivered',gen_random_uuid()); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Already delivered' THEN RAISE; END IF; n:=n+1; END;
 IF (SELECT count(*) FROM public.preparation_events WHERE ticket_id=ticket.id AND action='delivered')<>1 OR (SELECT count(*) FROM public.preparation_events WHERE ticket_id=ticket.id AND action='print_requested')<>2 THEN RAISE EXCEPTION 'Event ledger invalid'; END IF; n:=n+1;
 IF NOT EXISTS(SELECT 1 FROM public.preparation_tickets WHERE id=ticket.id AND delivered_by=(t->>'p')::uuid AND delivered_at IS NOT NULL) THEN RAISE EXCEPTION 'Delivery audit missing'; END IF; n:=n+1;
 IF has_table_privilege(current_user,'public.preparation_tickets','INSERT,UPDATE,DELETE') OR has_table_privilege(current_user,'public.preparation_events','INSERT,UPDATE,DELETE') THEN RAISE EXCEPTION 'Direct write exposed'; END IF; n:=n+1;
 BEGIN
  PERFORM chegelato_private.daily_ticket_control(o,b,ticket.business_date); RAISE EXCEPTION 'unexpected success';
 EXCEPTION WHEN insufficient_privilege THEN n:=n+1; END;
 PERFORM set_config('chegelato.actor_id',t->>'u',true);
 result:=chegelato_private.daily_ticket_control(o,b,ticket.business_date);
 IF (result->>'confirmed_sales')::int<>2 OR (result->>'issued_tickets')::int<>2 OR (result->>'missing_tickets')::int<>0 OR (result->>'delivered')::int<>1 OR (result->>'pending')::int<>1 OR (result->>'preparing')::int<>0 THEN RAISE EXCEPTION 'Ticket reconciliation failed %',result; END IF; n:=n+1;
 IF (result->>'sold_minor')::bigint<>1000000 OR (result->>'delivered_minor')::bigint<>500000 OR (result->>'undelivered_minor')::bigint<>500000 THEN RAISE EXCEPTION 'Financial reconciliation failed %',result; END IF; n:=n+1;
 IF (result->>'print_requests')::int<>2 OR (result->>'reprint_requests')::int<>1 THEN RAISE EXCEPTION 'Print reconciliation failed %',result; END IF; n:=n+1;
 result:=chegelato_private.daily_ticket_control(o,b,ticket.business_date-1);
 IF (result->>'confirmed_sales')::int<>0 OR (result->>'sold_minor')::bigint<>0 THEN RAISE EXCEPTION 'Date filter failed %',result; END IF; n:=n+1;
 PERFORM set_config('cg.ticket_checks',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.ticket_checks')::int AS passed;
ROLLBACK;
