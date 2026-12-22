-- Internal financial management; no fiscal or bank integration.
BEGIN;
CREATE TABLE public.finance_operations (
 org_id uuid NOT NULL,branch_id uuid NOT NULL,id uuid NOT NULL,actor_id uuid NOT NULL,
 kind text NOT NULL CHECK(kind IN ('expense','deposit','withdrawal')),
 method text NOT NULL CHECK(method IN ('cash','card','transfer','qr','other')),
 amount_minor bigint NOT NULL CHECK(amount_minor BETWEEN 1 AND 1000000000000),
 category text NOT NULL CHECK(category IN ('electricity','rent','payroll','maintenance','services','taxes','fees','other','cash_transfer')),
 reason text NOT NULL CHECK(length(btrim(reason)) BETWEEN 1 AND 500),
 session_id uuid, occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(org_id,branch_id,id), UNIQUE(org_id,id),
 FOREIGN KEY(org_id,branch_id) REFERENCES public.branches(org_id,id),
 FOREIGN KEY(org_id,actor_id) REFERENCES public.memberships(org_id,user_id),
 FOREIGN KEY(org_id,branch_id,session_id) REFERENCES public.cash_sessions(org_id,branch_id,id),
 CHECK((method='cash')=(session_id IS NOT NULL)),
 CHECK((kind='expense' AND category<>'cash_transfer') OR (kind IN ('deposit','withdrawal') AND method='cash' AND category='cash_transfer'))
);
CREATE INDEX finance_operations_period_idx ON public.finance_operations(org_id,branch_id,occurred_at);
ALTER TABLE public.finance_operations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.finance_operations FROM PUBLIC,chegelato_reader;
GRANT SELECT ON public.finance_operations TO chegelato_reader;
CREATE POLICY finance_operations_read ON public.finance_operations FOR SELECT TO chegelato_reader USING(chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']));
CREATE FUNCTION chegelato_private.record_finance_operation(p_org uuid,p_branch uuid,p_id uuid,p_kind text,p_method text,p_amount bigint,p_category text,p_reason text,p_session uuid) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); prior public.finance_operations%ROWTYPE; balance numeric; delta bigint;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 IF p_id IS NULL OR p_amount IS NULL OR p_amount NOT BETWEEN 1 AND 1000000000000 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 OR p_kind IS NULL OR p_kind NOT IN ('expense','deposit','withdrawal') OR p_method IS NULL OR p_method NOT IN ('cash','card','transfer','qr','other') OR p_category IS NULL OR p_category NOT IN ('electricity','rent','payroll','maintenance','services','taxes','fees','other','cash_transfer') OR ((p_method='cash') IS DISTINCT FROM (p_session IS NOT NULL)) OR NOT ((p_kind='expense' AND p_category<>'cash_transfer') OR (p_kind IN ('deposit','withdrawal') AND p_method='cash' AND p_category='cash_transfer')) THEN RAISE EXCEPTION 'Invalid finance operation'; END IF;
 p_reason:=btrim(p_reason);
 SELECT * INTO prior FROM public.finance_operations WHERE org_id=p_org AND id=p_id;
 IF FOUND THEN
  IF (prior.branch_id,prior.actor_id,prior.kind,prior.method,prior.amount_minor,prior.category,prior.reason,prior.session_id) IS DISTINCT FROM (p_branch,a,p_kind,p_method,p_amount,p_category,p_reason,p_session) THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;
  RETURN p_id;
 END IF;
 IF p_method='cash' THEN
  PERFORM 1 FROM public.cash_sessions WHERE (org_id,branch_id,id)=(p_org,p_branch,p_session) AND closed_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cash session not open'; END IF;
  SELECT opening_minor+COALESCE((SELECT sum(m.delta_minor) FROM public.cash_movements m WHERE (m.org_id,m.branch_id,m.session_id)=(p_org,p_branch,p_session)),0) INTO balance FROM public.cash_sessions WHERE (org_id,branch_id,id)=(p_org,p_branch,p_session);
  delta:=CASE WHEN p_kind='deposit' THEN p_amount ELSE -p_amount END;
  IF balance+delta<0 THEN RAISE EXCEPTION 'Insufficient cash balance'; END IF;
  INSERT INTO public.cash_movements(org_id,branch_id,session_id,actor_id,kind,delta_minor,reason,idempotency_key) VALUES(p_org,p_branch,p_session,a,p_kind,delta,p_reason,p_id);
 END IF;
 INSERT INTO public.finance_operations(org_id,branch_id,id,actor_id,kind,method,amount_minor,category,reason,session_id) VALUES(p_org,p_branch,p_id,a,p_kind,p_method,p_amount,p_category,p_reason,p_session);
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'finance.record','finance_operation',p_id,jsonb_build_object('kind',p_kind,'amount_minor',p_amount,'category',p_category));
 RETURN p_id;
END $$;
CREATE FUNCTION chegelato_private.finance_snapshot(p_org uuid,p_branch uuid,p_from date,p_to date) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE tz text; day date; start_at timestamptz; end_at timestamptz; prev_at timestamptz; result jsonb; pay jsonb; products jsonb; series jsonb; expenses jsonb; operations jsonb; cash jsonb; registers jsonb; cost jsonb; prev jsonb; waste jsonb; span integer;
BEGIN
 IF NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501'; END IF;
 SELECT timezone INTO tz FROM public.branches WHERE org_id=p_org AND id=p_branch AND active;
 day:=(now() AT TIME ZONE tz)::date;
 IF p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>365 OR p_to>day THEN RAISE EXCEPTION 'Invalid finance period'; END IF;
 span:=p_to-p_from+1; start_at:=p_from::timestamp AT TIME ZONE tz; end_at:=(p_to+1)::timestamp AT TIME ZONE tz; prev_at:=(p_from-span)::timestamp AT TIME ZONE tz;
 SELECT jsonb_build_object('sales_minor',COALESCE(sum(total_minor) FILTER(WHERE status='confirmed'),0),'orders',count(*) FILTER(WHERE status='confirmed'),'voided',count(*) FILTER(WHERE status='voided'),'voided_minor',COALESCE(sum(total_minor) FILTER(WHERE status='voided'),0)) INTO result FROM public.sales WHERE org_id=p_org AND branch_id=p_branch AND occurred_at>=start_at AND occurred_at<end_at;
 SELECT jsonb_build_object('sales_minor',COALESCE(sum(total_minor),0),'orders',count(*),'from',p_from-span,'to',p_from-1) INTO prev FROM public.sales WHERE org_id=p_org AND branch_id=p_branch AND status='confirmed' AND occurred_at>=prev_at AND occurred_at<start_at;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.amount_minor DESC,q.method),'[]'::jsonb) INTO pay FROM (SELECT p.method,sum(p.amount_minor) amount_minor FROM public.payments p JOIN public.sales s ON (s.org_id,s.branch_id,s.id)=(p.org_id,p.branch_id,p.sale_id) WHERE s.org_id=p_org AND s.branch_id=p_branch AND s.status='confirmed' AND s.occurred_at>=start_at AND s.occurred_at<end_at GROUP BY p.method) q;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.total_minor DESC,q.name),'[]'::jsonb) INTO products FROM (SELECT l.format_id,l.format_name name,sum(l.units) units,sum(l.total_minor) total_minor FROM public.sale_lines l JOIN public.sales s ON (s.org_id,s.branch_id,s.id)=(l.org_id,l.branch_id,l.sale_id) WHERE s.org_id=p_org AND s.branch_id=p_branch AND s.status='confirmed' AND s.occurred_at>=start_at AND s.occurred_at<end_at GROUP BY l.format_id,l.format_name ORDER BY sum(l.total_minor) DESC,l.format_name LIMIT 15) q;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.day),'[]'::jsonb) INTO series FROM (SELECT d::date AS day,COALESCE(s.total_minor,0) total_minor,COALESCE(s.orders,0) orders FROM generate_series(p_from::timestamp,p_to::timestamp,interval '1 day') d LEFT JOIN (SELECT (occurred_at AT TIME ZONE tz)::date business_day,sum(total_minor) total_minor,count(*) orders FROM public.sales WHERE org_id=p_org AND branch_id=p_branch AND status='confirmed' AND occurred_at>=start_at AND occurred_at<end_at GROUP BY 1) s ON s.business_day=d::date) q;
 WITH eligible AS (SELECT id FROM public.sales WHERE org_id=p_org AND branch_id=p_branch AND status='confirmed' AND occurred_at>=start_at AND occurred_at<end_at),
 per_sale AS (SELECT s.id,EXISTS(SELECT 1 FROM public.sale_lines l WHERE (l.org_id,l.branch_id,l.sale_id)=(p_org,p_branch,s.id) AND l.flavors_pending) pending,
 EXISTS(SELECT 1 FROM public.stock_movements m LEFT JOIN public.lot_costs c ON (c.org_id,c.branch_id,c.item_id,c.lot_id)=(m.org_id,m.branch_id,m.item_id,m.lot_id) WHERE (m.org_id,m.branch_id,m.sale_id)=(p_org,p_branch,s.id) AND m.kind='sale' AND c.lot_id IS NULL) uncosted,
 COALESCE((SELECT sum(-m.delta*c.unit_cost_minor) FROM public.stock_movements m JOIN public.lot_costs c ON (c.org_id,c.branch_id,c.item_id,c.lot_id)=(m.org_id,m.branch_id,m.item_id,m.lot_id) WHERE (m.org_id,m.branch_id,m.sale_id)=(p_org,p_branch,s.id) AND m.kind='sale'),0) known_cost,
 NOT EXISTS(SELECT 1 FROM public.stock_movements m WHERE (m.org_id,m.branch_id,m.sale_id)=(p_org,p_branch,s.id) AND m.kind='sale') no_movements FROM eligible s)
 SELECT jsonb_build_object('known_cogs_minor',COALESCE(sum(known_cost),0),'pending_cost_orders',count(*) FILTER(WHERE pending),'uncosted_orders',count(*) FILTER(WHERE uncosted OR (no_movements AND NOT pending)),'incomplete_cost_orders',count(*) FILTER(WHERE pending OR uncosted OR no_movements)) INTO cost FROM per_sale;
 SELECT jsonb_build_object('known_waste_minor',COALESCE(sum(-m.delta*c.unit_cost_minor),0),'uncosted_waste',count(*) FILTER(WHERE c.lot_id IS NULL)) INTO waste FROM public.stock_movements m LEFT JOIN public.lot_costs c ON (c.org_id,c.branch_id,c.item_id,c.lot_id)=(m.org_id,m.branch_id,m.item_id,m.lot_id) WHERE m.org_id=p_org AND m.branch_id=p_branch AND m.kind='waste' AND m.occurred_at>=start_at AND m.occurred_at<end_at;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.amount_minor DESC),'[]'::jsonb) INTO expenses FROM (SELECT category,sum(amount_minor) amount_minor FROM public.finance_operations WHERE org_id=p_org AND branch_id=p_branch AND kind='expense' AND occurred_at>=start_at AND occurred_at<end_at GROUP BY category) q;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.occurred_at DESC,q.id),'[]'::jsonb) INTO operations FROM (SELECT id,kind,method,amount_minor,category,reason,occurred_at FROM public.finance_operations WHERE org_id=p_org AND branch_id=p_branch AND occurred_at>=start_at AND occurred_at<end_at ORDER BY occurred_at DESC,id LIMIT 100) q;
 SELECT jsonb_build_object('sales_cash_minor',COALESCE(sum(delta_minor) FILTER(WHERE kind='sale'),0),'refund_minor',COALESCE(-sum(delta_minor) FILTER(WHERE kind='refund'),0),'deposit_minor',COALESCE(sum(delta_minor) FILTER(WHERE kind='deposit'),0),'withdrawal_minor',COALESCE(-sum(delta_minor) FILTER(WHERE kind='withdrawal'),0),'expense_minor',COALESCE(-sum(delta_minor) FILTER(WHERE kind='expense'),0),'net_movement_minor',COALESCE(sum(delta_minor),0)) INTO cash FROM public.cash_movements WHERE org_id=p_org AND branch_id=p_branch AND occurred_at>=start_at AND occurred_at<end_at;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.opened_at DESC),'[]'::jsonb) INTO registers FROM (SELECT s.id,r.name,s.opened_at,s.closed_at,s.opening_minor,s.counted_minor,s.difference_minor,CASE WHEN s.closed_at IS NULL THEN s.opening_minor+COALESCE((SELECT sum(m.delta_minor) FROM public.cash_movements m WHERE (m.org_id,m.branch_id,m.session_id)=(s.org_id,s.branch_id,s.id)),0) ELSE s.expected_minor END expected_minor FROM public.cash_sessions s JOIN public.registers r ON (r.org_id,r.branch_id,r.id)=(s.org_id,s.branch_id,s.register_id) WHERE s.org_id=p_org AND s.branch_id=p_branch AND (s.closed_at IS NULL OR (s.closed_at>=start_at AND s.closed_at<end_at)) ORDER BY s.opened_at DESC LIMIT 100) q;
 RETURN result||cost||waste||jsonb_build_object('from',p_from,'to',p_to,'today',day,'previous',prev,'payments',pay,'products',products,'daily',series,'expenses',expenses,'operations',operations,'cash',cash,'sessions',registers,'expense_minor',COALESCE((SELECT sum((v->>'amount_minor')::numeric) FROM jsonb_array_elements(expenses) v),0));
END $$;
REVOKE ALL ON FUNCTION chegelato_private.record_finance_operation(uuid,uuid,uuid,text,text,bigint,text,text,uuid),chegelato_private.finance_snapshot(uuid,uuid,date,date) FROM PUBLIC,chegelato_reader;
GRANT EXECUTE ON FUNCTION chegelato_private.record_finance_operation(uuid,uuid,uuid,text,text,bigint,text,text,uuid),chegelato_private.finance_snapshot(uuid,uuid,date,date) TO chegelato_reader;
COMMIT;
