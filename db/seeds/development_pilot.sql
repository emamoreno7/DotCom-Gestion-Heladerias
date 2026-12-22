-- DEVELOPMENT ONLY. Creates synthetic stock, prices and one store.
-- Never apply to production or a nonempty business database.
-- In the same transaction set cg.bootstrap_owner to the VERIFIED existing Neon Auth user UUID.
-- The operator must supply the UUID; no default account or password.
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
