-- Isolated synthetic store. Rolls back all rows.
BEGIN;
DO $$ DECLARE u uuid:=gen_random_uuid();o uuid:=gen_random_uuid();b uuid:=gen_random_uuid();r uuid:=gen_random_uuid();BEGIN INSERT INTO neon_auth."user"(id,name,email,"emailVerified") VALUES(u,'Synthetic operations owner',u||'@example.invalid',true);INSERT INTO public.organizations(id,name) VALUES(o,'Operations test');INSERT INTO public.branches(org_id,id,name,timezone) VALUES(o,b,'Test local','America/Argentina/Mendoza');INSERT INTO public.memberships(org_id,user_id,role) VALUES(o,u,'owner');INSERT INTO public.registers(org_id,branch_id,id,name) VALUES(o,b,r,'Test cash');PERFORM set_config('chegelato.actor_id',u::text,true);PERFORM set_config('cg.test_org',o::text,true);PERFORM set_config('cg.test_branch',b::text,true);PERFORM set_config('cg.test_register',r::text,true);END $$;
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE o uuid:=current_setting('cg.test_org')::uuid;b uuid:=current_setting('cg.test_branch')::uuid;reg uuid:=current_setting('cg.test_register')::uuid;sess uuid:=gen_random_uuid();i uuid:=gen_random_uuid();j uuid:=gen_random_uuid();f uuid:=gen_random_uuid();sid uuid;day date;t public.preparation_tickets%ROWTYPE;ln uuid;pr jsonb;scan_key uuid:=gen_random_uuid();sale_key uuid:=gen_random_uuid();p jsonb;lines jsonb;n int:=0;
BEGIN
 day:=(now() AT TIME ZONE 'America/Argentina/Mendoza')::date;
 PERFORM chegelato_private.save_catalog_item(o,b,i,'FL1','Chocolate test','flavor','g',NULL,true);
 PERFORM chegelato_private.save_catalog_item(o,b,j,'FL2','Vainilla test','flavor','g',NULL,true);
 PERFORM chegelato_private.inventory_receive(o,b,i,gen_random_uuid(),'LOT1',day+7,1000,10000,gen_random_uuid());
 PERFORM chegelato_private.inventory_receive(o,b,j,gen_random_uuid(),'LOT2',day+7,1000,20000,gen_random_uuid());
 PERFORM chegelato_private.save_catalog_format(o,b,f,'Cuarto test','fixed_weight',250,3,NULL,60000,true);
 PERFORM chegelato_private.open_cash(o,b,reg,sess,10000);
 lines:=jsonb_build_array(jsonb_build_object('format_id',f,'units',1,'choose_at_counter',true));p:='[{"method":"cash","amount_minor":60000}]'::jsonb;
 sid:=chegelato_private.confirm_sale(o,b,sess,sale_key,lines,p);
 IF chegelato_private.confirm_sale(o,b,sess,sale_key,lines,p)<>sid THEN RAISE EXCEPTION 'checkout replay';END IF;n:=n+1;
 SELECT * INTO STRICT t FROM public.preparation_tickets WHERE sale_id=sid;
 IF (SELECT count(*) FROM public.preparation_tickets WHERE org_id=o AND branch_id=b AND order_number=t.order_number AND business_date=day)<>1 THEN RAISE EXCEPTION 'number lookup';END IF;n:=n+1;
 IF (SELECT count(*) FROM public.preparation_tickets WHERE org_id=o AND branch_id=b AND scan_token=t.scan_token)<>1 THEN RAISE EXCEPTION 'token lookup';END IF;n:=n+1;
 IF (chegelato_private.finance_snapshot(o,b,day,day)->>'pending_cost_orders')::int<>1 THEN RAISE EXCEPTION 'pending cost';END IF;n:=n+1;
 pr:=chegelato_private.request_ticket_print(o,b,t.id,scan_key);
 IF (pr->>'copy_number')::int<>1 OR (chegelato_private.request_ticket_print(o,b,t.id,scan_key)->>'copy_number')::int<>1 THEN RAISE EXCEPTION 'print replay';END IF;n:=n+1;
 SELECT (v->>'line_id')::uuid INTO STRICT ln FROM jsonb_array_elements(t.payload) v WHERE (v->>'choose_at_counter')::boolean;
 PERFORM chegelato_private.assign_ticket_flavors(o,b,t.scan_token,ln,jsonb_build_array(jsonb_build_object('item_id',i,'grams',125),jsonb_build_object('item_id',j,'grams',125)),gen_random_uuid());
 IF (SELECT sum(quantity) FROM public.stock_balances WHERE org_id=o AND branch_id=b)<>1750 THEN RAISE EXCEPTION 'stock';END IF;n:=n+1;
 PERFORM chegelato_private.advance_ticket(o,b,t.scan_token,'preparing',gen_random_uuid());
 PERFORM chegelato_private.advance_ticket(o,b,t.scan_token,'delivered',gen_random_uuid());
 IF (SELECT state FROM public.preparation_tickets WHERE id=t.id)<>'delivered' THEN RAISE EXCEPTION 'delivery';END IF;n:=n+1;
 pr:=chegelato_private.finance_snapshot(o,b,day,day);
 IF (pr->>'known_cogs_minor')::numeric<>3750 OR (pr->>'sales_minor')::numeric<>60000 OR (pr->>'incomplete_cost_orders')::int<>0 THEN RAISE EXCEPTION 'finance';END IF;n:=n+1;
 IF (chegelato_private.close_cash(o,b,sess,70000)->>'difference_minor')::numeric<>0 THEN RAISE EXCEPTION 'cash';END IF;n:=n+1;
 PERFORM set_config('cg.operational_pass',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.operational_pass')::int AS passed;
ROLLBACK;
