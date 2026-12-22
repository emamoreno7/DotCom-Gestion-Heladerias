-- Physical archive checks and aggregate stock settlement; no invented per-ticket flavors.
BEGIN;
CREATE TABLE public.physical_ticket_audits(org_id uuid NOT NULL,branch_id uuid NOT NULL,id uuid NOT NULL,business_date date NOT NULL,actor_id uuid NOT NULL,request_hash text NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),PRIMARY KEY(org_id,branch_id,id),UNIQUE(org_id,id),FOREIGN KEY(org_id,branch_id) REFERENCES public.branches(org_id,id),FOREIGN KEY(org_id,actor_id) REFERENCES public.memberships(org_id,user_id));
CREATE TABLE public.physical_ticket_checks(org_id uuid NOT NULL,branch_id uuid NOT NULL,ticket_id uuid NOT NULL,audit_id uuid NOT NULL,PRIMARY KEY(org_id,branch_id,ticket_id),FOREIGN KEY(org_id,branch_id,ticket_id) REFERENCES public.preparation_tickets(org_id,branch_id,id),FOREIGN KEY(org_id,branch_id,audit_id) REFERENCES public.physical_ticket_audits(org_id,branch_id,id));
CREATE TABLE public.physical_stock_settlements(org_id uuid NOT NULL,branch_id uuid NOT NULL,id uuid NOT NULL,business_date date NOT NULL,actor_id uuid NOT NULL,nominal_g bigint NOT NULL CHECK(nominal_g>0),known_cost_minor numeric NOT NULL CHECK(known_cost_minor>=0),uncosted_g bigint NOT NULL CHECK(uncosted_g>=0 AND uncosted_g<=nominal_g),inputs jsonb NOT NULL,request_hash text NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),PRIMARY KEY(org_id,branch_id,id),UNIQUE(org_id,id),FOREIGN KEY(org_id,branch_id) REFERENCES public.branches(org_id,id),FOREIGN KEY(org_id,actor_id) REFERENCES public.memberships(org_id,user_id));
ALTER TABLE public.sale_lines ADD COLUMN physical_settlement_id uuid,ADD FOREIGN KEY(org_id,branch_id,physical_settlement_id) REFERENCES public.physical_stock_settlements(org_id,branch_id,id),ADD CHECK(physical_settlement_id IS NULL OR NOT flavors_pending);
ALTER TABLE public.stock_movements ADD COLUMN physical_settlement_id uuid,ADD FOREIGN KEY(org_id,branch_id,physical_settlement_id) REFERENCES public.physical_stock_settlements(org_id,branch_id,id),ADD CHECK(physical_settlement_id IS NULL OR (kind='adjustment' AND delta<0));
ALTER TABLE public.physical_ticket_audits ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.physical_ticket_audits FROM PUBLIC,chegelato_reader;
GRANT SELECT ON public.physical_ticket_audits TO chegelato_reader;
CREATE POLICY physical_ticket_audits_read ON public.physical_ticket_audits FOR SELECT TO chegelato_reader USING(chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']));
ALTER TABLE public.physical_ticket_checks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.physical_ticket_checks FROM PUBLIC,chegelato_reader;
GRANT SELECT ON public.physical_ticket_checks TO chegelato_reader;
CREATE POLICY physical_ticket_checks_read ON public.physical_ticket_checks FOR SELECT TO chegelato_reader USING(chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']));
ALTER TABLE public.physical_stock_settlements ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.physical_stock_settlements FROM PUBLIC,chegelato_reader;
GRANT SELECT ON public.physical_stock_settlements TO chegelato_reader;
CREATE POLICY physical_stock_settlements_read ON public.physical_stock_settlements FOR SELECT TO chegelato_reader USING(chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']));
CREATE FUNCTION chegelato_private.protect_physical_ticket() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF (NEW.state IS DISTINCT FROM OLD.state OR NEW.payload IS DISTINCT FROM OLD.payload) AND EXISTS(SELECT 1 FROM public.physical_ticket_checks c WHERE (c.org_id,c.branch_id,c.ticket_id)=(OLD.org_id,OLD.branch_id,OLD.id)) THEN RAISE EXCEPTION 'Ticket already physically audited'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER protect_physical_ticket BEFORE UPDATE ON public.preparation_tickets FOR EACH ROW EXECUTE FUNCTION chegelato_private.protect_physical_ticket();
CREATE FUNCTION chegelato_private.physical_reconcile(p_org uuid,p_branch uuid,p_id uuid,p_date date,p_numbers jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); day date; h text; old public.physical_ticket_audits%ROWTYPE; num bigint; t uuid; n int;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 SELECT (now() AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=p_org AND id=p_branch;
 IF p_id IS NULL OR p_date IS NULL OR p_date>day OR p_numbers IS NULL OR jsonb_typeof(p_numbers)<>'array' THEN RAISE EXCEPTION 'Invalid physical audit'; END IF;
 n:=jsonb_array_length(p_numbers);
 IF n NOT BETWEEN 1 AND 1000 OR (SELECT count(DISTINCT value) FROM jsonb_array_elements(p_numbers))<>n THEN RAISE EXCEPTION 'Duplicate or invalid physical tickets'; END IF;
 h:=encode(sha256(convert_to(jsonb_build_array(a,p_date,p_numbers)::text,'UTF8')),'hex');
 SELECT * INTO old FROM public.physical_ticket_audits WHERE org_id=p_org AND id=p_id;
 IF FOUND THEN IF old.branch_id<>p_branch OR old.request_hash<>h THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;RETURN p_id;END IF;
 INSERT INTO public.physical_ticket_audits(org_id,branch_id,id,business_date,actor_id,request_hash) VALUES(p_org,p_branch,p_id,p_date,a,h);
 FOR num IN SELECT value::text::bigint FROM jsonb_array_elements(p_numbers) LOOP
 SELECT t0.id INTO t FROM public.preparation_tickets t0 JOIN public.sales s ON (s.org_id,s.branch_id,s.id)=(t0.org_id,t0.branch_id,t0.sale_id) WHERE t0.org_id=p_org AND t0.branch_id=p_branch AND t0.business_date=p_date AND t0.order_number=num AND s.status='confirmed';
 IF NOT FOUND THEN RAISE EXCEPTION 'Unknown or cancelled physical ticket'; END IF;
 IF EXISTS(SELECT 1 FROM public.physical_ticket_checks WHERE (org_id,branch_id,ticket_id)=(p_org,p_branch,t)) THEN RAISE EXCEPTION 'Ticket already physically audited'; END IF;
 INSERT INTO public.physical_ticket_checks(org_id,branch_id,ticket_id,audit_id) VALUES(p_org,p_branch,t,p_id);
 END LOOP;
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'physical.reconcile','physical_ticket_audit',p_id,jsonb_build_object('business_date',p_date,'tickets',n));
 RETURN p_id;
END $$;
CREATE FUNCTION chegelato_private.settle_physical_stock(p_org uuid,p_branch uuid,p_id uuid,p_date date,p_inputs jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); day date; h text; old public.physical_stock_settlements%ROWTYPE; expected bigint; total bigint; i jsonb; item uuid; qty bigint; rem bigint; used bigint; r record; cost numeric:=0; unknown bigint:=0;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 SELECT (now() AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=p_org AND id=p_branch;
 IF p_id IS NULL OR p_date IS NULL OR p_date>day OR p_inputs IS NULL OR jsonb_typeof(p_inputs)<>'array' THEN RAISE EXCEPTION 'Invalid physical stock';END IF;
 IF jsonb_array_length(p_inputs) NOT BETWEEN 1 AND 100 OR jsonb_array_length(p_inputs)<>(SELECT count(DISTINCT value->>'item_id') FROM jsonb_array_elements(p_inputs)) THEN RAISE EXCEPTION 'Invalid physical stock';END IF;
 h:=encode(sha256(convert_to(jsonb_build_array(a,p_date,p_inputs)::text,'UTF8')),'hex');
 SELECT * INTO old FROM public.physical_stock_settlements WHERE org_id=p_org AND id=p_id;
 IF FOUND THEN IF old.branch_id<>p_branch OR old.request_hash<>h THEN RAISE EXCEPTION 'Idempotency conflict';END IF;RETURN p_id;END IF;
 SELECT COALESCE(sum(l.measured_g),0) INTO expected FROM public.sale_lines l JOIN public.preparation_tickets t ON (t.org_id,t.branch_id,t.sale_id)=(l.org_id,l.branch_id,l.sale_id) JOIN public.physical_ticket_checks c ON (c.org_id,c.branch_id,c.ticket_id)=(t.org_id,t.branch_id,t.id) JOIN public.sales s ON (s.org_id,s.branch_id,s.id)=(l.org_id,l.branch_id,l.sale_id) WHERE l.org_id=p_org AND l.branch_id=p_branch AND t.business_date=p_date AND s.status='confirmed' AND l.flavors_pending;
 IF expected<=0 THEN RAISE EXCEPTION 'No physical stock pending';END IF;
 SELECT sum((value->>'quantity')::bigint) INTO total FROM jsonb_array_elements(p_inputs);
 IF total IS DISTINCT FROM expected OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_inputs) WHERE (value->>'quantity')::bigint IS NULL OR (value->>'quantity')::bigint<=0) THEN RAISE EXCEPTION 'Physical grams must match sold weight';END IF;
 INSERT INTO public.physical_stock_settlements(org_id,branch_id,id,business_date,actor_id,nominal_g,known_cost_minor,uncosted_g,inputs,request_hash) VALUES(p_org,p_branch,p_id,p_date,a,expected,0,0,p_inputs,h);
 FOR i IN SELECT value FROM jsonb_array_elements(p_inputs) ORDER BY value->>'item_id' LOOP
 item:=(i->>'item_id')::uuid;qty:=(i->>'quantity')::bigint;rem:=qty;
 PERFORM 1 FROM public.items WHERE org_id=p_org AND id=item AND kind='flavor' AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid output flavor';END IF;
 FOR r IN SELECT b.lot_id,b.quantity,c.unit_cost_minor FROM public.stock_balances b JOIN public.stock_lots l ON (l.org_id,l.branch_id,l.item_id,l.id)=(b.org_id,b.branch_id,b.item_id,b.lot_id) LEFT JOIN public.lot_costs c ON (c.org_id,c.branch_id,c.item_id,c.lot_id)=(b.org_id,b.branch_id,b.item_id,b.lot_id) WHERE b.org_id=p_org AND b.branch_id=p_branch AND b.item_id=item AND b.quantity>0 AND (l.expires_on IS NULL OR l.expires_on>=day) ORDER BY l.expires_on NULLS LAST,l.received_at,l.id FOR UPDATE OF b LOOP
 used:=LEAST(rem,r.quantity);
 UPDATE public.stock_balances SET quantity=quantity-used WHERE (org_id,branch_id,item_id,lot_id)=(p_org,p_branch,item,r.lot_id);
 INSERT INTO public.stock_movements(org_id,branch_id,item_id,lot_id,actor_id,kind,delta,idempotency_key,reason,physical_settlement_id) VALUES(p_org,p_branch,item,r.lot_id,a,'adjustment',-used,gen_random_uuid(),'Consumo consolidado de tickets físicos',p_id);
 IF r.unit_cost_minor IS NULL THEN unknown:=unknown+used;ELSE cost:=cost+r.unit_cost_minor*used;END IF;
 rem:=rem-used;EXIT WHEN rem=0;
 END LOOP;
 IF rem<>0 THEN RAISE EXCEPTION 'Insufficient unexpired stock';END IF;
 END LOOP;
 UPDATE public.sale_lines l SET flavors_pending=false,physical_settlement_id=p_id FROM public.preparation_tickets t JOIN public.physical_ticket_checks c ON (c.org_id,c.branch_id,c.ticket_id)=(t.org_id,t.branch_id,t.id) JOIN public.sales s ON (s.org_id,s.branch_id,s.id)=(t.org_id,t.branch_id,t.sale_id) WHERE (l.org_id,l.branch_id,l.sale_id)=(t.org_id,t.branch_id,t.sale_id) AND l.org_id=p_org AND l.branch_id=p_branch AND t.business_date=p_date AND s.status='confirmed' AND l.flavors_pending;
 PERFORM chegelato_private.check_flavor_capacity(p_org,p_branch);
 UPDATE public.physical_stock_settlements SET known_cost_minor=cost,uncosted_g=unknown WHERE (org_id,branch_id,id)=(p_org,p_branch,p_id);
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'physical.stock','physical_stock_settlement',p_id,jsonb_build_object('business_date',p_date,'grams',expected,'uncosted_g',unknown));
 RETURN p_id;
END $$;
CREATE FUNCTION chegelato_private.physical_snapshot(p_org uuid,p_branch uuid,p_date date) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE day date; tickets jsonb; flavors jsonb; pending bigint; history jsonb;
BEGIN
 IF NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501';END IF;
 SELECT (now() AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=p_org AND id=p_branch;
 IF p_date IS NULL OR p_date>day THEN RAISE EXCEPTION 'Invalid physical audit';END IF;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.order_number),'[]'::jsonb) INTO tickets FROM (SELECT t.id,t.order_number,t.state,s.status AS sale_status,s.total_minor,c.ticket_id IS NOT NULL AS checked,COALESCE((SELECT sum(l.measured_g) FROM public.sale_lines l WHERE (l.org_id,l.branch_id,l.sale_id)=(s.org_id,s.branch_id,s.id) AND l.flavors_pending),0) pending_g FROM public.preparation_tickets t JOIN public.sales s ON (s.org_id,s.branch_id,s.id)=(t.org_id,t.branch_id,t.sale_id) LEFT JOIN public.physical_ticket_checks c ON (c.org_id,c.branch_id,c.ticket_id)=(t.org_id,t.branch_id,t.id) WHERE t.org_id=p_org AND t.branch_id=p_branch AND t.business_date=p_date) q;
 SELECT COALESCE(sum((v->>'pending_g')::bigint),0) INTO pending FROM jsonb_array_elements(tickets) v WHERE (v->>'checked')::boolean AND v->>'sale_status'='confirmed';
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.name),'[]'::jsonb) INTO flavors FROM (SELECT i.id,i.name,COALESCE(sum(b.quantity) FILTER(WHERE l.expires_on IS NULL OR l.expires_on>=day),0) usable_g FROM public.items i LEFT JOIN public.stock_balances b ON (b.org_id,b.item_id,b.branch_id)=(i.org_id,i.id,p_branch) LEFT JOIN public.stock_lots l ON (l.org_id,l.branch_id,l.item_id,l.id)=(b.org_id,b.branch_id,b.item_id,b.lot_id) WHERE i.org_id=p_org AND i.kind='flavor' AND i.active GROUP BY i.id,i.name) q;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.created_at DESC),'[]'::jsonb) INTO history FROM (SELECT id,nominal_g,known_cost_minor,uncosted_g,inputs,created_at FROM public.physical_stock_settlements WHERE org_id=p_org AND branch_id=p_branch AND business_date=p_date) q;
 RETURN jsonb_build_object('date',p_date,'today',day,'tickets',tickets,'flavors',flavors,'pending_g',pending,'settlements',history);
END $$;
REVOKE ALL ON FUNCTION chegelato_private.protect_physical_ticket(),chegelato_private.physical_reconcile(uuid,uuid,uuid,date,jsonb),chegelato_private.settle_physical_stock(uuid,uuid,uuid,date,jsonb),chegelato_private.physical_snapshot(uuid,uuid,date) FROM PUBLIC,chegelato_reader;
GRANT EXECUTE ON FUNCTION chegelato_private.physical_reconcile(uuid,uuid,uuid,date,jsonb),chegelato_private.settle_physical_stock(uuid,uuid,uuid,date,jsonb),chegelato_private.physical_snapshot(uuid,uuid,date) TO chegelato_reader;
CREATE OR REPLACE FUNCTION chegelato_private.finance_snapshot(p_org uuid, p_branch uuid, p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
 NOT EXISTS(SELECT 1 FROM public.stock_movements m WHERE (m.org_id,m.branch_id,m.sale_id)=(p_org,p_branch,s.id) AND m.kind='sale') AND NOT EXISTS(SELECT 1 FROM public.sale_lines l WHERE (l.org_id,l.branch_id,l.sale_id)=(p_org,p_branch,s.id) AND l.physical_settlement_id IS NOT NULL) no_movements FROM eligible s)
 SELECT jsonb_build_object('known_cogs_minor',COALESCE(sum(known_cost),0),'pending_cost_orders',count(*) FILTER(WHERE pending),'uncosted_orders',count(*) FILTER(WHERE uncosted OR (no_movements AND NOT pending)),'incomplete_cost_orders',count(*) FILTER(WHERE pending OR uncosted OR no_movements)) INTO cost FROM per_sale;
 SELECT cost||jsonb_build_object('known_cogs_minor',(cost->>'known_cogs_minor')::numeric+COALESCE(sum(known_cost_minor),0),'physical_cost_batches',count(*),'uncosted_physical_batches',count(*) FILTER(WHERE uncosted_g>0),'physical_cost_minor',COALESCE(sum(known_cost_minor),0)) INTO cost FROM public.physical_stock_settlements WHERE org_id=p_org AND branch_id=p_branch AND business_date BETWEEN p_from AND p_to;
 SELECT jsonb_build_object('known_waste_minor',COALESCE(sum(-m.delta*c.unit_cost_minor),0),'uncosted_waste',count(*) FILTER(WHERE c.lot_id IS NULL)) INTO waste FROM public.stock_movements m LEFT JOIN public.lot_costs c ON (c.org_id,c.branch_id,c.item_id,c.lot_id)=(m.org_id,m.branch_id,m.item_id,m.lot_id) WHERE m.org_id=p_org AND m.branch_id=p_branch AND m.kind='waste' AND m.occurred_at>=start_at AND m.occurred_at<end_at;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.amount_minor DESC),'[]'::jsonb) INTO expenses FROM (SELECT category,sum(amount_minor) amount_minor FROM public.finance_operations WHERE org_id=p_org AND branch_id=p_branch AND kind='expense' AND occurred_at>=start_at AND occurred_at<end_at GROUP BY category) q;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.occurred_at DESC,q.id),'[]'::jsonb) INTO operations FROM (SELECT id,kind,method,amount_minor,category,reason,occurred_at FROM public.finance_operations WHERE org_id=p_org AND branch_id=p_branch AND occurred_at>=start_at AND occurred_at<end_at ORDER BY occurred_at DESC,id LIMIT 100) q;
 SELECT jsonb_build_object('sales_cash_minor',COALESCE(sum(delta_minor) FILTER(WHERE kind='sale'),0),'refund_minor',COALESCE(-sum(delta_minor) FILTER(WHERE kind='refund'),0),'deposit_minor',COALESCE(sum(delta_minor) FILTER(WHERE kind='deposit'),0),'withdrawal_minor',COALESCE(-sum(delta_minor) FILTER(WHERE kind='withdrawal'),0),'expense_minor',COALESCE(-sum(delta_minor) FILTER(WHERE kind='expense'),0),'net_movement_minor',COALESCE(sum(delta_minor),0)) INTO cash FROM public.cash_movements WHERE org_id=p_org AND branch_id=p_branch AND occurred_at>=start_at AND occurred_at<end_at;
 SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.opened_at DESC),'[]'::jsonb) INTO registers FROM (SELECT s.id,r.name,s.opened_at,s.closed_at,s.opening_minor,s.counted_minor,s.difference_minor,CASE WHEN s.closed_at IS NULL THEN s.opening_minor+COALESCE((SELECT sum(m.delta_minor) FROM public.cash_movements m WHERE (m.org_id,m.branch_id,m.session_id)=(s.org_id,s.branch_id,s.id)),0) ELSE s.expected_minor END expected_minor FROM public.cash_sessions s JOIN public.registers r ON (r.org_id,r.branch_id,r.id)=(s.org_id,s.branch_id,s.register_id) WHERE s.org_id=p_org AND s.branch_id=p_branch AND (s.closed_at IS NULL OR (s.closed_at>=start_at AND s.closed_at<end_at)) ORDER BY s.opened_at DESC LIMIT 100) q;
 RETURN result||cost||waste||jsonb_build_object('from',p_from,'to',p_to,'today',day,'previous',prev,'payments',pay,'products',products,'daily',series,'expenses',expenses,'operations',operations,'cash',cash,'sessions',registers,'expense_minor',COALESCE((SELECT sum((v->>'amount_minor')::numeric) FROM jsonb_array_elements(expenses) v),0));
END $function$;
COMMIT;
