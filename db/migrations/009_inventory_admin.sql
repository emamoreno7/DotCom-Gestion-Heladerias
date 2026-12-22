-- Inventory minimums, costed receipts and scoped snapshot.
BEGIN;
CREATE TABLE public.stock_minimums (
 org_id uuid NOT NULL,branch_id uuid NOT NULL,item_id uuid NOT NULL,
 minimum_qty bigint NOT NULL CHECK(minimum_qty BETWEEN 0 AND 1000000000000),
 PRIMARY KEY(org_id,branch_id,item_id),
 FOREIGN KEY(org_id,branch_id) REFERENCES public.branches(org_id,id),
 FOREIGN KEY(org_id,item_id) REFERENCES public.items(org_id,id)
);
ALTER TABLE public.stock_minimums ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.stock_minimums FROM PUBLIC,chegelato_reader;
GRANT SELECT ON public.stock_minimums TO chegelato_reader;
CREATE POLICY stock_minimums_read ON public.stock_minimums FOR SELECT TO chegelato_reader USING(chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']));
CREATE FUNCTION chegelato_private.set_stock_minimum(p_org uuid,p_branch uuid,p_item uuid,p_min bigint) RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE old_min bigint;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 IF p_min IS NULL OR p_min NOT BETWEEN 0 AND 1000000000000 OR NOT EXISTS(SELECT 1 FROM public.items WHERE org_id=p_org AND id=p_item) THEN RAISE EXCEPTION 'Invalid stock minimum'; END IF;
 SELECT minimum_qty INTO old_min FROM public.stock_minimums WHERE (org_id,branch_id,item_id)=(p_org,p_branch,p_item);
 INSERT INTO public.stock_minimums VALUES(p_org,p_branch,p_item,p_min) ON CONFLICT(org_id,branch_id,item_id) DO UPDATE SET minimum_qty=EXCLUDED.minimum_qty;
 IF old_min IS DISTINCT FROM p_min THEN INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,chegelato_private.actor_id(),'stock.minimum','item',p_item,jsonb_build_object('before',old_min,'after',p_min)); END IF;
 RETURN p_min;
END $$;
CREATE FUNCTION chegelato_private.inventory_receive(p_org uuid,p_branch uuid,p_item uuid,p_lot uuid,p_code text,p_expiry date,p_qty bigint,p_cost bigint,p_key uuid) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE k text; day date;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 IF p_qty IS NULL OR p_qty NOT BETWEEN 1 AND 1000000000000 OR p_cost IS NULL OR p_cost NOT BETWEEN 0 AND 1000000000000 THEN RAISE EXCEPTION 'Invalid receipt'; END IF;
 IF EXISTS(SELECT 1 FROM public.stock_movements WHERE org_id=p_org AND idempotency_key=p_key) THEN RETURN chegelato_private.receive_costed_lot(p_org,p_branch,p_item,p_lot,p_code,p_expiry,p_qty,p_cost,p_key); END IF;
 SELECT kind INTO k FROM public.items WHERE org_id=p_org AND id=p_item AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid item'; END IF;
 SELECT (clock_timestamp() AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=p_org AND id=p_branch;
 IF (k IN ('flavor','ingredient','retail') AND p_expiry IS NULL) OR (p_expiry IS NOT NULL AND p_expiry<day) THEN RAISE EXCEPTION 'Valid stock expiry required'; END IF;
 RETURN chegelato_private.receive_costed_lot(p_org,p_branch,p_item,p_lot,p_code,p_expiry,p_qty,p_cost,p_key);
END $$;
CREATE FUNCTION chegelato_private.inventory_snapshot(p_org uuid,p_branch uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE day date; items jsonb; lots jsonb; moves jsonb; reserved numeric;
BEGIN
 IF NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501'; END IF;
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
  SELECT l.id,l.item_id,l.lot_code,l.expires_on,l.received_at,b.quantity,c.total_cost_minor,c.unit_cost_minor
  FROM public.stock_lots l JOIN public.stock_balances b ON (b.org_id,b.branch_id,b.item_id,b.lot_id)=(l.org_id,l.branch_id,l.item_id,l.id)
  LEFT JOIN public.lot_costs c ON (c.org_id,c.branch_id,c.item_id,c.lot_id)=(l.org_id,l.branch_id,l.item_id,l.id)
  WHERE l.org_id=p_org AND l.branch_id=p_branch AND b.quantity>0) q;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.occurred_at DESC,q.id),'[]'::jsonb) INTO moves FROM (
 SELECT m.id,m.item_id,m.kind,m.delta,m.occurred_at,l.lot_code,CASE WHEN m.kind='receipt' AND m.reason LIKE 'Costed receipt %' THEN 'Ingreso con costo' ELSE m.reason END reason
 FROM public.stock_movements m JOIN public.stock_lots l ON (l.org_id,l.branch_id,l.item_id,l.id)=(m.org_id,m.branch_id,m.item_id,m.lot_id)
 WHERE m.org_id=p_org AND m.branch_id=p_branch ORDER BY m.occurred_at DESC,m.id LIMIT 100) q;
 SELECT COALESCE(sum(sl.measured_g),0) INTO reserved FROM public.sale_lines sl JOIN public.sales s ON (s.org_id,s.branch_id,s.id)=(sl.org_id,sl.branch_id,sl.sale_id) WHERE sl.org_id=p_org AND sl.branch_id=p_branch AND sl.flavors_pending AND s.status='confirmed';
 RETURN jsonb_build_object('date',day,'items',items,'lots',lots,'movements',moves,'reserved_flavor_g',reserved);
END $$;
REVOKE ALL ON FUNCTION chegelato_private.set_stock_minimum(uuid,uuid,uuid,bigint),chegelato_private.inventory_receive(uuid,uuid,uuid,uuid,text,date,bigint,bigint,uuid),chegelato_private.inventory_snapshot(uuid,uuid) FROM PUBLIC,chegelato_reader;
GRANT EXECUTE ON FUNCTION chegelato_private.set_stock_minimum(uuid,uuid,uuid,bigint),chegelato_private.inventory_receive(uuid,uuid,uuid,uuid,text,date,bigint,bigint,uuid),chegelato_private.inventory_snapshot(uuid,uuid) TO chegelato_reader;
COMMIT;
