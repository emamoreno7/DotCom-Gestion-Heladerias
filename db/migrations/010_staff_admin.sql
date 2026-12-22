-- Owner-only employee management; verified email; stock cost redaction.
BEGIN;
CREATE OR REPLACE FUNCTION chegelato_private.lock_branch(p_org uuid,p_branch uuid,p_roles text[]) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT chegelato_private.has_branch(p_org,p_branch,p_roles) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.branches WHERE org_id=p_org AND id=p_branch AND active FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Inactive or missing branch'; END IF;
 IF NOT chegelato_private.has_branch(p_org,p_branch,p_roles) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501'; END IF;
END $$;
CREATE FUNCTION chegelato_private.staff_list(p_org uuid,p_branch uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE result jsonb;
BEGIN
 IF NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner']) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501'; END IF;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.role='owner' DESC,q.name,q.email),'[]'::jsonb) INTO result FROM (
 SELECT m.user_id AS id,u.name,u.email,m.role,m.active,u."emailVerified" AS verified,COALESCE(u.banned,false) AS banned
 FROM public.memberships m JOIN neon_auth."user" u ON u.id=m.user_id WHERE m.org_id=p_org) q;
 RETURN result;
END $$;
CREATE FUNCTION chegelato_private.staff_save(p_org uuid,p_branch uuid,p_email text,p_role text,p_active boolean) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE uid uuid; prior public.memberships%ROWTYPE; a uuid:=chegelato_private.actor_id(); n int;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner']);
 IF p_email IS NULL OR length(btrim(p_email)) NOT BETWEEN 3 AND 254 OR p_role IS NULL OR p_role NOT IN ('manager','cashier','counter','production','stock') OR p_active IS NULL THEN RAISE EXCEPTION 'Invalid staff data'; END IF;
 SELECT count(*) INTO n FROM neon_auth."user" WHERE lower(email)=lower(btrim(p_email));
 IF n<>1 THEN RAISE EXCEPTION 'Staff email unavailable'; END IF;
 SELECT id INTO uid FROM neon_auth."user" WHERE lower(email)=lower(btrim(p_email)) AND (NOT p_active OR ("emailVerified" AND NOT COALESCE(banned,false)));
 IF uid IS NULL THEN RAISE EXCEPTION 'Staff email unavailable'; END IF;
 SELECT * INTO prior FROM public.memberships WHERE org_id=p_org AND user_id=uid FOR UPDATE;
 IF uid=a OR prior.role='owner' THEN RAISE EXCEPTION 'Owner protected'; END IF;
 IF NOT FOUND AND NOT p_active THEN RAISE EXCEPTION 'Staff member not found'; END IF;
 IF EXISTS(SELECT 1 FROM public.memberships WHERE user_id=uid AND org_id<>p_org AND active) THEN RAISE EXCEPTION 'Staff assigned elsewhere'; END IF;
 INSERT INTO public.memberships(org_id,user_id,role,active) VALUES(p_org,uid,p_role,p_active) ON CONFLICT(org_id,user_id) DO UPDATE SET role=EXCLUDED.role,active=EXCLUDED.active;
 IF p_active THEN INSERT INTO public.branch_access(org_id,branch_id,user_id) VALUES(p_org,p_branch,uid) ON CONFLICT DO NOTHING; ELSE DELETE FROM public.branch_access WHERE org_id=p_org AND user_id=uid; END IF;
 IF (prior.role,prior.active) IS DISTINCT FROM (p_role,p_active) THEN INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'staff.save','membership',uid,jsonb_build_object('before_role',prior.role,'before_active',prior.active,'role',p_role,'active',p_active)); END IF;
 RETURN uid;
END $$;
REVOKE ALL ON FUNCTION chegelato_private.staff_list(uuid,uuid),chegelato_private.staff_save(uuid,uuid,text,text,boolean) FROM PUBLIC,chegelato_reader;
GRANT EXECUTE ON FUNCTION chegelato_private.staff_list(uuid,uuid),chegelato_private.staff_save(uuid,uuid,text,text,boolean) TO chegelato_reader;
CREATE OR REPLACE FUNCTION chegelato_private.inventory_snapshot(p_org uuid, p_branch uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE day date; items jsonb; lots jsonb; moves jsonb; reserved numeric;
BEGIN
 IF NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager','stock']) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501'; END IF;
 SELECT (now() AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=p_org AND id=p_branch AND active;
 IF day IS NULL THEN RAISE EXCEPTION 'Invalid branch'; END IF;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.name),'[]'::jsonb) INTO items FROM (
  SELECT i.id,i.name,i.sku,i.kind,i.base_unit,i.active,COALESCE(m.minimum_qty,0) minimum_qty,
   COALESCE(sum(b.quantity),0) total_qty,
   COALESCE(sum(b.quantity) FILTER(WHERE l.expires_on IS NULL OR l.expires_on>=day),0) usable_qty,
   COALESCE(sum(b.quantity) FILTER(WHERE l.expires_on<day),0) expired_qty,
   COALESCE(sum(b.quantity) FILTER(WHERE l.expires_on BETWEEN day AND day+7),0) expiring_qty
  FROM public.items i LEFT JOIN public.stock_balances b ON b.org_id=i.org_id AND b.item_id=i.id AND b.branch_id=p_branch
  LEFT JOIN public.stock_lots l ON (l.org_id,l.branch_id,l.item_id,l.id)=(b.org_id,b.branch_id,b.item_id,b.lot_id)
  LEFT JOIN public.stock_minimums m ON (m.org_id,m.branch_id,m.item_id)=(i.org_id,p_branch,i.id)
  WHERE i.org_id=p_org GROUP BY i.id,i.name,i.sku,i.kind,i.base_unit,i.active,m.minimum_qty) q;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.expires_on NULLS LAST,q.received_at,q.id),'[]'::jsonb) INTO lots FROM (
  SELECT l.id,l.item_id,l.lot_code,l.expires_on,l.received_at,b.quantity,CASE WHEN chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN c.total_cost_minor END AS total_cost_minor,CASE WHEN chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN c.unit_cost_minor END AS unit_cost_minor
  FROM public.stock_lots l JOIN public.stock_balances b ON (b.org_id,b.branch_id,b.item_id,b.lot_id)=(l.org_id,l.branch_id,l.item_id,l.id)
  LEFT JOIN public.lot_costs c ON (c.org_id,c.branch_id,c.item_id,c.lot_id)=(l.org_id,l.branch_id,l.item_id,l.id)
  WHERE l.org_id=p_org AND l.branch_id=p_branch AND b.quantity>0) q;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.occurred_at DESC,q.id),'[]'::jsonb) INTO moves FROM (
 SELECT m.id,m.item_id,m.kind,m.delta,m.occurred_at,l.lot_code,CASE WHEN m.kind='receipt' AND m.reason LIKE 'Costed receipt %' THEN 'Ingreso con costo' ELSE m.reason END reason
 FROM public.stock_movements m JOIN public.stock_lots l ON (l.org_id,l.branch_id,l.item_id,l.id)=(m.org_id,m.branch_id,m.item_id,m.lot_id)
 WHERE m.org_id=p_org AND m.branch_id=p_branch ORDER BY m.occurred_at DESC,m.id LIMIT 100) q;
 SELECT COALESCE(sum(sl.measured_g),0) INTO reserved FROM public.sale_lines sl JOIN public.sales s ON (s.org_id,s.branch_id,s.id)=(sl.org_id,sl.branch_id,sl.sale_id) WHERE sl.org_id=p_org AND sl.branch_id=p_branch AND sl.flavors_pending AND s.status='confirmed';
 RETURN jsonb_build_object('date',day,'items',items,'lots',lots,'movements',moves,'reserved_flavor_g',reserved);
END $function$;
COMMIT;
