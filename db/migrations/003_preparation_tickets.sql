-- Che Gelato! | ticket workflow 003
-- A confirmed sale atomically creates one non-fiscal preparation ticket.
-- The print event is an instruction, not proof that a physical printer printed.
-- MVP uses production role for counter personnel; browser never holds DB credentials.
BEGIN;
CREATE TABLE public.preparation_tickets (
 org_id uuid NOT NULL, branch_id uuid NOT NULL, id uuid NOT NULL DEFAULT gen_random_uuid(),
 sale_id uuid NOT NULL, business_date date NOT NULL, order_number bigint NOT NULL CHECK(order_number>0),
 scan_token uuid NOT NULL DEFAULT gen_random_uuid(), issued_by uuid NOT NULL,
 issued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 payload jsonb NOT NULL CHECK(jsonb_typeof(payload)='array' AND jsonb_array_length(payload)>0),
 state text NOT NULL DEFAULT 'pending' CHECK(state IN ('pending','preparing','delivered')),
 prepared_by uuid, prepared_at timestamptz, delivered_by uuid, delivered_at timestamptz,
 PRIMARY KEY(org_id,branch_id,id), UNIQUE(org_id,branch_id,sale_id), UNIQUE(org_id,branch_id,business_date,order_number), UNIQUE(scan_token),
 FOREIGN KEY(org_id,branch_id,sale_id) REFERENCES public.sales(org_id,branch_id,id),
 FOREIGN KEY(org_id,issued_by) REFERENCES public.memberships(org_id,user_id),
 FOREIGN KEY(org_id,prepared_by) REFERENCES public.memberships(org_id,user_id),
 FOREIGN KEY(org_id,delivered_by) REFERENCES public.memberships(org_id,user_id),
 CHECK((state='pending' AND prepared_by IS NULL AND prepared_at IS NULL AND delivered_by IS NULL AND delivered_at IS NULL)
 OR (state='preparing' AND prepared_by IS NOT NULL AND prepared_at>=issued_at AND delivered_by IS NULL AND delivered_at IS NULL)
 OR (state='delivered' AND prepared_by IS NOT NULL AND prepared_at>=issued_at AND delivered_by IS NOT NULL AND delivered_at>=prepared_at)),
 CHECK(state='pending' OR prepared_at IS NOT NULL), CHECK(state<>'delivered' OR delivered_at IS NOT NULL)
);


CREATE TABLE public.preparation_events (
 org_id uuid NOT NULL,branch_id uuid NOT NULL,ticket_id uuid NOT NULL,id uuid NOT NULL DEFAULT gen_random_uuid(),
 actor_id uuid NOT NULL, action text NOT NULL CHECK(action IN ('issued','print_requested','preparing','delivered')),
 request_key uuid NOT NULL, copy_number bigint CHECK(copy_number>0),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(org_id,branch_id,ticket_id,id), UNIQUE(org_id,request_key),
 FOREIGN KEY(org_id,branch_id,ticket_id) REFERENCES public.preparation_tickets(org_id,branch_id,id),
 FOREIGN KEY(org_id,actor_id) REFERENCES public.memberships(org_id,user_id),
 CHECK((action='print_requested')=(copy_number IS NOT NULL))
);


CREATE UNIQUE INDEX preparation_event_print_copy_idx ON public.preparation_events(org_id,branch_id,ticket_id,copy_number) WHERE action='print_requested';


CREATE INDEX preparation_queue_idx ON public.preparation_tickets(org_id,branch_id,state,business_date,order_number);


CREATE INDEX preparation_events_ticket_idx ON public.preparation_events(org_id,branch_id,ticket_id,occurred_at);


ALTER TABLE public.preparation_tickets ENABLE ROW LEVEL SECURITY;


ALTER TABLE public.preparation_events ENABLE ROW LEVEL SECURITY;


REVOKE ALL ON public.preparation_tickets,public.preparation_events FROM PUBLIC,chegelato_reader;


GRANT SELECT ON public.preparation_tickets,public.preparation_events TO chegelato_reader;


CREATE POLICY preparation_tickets_read ON public.preparation_tickets FOR SELECT TO chegelato_reader USING (
 chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager','production']) OR
 (chegelato_private.has_branch(org_id,branch_id,ARRAY['cashier']) AND issued_by=chegelato_private.actor_id()));


CREATE POLICY preparation_events_read ON public.preparation_events FOR SELECT TO chegelato_reader USING (
 EXISTS(SELECT 1 FROM public.preparation_tickets t WHERE (t.org_id,t.branch_id,t.id)=(preparation_events.org_id,preparation_events.branch_id,preparation_events.ticket_id)));


CREATE FUNCTION chegelato_private.issue_preparation_ticket() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE day date; num bigint; ticket uuid; items jsonb;
BEGIN
 IF NEW.status<>'confirmed' OR OLD.status='confirmed' THEN RETURN NEW; END IF;
 IF OLD.status<>'draft' THEN RAISE EXCEPTION 'Invalid ticket issue transition'; END IF;
 PERFORM 1 FROM public.branches WHERE org_id=NEW.org_id AND id=NEW.branch_id FOR UPDATE;
 SELECT (NEW.occurred_at AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=NEW.org_id AND id=NEW.branch_id;
 SELECT COALESCE(max(order_number),0)+1 INTO num FROM public.preparation_tickets WHERE org_id=NEW.org_id AND branch_id=NEW.branch_id AND business_date=day;
 SELECT jsonb_agg(jsonb_build_object('format',sl.format_name,'units',sl.units,'grams',sl.measured_g,'flavors',
 COALESCE((SELECT jsonb_agg(jsonb_build_object('name',i.name,'grams',sf.grams,'measured',sf.measured) ORDER BY sf.flavor_id)
 FROM public.sale_flavors sf JOIN public.items i ON (i.org_id,i.id)=(sf.org_id,sf.flavor_id)
 WHERE (sf.org_id,sf.branch_id,sf.sale_id,sf.line_id)=(sl.org_id,sl.branch_id,sl.sale_id,sl.id)),'[]'::jsonb)) ORDER BY sl.id)
 INTO items FROM public.sale_lines sl WHERE (sl.org_id,sl.branch_id,sl.sale_id)=(NEW.org_id,NEW.branch_id,NEW.id);
 IF items IS NULL THEN RAISE EXCEPTION 'Cannot issue empty preparation ticket'; END IF;
 INSERT INTO public.preparation_tickets(org_id,branch_id,sale_id,business_date,order_number,issued_by,payload)
 VALUES(NEW.org_id,NEW.branch_id,NEW.id,day,num,NEW.cashier_id,items) RETURNING id INTO ticket;
 INSERT INTO public.preparation_events(org_id,branch_id,ticket_id,actor_id,action,request_key) VALUES(NEW.org_id,NEW.branch_id,ticket,NEW.cashier_id,'issued',gen_random_uuid());
 RETURN NEW;
END $$;


CREATE TRIGGER sale_preparation_ticket AFTER UPDATE OF status ON public.sales FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status='confirmed') EXECUTE FUNCTION chegelato_private.issue_preparation_ticket();


CREATE FUNCTION chegelato_private.request_ticket_print(p_org uuid,p_branch uuid,p_ticket uuid,p_key uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); t public.preparation_tickets%ROWTYPE; e public.preparation_events%ROWTYPE; n bigint;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager','cashier']);
 IF p_key IS NULL THEN RAISE EXCEPTION 'Request key required'; END IF;
 SELECT * INTO t FROM public.preparation_tickets WHERE (org_id,branch_id,id)=(p_org,p_branch,p_ticket) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found'; END IF;
 IF t.issued_by<>a AND NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Forbidden ticket' USING ERRCODE='42501'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.sales s WHERE (s.org_id,s.branch_id,s.id)=(p_org,p_branch,t.sale_id) AND s.status='confirmed') THEN RAISE EXCEPTION 'Sale not confirmed'; END IF;
 SELECT * INTO e FROM public.preparation_events WHERE org_id=p_org AND request_key=p_key;
 IF FOUND THEN
  IF (e.branch_id,e.ticket_id,e.actor_id,e.action) IS DISTINCT FROM (p_branch,p_ticket,a,'print_requested'::text) THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;
  n:=e.copy_number;
 ELSE
  SELECT COALESCE(max(copy_number),0)+1 INTO n FROM public.preparation_events WHERE (org_id,branch_id,ticket_id)=(p_org,p_branch,p_ticket);
  INSERT INTO public.preparation_events(org_id,branch_id,ticket_id,actor_id,action,request_key,copy_number) VALUES(p_org,p_branch,p_ticket,a,'print_requested',p_key,n);
 END IF;
 RETURN jsonb_build_object('ticket_id',t.id,'order_number',t.order_number,'business_date',t.business_date,'scan_token',t.scan_token,'items',t.payload,'state',t.state,'copy_number',n,'reprint',n>1,'issued_at',t.issued_at);
END $$;


CREATE FUNCTION chegelato_private.advance_ticket(p_org uuid,p_branch uuid,p_token uuid,p_action text,p_key uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); t public.preparation_tickets%ROWTYPE; e public.preparation_events%ROWTYPE; ts timestamptz:=clock_timestamp();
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


REVOKE ALL ON FUNCTION chegelato_private.issue_preparation_ticket() FROM PUBLIC,chegelato_reader;


REVOKE ALL ON FUNCTION chegelato_private.request_ticket_print(uuid,uuid,uuid,uuid),chegelato_private.advance_ticket(uuid,uuid,uuid,text,uuid) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.request_ticket_print(uuid,uuid,uuid,uuid),chegelato_private.advance_ticket(uuid,uuid,uuid,text,uuid) TO chegelato_reader;

COMMIT;
