-- Daily reconciliation and timestamp after lock acquisition.
BEGIN;
CREATE OR REPLACE FUNCTION chegelato_private.advance_ticket(p_org uuid,p_branch uuid,p_token uuid,p_action text,p_key uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); t public.preparation_tickets%ROWTYPE; e public.preparation_events%ROWTYPE; ts timestamptz;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager','production']);
 IF p_key IS NULL OR p_action IS NULL OR p_action NOT IN ('preparing','delivered') THEN RAISE EXCEPTION 'Invalid transition'; END IF;
 SELECT * INTO t FROM public.preparation_tickets WHERE (org_id,branch_id,scan_token)=(p_org,p_branch,p_token) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found'; END IF;
 SELECT * INTO e FROM public.preparation_events WHERE org_id=p_org AND request_key=p_key;
 IF FOUND THEN
  IF (e.branch_id,e.ticket_id,e.actor_id,e.action) IS DISTINCT FROM (p_branch,t.id,a,p_action) THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;
  RETURN jsonb_build_object('ticket_id',t.id,'state',t.state,'replayed',true);
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.sales s WHERE (s.org_id,s.branch_id,s.id)=(p_org,p_branch,t.sale_id) AND s.status='confirmed') THEN RAISE EXCEPTION 'Sale not confirmed'; END IF;
 ts:=clock_timestamp();
 IF t.state='delivered' THEN RAISE EXCEPTION 'Already delivered'; END IF;
 IF p_action='preparing' AND t.state='pending' THEN
  UPDATE public.preparation_tickets SET state='preparing',prepared_by=a,prepared_at=ts WHERE (org_id,branch_id,id)=(p_org,p_branch,t.id);
 ELSIF p_action='delivered' AND t.state='preparing' THEN
  UPDATE public.preparation_tickets SET state='delivered',delivered_by=a,delivered_at=ts WHERE (org_id,branch_id,id)=(p_org,p_branch,t.id);
 ELSE RAISE EXCEPTION 'Invalid transition'; END IF;
 INSERT INTO public.preparation_events(org_id,branch_id,ticket_id,actor_id,action,request_key) VALUES(p_org,p_branch,t.id,a,p_action,p_key);
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id) VALUES(p_org,p_branch,a,'ticket.'||p_action,'preparation_ticket',t.id);
 RETURN jsonb_build_object('ticket_id',t.id,'state',p_action,'replayed',false);
END $$;


CREATE FUNCTION chegelato_private.daily_ticket_control(p_org uuid,p_branch uuid,p_date date) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE tz text; out_data jsonb; prints bigint; reprints bigint;
BEGIN
 IF p_date IS NULL OR NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Forbidden or invalid date' USING ERRCODE='42501'; END IF;
 SELECT timezone INTO tz FROM public.branches WHERE org_id=p_org AND id=p_branch;
 IF NOT FOUND THEN RAISE EXCEPTION 'Branch not found'; END IF;
 SELECT jsonb_build_object(
 'confirmed_sales',count(*),'issued_tickets',count(t.id),'missing_tickets',count(*) FILTER(WHERE t.id IS NULL),
 'pending',count(*) FILTER(WHERE t.state='pending'),'preparing',count(*) FILTER(WHERE t.state='preparing'),'delivered',count(*) FILTER(WHERE t.state='delivered'),
 'sold_minor',COALESCE(sum(s.total_minor),0),'delivered_minor',COALESCE(sum(s.total_minor) FILTER(WHERE t.state='delivered'),0),
 'undelivered_minor',COALESCE(sum(s.total_minor) FILTER(WHERE t.state IS DISTINCT FROM 'delivered'),0))
 INTO out_data FROM public.sales s LEFT JOIN public.preparation_tickets t ON (t.org_id,t.branch_id,t.sale_id)=(s.org_id,s.branch_id,s.id)
 WHERE s.org_id=p_org AND s.branch_id=p_branch AND s.status='confirmed'
 AND s.occurred_at >= (p_date::timestamp AT TIME ZONE tz) AND s.occurred_at < ((p_date+1)::timestamp AT TIME ZONE tz);
 SELECT count(*),count(*) FILTER(WHERE e.copy_number>1) INTO prints,reprints
 FROM public.preparation_events e JOIN public.preparation_tickets t ON (t.org_id,t.branch_id,t.id)=(e.org_id,e.branch_id,e.ticket_id)
 JOIN public.sales s ON (s.org_id,s.branch_id,s.id)=(t.org_id,t.branch_id,t.sale_id)
 WHERE e.org_id=p_org AND e.branch_id=p_branch AND t.business_date=p_date AND e.action='print_requested' AND s.status='confirmed';
 RETURN out_data||jsonb_build_object('business_date',p_date,'print_requests',prints,'reprint_requests',reprints);
END $$;


REVOKE ALL ON FUNCTION chegelato_private.daily_ticket_control(uuid,uuid,date) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.daily_ticket_control(uuid,uuid,date) TO chegelato_reader;
COMMIT;
