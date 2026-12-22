-- Synthetic owner and catalog. Roll back all data.
BEGIN;
DO $$ DECLARE u uuid:=gen_random_uuid(); BEGIN INSERT INTO neon_auth."user"(id,name,email,"emailVerified") VALUES(u,'Synthetic pilot owner','pilot-'||u||'@example.invalid',true); PERFORM set_config('cg.bootstrap_owner',u::text,true); END $$;
DO $$
DECLARE u uuid:=NULLIF(current_setting('cg.bootstrap_owner',true),'')::uuid; o uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); reg uuid:=gen_random_uuid(); i uuid; f uuid; x record; day date;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM neon_auth."user" WHERE id=u AND "emailVerified" AND NOT COALESCE(banned,false)) THEN RAISE EXCEPTION 'Verified owner required'; END IF;
 IF EXISTS(SELECT 1 FROM public.organizations) THEN RAISE EXCEPTION 'Pilot bootstrap requires an empty commercial database'; END IF;
 INSERT INTO public.organizations(id,name,currency) VALUES(o,'Che Gelato! - PILOTO','ARS');
 INSERT INTO public.branches(org_id,id,name,timezone) VALUES(o,b,'Local piloto','America/Argentina/Mendoza');
 INSERT INTO public.memberships(org_id,user_id,role) VALUES(o,u,'owner');
 INSERT INTO public.registers(org_id,branch_id,id,name) VALUES(o,b,reg,'Caja principal');
 PERFORM set_config('chegelato.actor_id',u::text,true);
 day:=(clock_timestamp() AT TIME ZONE 'America/Argentina/Mendoza')::date;
 FOR x IN SELECT * FROM (VALUES ('CHOC','Chocolate'),('DDL','Dulce de leche'),('VAI','Vainilla'),('FRU','Frutilla'),('LIM','Limón'),('CRE','Crema americana')) AS v(sku,name) LOOP
 INSERT INTO public.items(org_id,sku,name,kind,base_unit) VALUES(o,x.sku,x.name,'flavor','g') RETURNING id INTO i;
 PERFORM chegelato_private.receive_costed_lot(o,b,i,gen_random_uuid(),'PILOTO-'||x.sku,day+10,5000,2000000,gen_random_uuid());
 END LOOP;
 FOR x IN SELECT * FROM (VALUES ('Cucurucho simple',100,1,300000),('Cucurucho doble',180,2,450000),('1/4 kg',250,3,600000),('1/2 kg',500,3,1000000),('1 kg',1000,4,1800000)) AS v(name,grams,max_flavors,price) LOOP
 INSERT INTO public.sale_formats(org_id,name,kind,target_g,max_flavors) VALUES(o,x.name,'fixed_weight',x.grams,x.max_flavors) RETURNING id INTO f;
 INSERT INTO public.branch_prices(org_id,branch_id,format_id,price_minor) VALUES(o,b,f,x.price);
 END LOOP;
 INSERT INTO public.items(org_id,sku,name,kind,base_unit) VALUES(o,'AGUA','Agua mineral (piloto)','retail','ea') RETURNING id INTO i;
 PERFORM chegelato_private.receive_costed_lot(o,b,i,gen_random_uuid(),'PILOTO-AGUA',day+30,20,1200000,gen_random_uuid());
 INSERT INTO public.sale_formats(org_id,name,kind,max_flavors,retail_item_id) VALUES(o,'Agua mineral (piloto)','unit',0,i) RETURNING id INTO f;
 INSERT INTO public.branch_prices(org_id,branch_id,format_id,price_minor) VALUES(o,b,f,150000);
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(o,b,u,'pilot.bootstrap','organization',o,jsonb_build_object('synthetic',true));
 PERFORM set_config('cg.pilot_org',o::text,true);
 PERFORM set_config('cg.pilot_branch',b::text,true);
 PERFORM set_config('cg.pilot_register',reg::text,true);
END $$;
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE o uuid:=current_setting('cg.pilot_org')::uuid; b uuid:=current_setting('cg.pilot_branch')::uuid; reg uuid:=current_setting('cg.pilot_register')::uuid; f uuid; water uuid; flavor uuid; sess uuid:=gen_random_uuid(); sid uuid; sk uuid:=gen_random_uuid(); tk public.preparation_tickets%ROWTYPE; line uuid; q jsonb; n int:=0;
BEGIN
 IF (SELECT count(*) FROM public.organizations)<>1 OR (SELECT count(*) FROM public.branches WHERE org_id=o)<>1 OR (SELECT count(*) FROM public.registers WHERE org_id=o)<>1 THEN RAISE EXCEPTION 'Single store setup'; END IF; n:=n+1;
 IF (SELECT count(*) FROM public.sale_formats WHERE org_id=o)<>6 OR (SELECT count(*) FROM public.items WHERE org_id=o AND kind='flavor')<>6 THEN RAISE EXCEPTION 'Catalog'; END IF; n:=n+1;
 SELECT id INTO STRICT f FROM public.sale_formats WHERE org_id=o AND name='1/4 kg';
 SELECT id INTO STRICT water FROM public.sale_formats WHERE org_id=o AND kind='unit';
 SELECT id INTO STRICT flavor FROM public.items WHERE org_id=o AND sku='CHOC';
 PERFORM chegelato_private.open_cash(o,b,reg,sess,100000);
 sid:=chegelato_private.confirm_sale(o,b,sess,sk,jsonb_build_array(jsonb_build_object('format_id',f,'units',1,'choose_at_counter',true),jsonb_build_object('format_id',water,'units',1)),'[{"method":"cash","amount_minor":250000},{"method":"card","amount_minor":500000}]'::jsonb);
 SELECT * INTO STRICT tk FROM public.preparation_tickets WHERE sale_id=sid;
 IF (SELECT total_minor FROM public.sales WHERE id=sid)<>750000 OR jsonb_array_length(tk.payload)<>2 THEN RAISE EXCEPTION 'Checkout total and ticket'; END IF; n:=n+1;
 IF (SELECT sum(quantity) FROM public.stock_balances WHERE org_id=o AND item_id=(SELECT retail_item_id FROM public.sale_formats WHERE id=water))<>19 THEN RAISE EXCEPTION 'Retail unit stock'; END IF; n:=n+1;
 SELECT (v->>'line_id')::uuid INTO STRICT line FROM jsonb_array_elements(tk.payload) v WHERE (v->>'choose_at_counter')::boolean;
 PERFORM chegelato_private.request_ticket_print(o,b,tk.id,gen_random_uuid());
 PERFORM chegelato_private.assign_ticket_flavors(o,b,tk.scan_token,line,jsonb_build_array(jsonb_build_object('item_id',flavor,'grams',250)),gen_random_uuid());
 PERFORM chegelato_private.advance_ticket(o,b,tk.scan_token,'preparing',gen_random_uuid());
 PERFORM chegelato_private.advance_ticket(o,b,tk.scan_token,'delivered',gen_random_uuid());
 IF (SELECT state FROM public.preparation_tickets WHERE id=tk.id)<>'delivered' OR (SELECT sum(quantity) FROM public.stock_balances WHERE org_id=o AND item_id=flavor)<>4750 THEN RAISE EXCEPTION 'Delivery stock'; END IF; n:=n+1;
 q:=chegelato_private.close_cash(o,b,sess,350000);
 IF (q->>'difference_minor')::bigint<>0 THEN RAISE EXCEPTION 'Cash reconciliation'; END IF; n:=n+1;
 PERFORM set_config('cg.pilot_checks',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.pilot_checks')::int AS passed;
ROLLBACK;
