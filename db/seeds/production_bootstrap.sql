-- Execute inside an explicitly scoped privileged transaction, after setting cg.owner_email.
-- No pilot data, passwords or prices.
DO $$
DECLARE u uuid; o uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); owner_email text:=nullif(current_setting('cg.owner_email',true),''); n int;
BEGIN
 IF owner_email IS NULL THEN RAISE EXCEPTION 'Set cg.owner_email to the verified real owner email in the same transaction'; END IF;
 IF EXISTS(SELECT 1 FROM public.organizations) OR EXISTS(SELECT 1 FROM public.memberships) OR EXISTS(SELECT 1 FROM public.sales) THEN RAISE EXCEPTION 'Bootstrap requires a clean commercial database'; END IF;
 SELECT count(*) INTO n FROM neon_auth."user" au WHERE lower(au.email)=lower(btrim(current_setting('cg.owner_email'))) AND "emailVerified" AND NOT COALESCE(banned,false);
 IF n<>1 THEN RAISE EXCEPTION 'Exactly one verified, unblocked account is required'; END IF;
 SELECT id INTO u FROM neon_auth."user" au WHERE lower(au.email)=lower(btrim(current_setting('cg.owner_email'))) AND au."emailVerified" AND NOT COALESCE(au.banned,false);
 INSERT INTO public.organizations(id,name,currency) VALUES(o,'Che Gelato!','ARS');
 INSERT INTO public.branches(org_id,id,name,timezone) VALUES(o,b,'Local principal','America/Argentina/Mendoza');
 INSERT INTO public.memberships(org_id,user_id,role,active) VALUES(o,u,'owner',true);
 INSERT INTO public.registers(org_id,branch_id,name) VALUES(o,b,'Caja principal');
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(o,b,u,'production.bootstrap','organization',o,jsonb_build_object('empty_catalog',true));
END $$;
