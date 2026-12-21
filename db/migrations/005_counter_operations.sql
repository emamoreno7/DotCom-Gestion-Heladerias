-- Che Gelato! 005 | counter role, deferred fixed-weight flavors and pending cash cancellations.
-- Reservation is aggregate grams, not a guarantee of a particular flavor. Future stock mutations must enforce capacity.
-- Cancellation is only before preparation, for cash-only sales in original open session, after physical refund confirmed by operator. No external payment refund.
BEGIN;
ALTER TABLE public.memberships DROP CONSTRAINT memberships_role_check, ADD CONSTRAINT memberships_role_check CHECK(role IN ('owner','manager','cashier','production','stock','counter'));


ALTER TABLE public.sale_lines ADD COLUMN flavors_pending boolean NOT NULL DEFAULT false, ADD COLUMN max_flavors_snapshot integer, ADD CONSTRAINT deferred_flavors_check CHECK (NOT flavors_pending OR (measured_g IS NOT NULL AND max_flavors_snapshot IS NOT NULL AND max_flavors_snapshot BETWEEN 1 AND 20));


CREATE INDEX deferred_flavors_idx ON public.sale_lines(org_id,branch_id,sale_id) WHERE flavors_pending;


ALTER TABLE public.preparation_tickets ADD COLUMN cancelled_by uuid, ADD COLUMN cancelled_at timestamptz, ADD COLUMN cancel_reason text, ADD FOREIGN KEY(org_id,cancelled_by) REFERENCES public.memberships(org_id,user_id), DROP CONSTRAINT preparation_tickets_state_check, DROP CONSTRAINT preparation_tickets_check, DROP CONSTRAINT preparation_tickets_check1, ADD CONSTRAINT preparation_tickets_state_check CHECK(state IN ('pending','preparing','delivered','cancelled')), ADD CONSTRAINT preparation_tickets_lifecycle CHECK((state='pending' AND prepared_by IS NULL AND prepared_at IS NULL AND delivered_by IS NULL AND delivered_at IS NULL) OR (state='preparing' AND prepared_by IS NOT NULL AND prepared_at IS NOT NULL AND prepared_at>=issued_at AND delivered_by IS NULL AND delivered_at IS NULL) OR (state='delivered' AND prepared_by IS NOT NULL AND prepared_at IS NOT NULL AND prepared_at>=issued_at AND delivered_by IS NOT NULL AND delivered_at IS NOT NULL AND delivered_at>=prepared_at) OR (state='cancelled' AND prepared_by IS NULL AND prepared_at IS NULL AND delivered_by IS NULL AND delivered_at IS NULL)), ADD CONSTRAINT ticket_cancel_check CHECK((state='cancelled' AND cancelled_by IS NOT NULL AND cancelled_at IS NOT NULL AND cancelled_at>=issued_at AND cancel_reason IS NOT NULL AND length(btrim(cancel_reason))>0) OR (state<>'cancelled' AND cancelled_by IS NULL AND cancelled_at IS NULL AND cancel_reason IS NULL));


ALTER TABLE public.preparation_events DROP CONSTRAINT preparation_events_action_check, ADD CONSTRAINT preparation_events_action_check CHECK(action IN ('issued','print_requested','preparing','delivered','flavors_assigned','cancelled')), ADD COLUMN detail jsonb NOT NULL DEFAULT '{}'::jsonb CHECK(jsonb_typeof(detail)='object');


ALTER POLICY preparation_tickets_read ON public.preparation_tickets USING (chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager','production','counter']) OR (chegelato_private.has_branch(org_id,branch_id,ARRAY['cashier']) AND issued_by=chegelato_private.actor_id()));


CREATE POLICY counter_branches_read ON public.branches FOR SELECT TO chegelato_reader USING (chegelato_private.has_branch(org_id,id,ARRAY['counter']));


CREATE POLICY counter_org_read ON public.organizations FOR SELECT TO chegelato_reader USING (chegelato_private.has_org(id,ARRAY['counter']));


CREATE POLICY counter_memberships_read ON public.memberships FOR SELECT TO chegelato_reader USING(user_id=chegelato_private.actor_id() AND chegelato_private.has_org(org_id,ARRAY['counter']));


CREATE POLICY counter_access_read ON public.branch_access FOR SELECT TO chegelato_reader USING(user_id=chegelato_private.actor_id() AND chegelato_private.has_org(org_id,ARRAY['counter']));


CREATE POLICY counter_flavors_read ON public.items FOR SELECT TO chegelato_reader USING(kind='flavor' AND active AND chegelato_private.has_org(org_id,ARRAY['counter']));


CREATE FUNCTION chegelato_private.check_flavor_capacity(p_org uuid,p_branch uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE available numeric; reserved numeric; day date;
BEGIN
 SELECT (clock_timestamp() AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=p_org AND id=p_branch;
 SELECT COALESCE(sum(b.quantity),0) INTO available FROM public.stock_balances b JOIN public.stock_lots l ON (l.org_id,l.branch_id,l.item_id,l.id)=(b.org_id,b.branch_id,b.item_id,b.lot_id) JOIN public.items i ON (i.org_id,i.id)=(b.org_id,b.item_id) WHERE b.org_id=p_org AND b.branch_id=p_branch AND i.kind='flavor' AND i.active AND (l.expires_on IS NULL OR l.expires_on>=day);
 SELECT COALESCE(sum(sl.measured_g),0) INTO reserved FROM public.sale_lines sl JOIN public.sales s ON (s.org_id,s.branch_id,s.id)=(sl.org_id,sl.branch_id,sl.sale_id) WHERE sl.org_id=p_org AND sl.branch_id=p_branch AND sl.flavors_pending AND s.status IN ('draft','confirmed');
 IF reserved>available THEN RAISE EXCEPTION 'Insufficient stock for reserved flavors'; END IF;
END $$;


CREATE OR REPLACE FUNCTION chegelato_private.confirm_sale(p_org uuid,p_branch uuid,p_session uuid,p_key uuid,p_lines jsonb,p_payments jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); old public.sales%ROWTYPE; sess public.cash_sessions%ROWTYPE;
 sid uuid; lid uuid; ln jsonb; fl jsonb; pay jsonb; fmt public.sale_formats%ROWTYPE;
 price bigint; qty integer; grams bigint; discount bigint; subtotal bigint; line_grams bigint; total bigint:=0; paid bigint:=0; cash bigint:=0; amount bigint; fid uuid; method text; hash text; curr char(3);
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager','cashier']);
 IF p_key IS NULL OR p_lines IS NULL OR p_payments IS NULL OR jsonb_typeof(p_lines)<>'array' OR jsonb_typeof(p_payments)<>'array' THEN RAISE EXCEPTION 'Invalid sale payload'; END IF;
 IF jsonb_array_length(p_lines) NOT BETWEEN 1 AND 100 OR jsonb_array_length(p_payments)>20 THEN RAISE EXCEPTION 'Invalid sale size'; END IF;
 hash:=encode(sha256(convert_to(jsonb_build_array(p_branch,p_session,a,p_lines,p_payments)::text,'UTF8')),'hex');
 SELECT * INTO old FROM public.sales WHERE org_id=p_org AND idempotency_key=p_key;
 IF FOUND THEN
  IF old.request_hash<>hash OR old.status<>'confirmed' THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;
  RETURN old.id;
 END IF;
 SELECT * INTO sess FROM public.cash_sessions WHERE org_id=p_org AND branch_id=p_branch AND id=p_session FOR UPDATE;
 IF NOT FOUND OR sess.closed_at IS NOT NULL THEN RAISE EXCEPTION 'Cash session not open'; END IF;
 IF sess.opened_by<>a AND NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Forbidden session' USING ERRCODE='42501'; END IF;
 SELECT currency INTO curr FROM public.organizations WHERE id=p_org;
 INSERT INTO public.sales(org_id,branch_id,session_id,cashier_id,idempotency_key,request_hash,currency,total_minor)
 VALUES(p_org,p_branch,p_session,a,p_key,hash,curr,0) RETURNING id INTO sid;
 FOR ln IN SELECT value FROM jsonb_array_elements(p_lines) LOOP
  IF jsonb_typeof(ln)<>'object' THEN RAISE EXCEPTION 'Invalid line'; END IF;
  qty:=(ln->>'units')::integer; grams:=(ln->>'grams')::bigint; discount:=COALESCE((ln->>'discount_minor')::bigint,0);
  IF qty IS NULL OR qty NOT BETWEEN 1 AND 10000 OR discount<0 THEN RAISE EXCEPTION 'Invalid quantity or discount'; END IF;
  IF discount>0 AND NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Discount requires manager' USING ERRCODE='42501'; END IF;
  SELECT * INTO fmt FROM public.sale_formats WHERE org_id=p_org AND id=(ln->>'format_id')::uuid AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invalid format'; END IF;
  SELECT price_minor INTO price FROM public.branch_prices WHERE org_id=p_org AND branch_id=p_branch AND format_id=fmt.id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Missing price'; END IF;
  IF fmt.kind='fixed_weight' THEN
   IF grams IS NOT NULL AND grams<>fmt.target_g::bigint*qty THEN RAISE EXCEPTION 'Incorrect fixed weight'; END IF;
   grams:=fmt.target_g::bigint*qty; subtotal:=price*qty;
  ELSIF fmt.kind='variable_weight' THEN
   IF qty<>1 OR grams IS NULL OR grams NOT BETWEEN 1 AND 10000000 THEN RAISE EXCEPTION 'Invalid variable weight'; END IF;
   subtotal:=round(price::numeric*grams/1000)::bigint;
  ELSE
   IF grams IS NOT NULL OR COALESCE(ln->'flavors','[]'::jsonb)<>'[]'::jsonb THEN RAISE EXCEPTION 'Unexpected weight or flavors'; END IF;
   PERFORM 1 FROM public.items WHERE org_id=p_org AND id=fmt.retail_item_id AND active AND kind='retail' AND base_unit='ea';
   IF NOT FOUND THEN RAISE EXCEPTION 'Invalid retail item'; END IF;
   subtotal:=price*qty;
  END IF;
  IF discount>subtotal THEN RAISE EXCEPTION 'Discount exceeds subtotal'; END IF;
  INSERT INTO public.sale_lines(org_id,branch_id,sale_id,format_id,format_name,units,measured_g,unit_price_minor,subtotal_minor,discount_minor)
  VALUES(p_org,p_branch,sid,fmt.id,fmt.name,qty,grams,price,subtotal,discount) RETURNING id INTO lid;
  IF COALESCE((ln->>'choose_at_counter')::boolean,false) THEN
   IF fmt.kind<>'fixed_weight' OR COALESCE(ln->'flavors','[]'::jsonb)<>'[]'::jsonb THEN RAISE EXCEPTION 'Deferred flavors require fixed weight and no selected flavors'; END IF;
   UPDATE public.sale_lines SET flavors_pending=true,max_flavors_snapshot=fmt.max_flavors WHERE (org_id,branch_id,sale_id,id)=(p_org,p_branch,sid,lid);
   total:=total+subtotal-discount; CONTINUE;
  END IF;
  IF fmt.kind='unit' THEN
   PERFORM chegelato_private.consume_for_sale(p_org,p_branch,fmt.retail_item_id,qty,sid);
  ELSE
   IF ln->'flavors' IS NULL OR jsonb_typeof(ln->'flavors')<>'array' THEN RAISE EXCEPTION 'Flavors required'; END IF;
   IF jsonb_array_length(ln->'flavors') NOT BETWEEN 1 AND fmt.max_flavors THEN RAISE EXCEPTION 'Invalid flavor count'; END IF;
   line_grams:=0;
   FOR fl IN SELECT value FROM jsonb_array_elements(ln->'flavors') LOOP
    fid:=(fl->>'item_id')::uuid; amount:=(fl->>'grams')::bigint;
    IF amount IS NULL OR amount<=0 THEN RAISE EXCEPTION 'Invalid flavor quantity'; END IF;
    PERFORM 1 FROM public.items WHERE org_id=p_org AND id=fid AND active AND kind='flavor';
    IF NOT FOUND THEN RAISE EXCEPTION 'Invalid flavor'; END IF;
    INSERT INTO public.sale_flavors(org_id,branch_id,sale_id,line_id,flavor_id,grams,measured) VALUES(p_org,p_branch,sid,lid,fid,amount,COALESCE((fl->>'measured')::boolean,false));
    line_grams:=line_grams+amount;
    PERFORM chegelato_private.consume_for_sale(p_org,p_branch,fid,amount,sid);
   END LOOP;
   IF line_grams<>grams THEN RAISE EXCEPTION 'Flavor grams do not match format'; END IF;
  END IF;
  total:=total+subtotal-discount;
 END LOOP;
 FOR pay IN SELECT value FROM jsonb_array_elements(p_payments) LOOP
  method:=pay->>'method'; amount:=(pay->>'amount_minor')::bigint;
  IF method IS NULL OR method NOT IN ('cash','card','transfer','qr','other') OR amount IS NULL OR amount<=0 THEN RAISE EXCEPTION 'Invalid payment'; END IF;
  INSERT INTO public.payments(org_id,branch_id,sale_id,method,amount_minor,external_reference) VALUES(p_org,p_branch,sid,method,amount,pay->>'external_reference');
  paid:=paid+amount; IF method='cash' THEN cash:=cash+amount; END IF;
 END LOOP;
 IF paid<>total THEN RAISE EXCEPTION 'Payments do not match sale'; END IF;
 PERFORM chegelato_private.check_flavor_capacity(p_org,p_branch);
 IF cash>0 THEN
  INSERT INTO public.cash_movements(org_id,branch_id,session_id,actor_id,kind,delta_minor,reason,idempotency_key) VALUES(p_org,p_branch,p_session,a,'sale',cash,'Sale '||sid,gen_random_uuid());
 END IF;
 UPDATE public.sales SET status='confirmed',total_minor=total WHERE org_id=p_org AND branch_id=p_branch AND id=sid;
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'sale.confirm','sale',sid,jsonb_build_object('total_minor',total));
 RETURN sid;
END $$;


CREATE OR REPLACE FUNCTION chegelato_private.issue_preparation_ticket() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE day date; num bigint; ticket uuid; items jsonb;
BEGIN
 IF NEW.status<>'confirmed' OR OLD.status='confirmed' THEN RETURN NEW; END IF;
 IF OLD.status<>'draft' THEN RAISE EXCEPTION 'Invalid ticket issue transition'; END IF;
 PERFORM 1 FROM public.branches WHERE org_id=NEW.org_id AND id=NEW.branch_id FOR UPDATE;
 SELECT (NEW.occurred_at AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=NEW.org_id AND id=NEW.branch_id;
 SELECT COALESCE(max(order_number),0)+1 INTO num FROM public.preparation_tickets WHERE org_id=NEW.org_id AND branch_id=NEW.branch_id AND business_date=day;
 SELECT jsonb_agg(jsonb_build_object('line_id',sl.id,'format',sl.format_name,'units',sl.units,'grams',sl.measured_g,'choose_at_counter',sl.flavors_pending,'max_flavors',sl.max_flavors_snapshot,'flavors',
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


CREATE OR REPLACE FUNCTION chegelato_private.advance_ticket(p_org uuid,p_branch uuid,p_token uuid,p_action text,p_key uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); t public.preparation_tickets%ROWTYPE; e public.preparation_events%ROWTYPE; ts timestamptz;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager','production','counter']);
 IF p_key IS NULL OR p_action IS NULL OR p_action NOT IN ('preparing','delivered') THEN RAISE EXCEPTION 'Invalid transition'; END IF;
 SELECT * INTO t FROM public.preparation_tickets WHERE (org_id,branch_id,scan_token)=(p_org,p_branch,p_token) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found'; END IF;
 SELECT * INTO e FROM public.preparation_events WHERE org_id=p_org AND request_key=p_key;
 IF FOUND THEN
  IF (e.branch_id,e.ticket_id,e.actor_id,e.action) IS DISTINCT FROM (p_branch,t.id,a,p_action) THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;
  RETURN jsonb_build_object('ticket_id',t.id,'state',t.state,'replayed',true);
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.sales s WHERE (s.org_id,s.branch_id,s.id)=(p_org,p_branch,t.sale_id) AND s.status='confirmed') THEN RAISE EXCEPTION 'Sale not confirmed'; END IF;
 IF EXISTS(SELECT 1 FROM public.sale_lines sl WHERE (sl.org_id,sl.branch_id,sl.sale_id)=(p_org,p_branch,t.sale_id) AND sl.flavors_pending) THEN RAISE EXCEPTION 'Choose flavors before preparation'; END IF;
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


CREATE FUNCTION chegelato_private.assign_ticket_flavors(p_org uuid,p_branch uuid,p_token uuid,p_line uuid,p_flavors jsonb,p_key uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); t public.preparation_tickets%ROWTYPE; ln public.sale_lines%ROWTYPE; e public.preparation_events%ROWTYPE; fl jsonb; fid uuid; grams bigint; total bigint:=0; h text; snapshot jsonb;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager','production','counter']);
 IF p_key IS NULL OR p_line IS NULL OR p_flavors IS NULL OR jsonb_typeof(p_flavors)<>'array' THEN RAISE EXCEPTION 'Invalid assignment'; END IF;
 h:=encode(sha256(convert_to(jsonb_build_array(p_line,p_flavors)::text,'UTF8')),'hex');
 SELECT * INTO t FROM public.preparation_tickets WHERE (org_id,branch_id,scan_token)=(p_org,p_branch,p_token) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found'; END IF;
 SELECT * INTO e FROM public.preparation_events WHERE org_id=p_org AND request_key=p_key;
 IF FOUND THEN
 IF (e.branch_id,e.ticket_id,e.actor_id,e.action,e.detail->>'hash') IS DISTINCT FROM (p_branch,t.id,a,'flavors_assigned'::text,h) THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;
 RETURN jsonb_build_object('ticket_id',t.id,'line_id',p_line,'replayed',true);
 END IF;
 IF t.state<>'pending' OR NOT EXISTS(SELECT 1 FROM public.sales WHERE (org_id,branch_id,id)=(p_org,p_branch,t.sale_id) AND status='confirmed') THEN RAISE EXCEPTION 'Ticket not pending'; END IF;
 SELECT * INTO ln FROM public.sale_lines WHERE (org_id,branch_id,sale_id,id)=(p_org,p_branch,t.sale_id,p_line);
 IF NOT FOUND OR NOT ln.flavors_pending THEN RAISE EXCEPTION 'Line not awaiting flavors'; END IF;
 IF jsonb_array_length(p_flavors) NOT BETWEEN 1 AND ln.max_flavors_snapshot THEN RAISE EXCEPTION 'Invalid flavor count'; END IF;
 FOR fl IN SELECT value FROM jsonb_array_elements(p_flavors) LOOP
 fid:=(fl->>'item_id')::uuid; grams:=(fl->>'grams')::bigint;
 IF grams IS NULL OR grams<=0 THEN RAISE EXCEPTION 'Invalid flavor quantity'; END IF;
 PERFORM 1 FROM public.items WHERE org_id=p_org AND id=fid AND active AND kind='flavor';
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid flavor'; END IF;
 INSERT INTO public.sale_flavors(org_id,branch_id,sale_id,line_id,flavor_id,grams,measured) VALUES(p_org,p_branch,t.sale_id,p_line,fid,grams,COALESCE((fl->>'measured')::boolean,false));
 PERFORM chegelato_private.consume_for_sale(p_org,p_branch,fid,grams,t.sale_id);
 total:=total+grams;
 END LOOP;
 IF total<>ln.measured_g THEN RAISE EXCEPTION 'Flavor grams do not match format'; END IF;
 UPDATE public.sale_lines SET flavors_pending=false WHERE (org_id,branch_id,sale_id,id)=(p_org,p_branch,t.sale_id,p_line);
 PERFORM chegelato_private.check_flavor_capacity(p_org,p_branch);
 SELECT jsonb_agg(jsonb_build_object('name',i.name,'grams',sf.grams,'measured',sf.measured) ORDER BY sf.flavor_id) INTO snapshot FROM public.sale_flavors sf JOIN public.items i ON (i.org_id,i.id)=(sf.org_id,sf.flavor_id) WHERE (sf.org_id,sf.branch_id,sf.sale_id,sf.line_id)=(p_org,p_branch,t.sale_id,p_line);
 UPDATE public.preparation_tickets SET payload=(SELECT jsonb_agg(CASE WHEN el->>'line_id'=p_line::text THEN el||jsonb_build_object('choose_at_counter',false,'flavors',snapshot) ELSE el END ORDER BY ord) FROM jsonb_array_elements(t.payload) WITH ORDINALITY AS a(el,ord)) WHERE (org_id,branch_id,id)=(p_org,p_branch,t.id);
 INSERT INTO public.preparation_events(org_id,branch_id,ticket_id,actor_id,action,request_key,detail) VALUES(p_org,p_branch,t.id,a,'flavors_assigned',p_key,jsonb_build_object('hash',h,'line_id',p_line,'flavors',snapshot));
 RETURN jsonb_build_object('ticket_id',t.id,'line_id',p_line,'replayed',false);
END $$;


CREATE FUNCTION chegelato_private.cancel_pending_cash_sale(p_org uuid,p_branch uuid,p_token uuid,p_reason text,p_key uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); t public.preparation_tickets%ROWTYPE; s public.sales%ROWTYPE; e public.preparation_events%ROWTYPE; r record; expected numeric; cash bigint;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 IF p_key IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Cancellation reason required'; END IF;
 SELECT * INTO t FROM public.preparation_tickets WHERE (org_id,branch_id,scan_token)=(p_org,p_branch,p_token) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Ticket not found'; END IF;
 SELECT * INTO e FROM public.preparation_events WHERE org_id=p_org AND request_key=p_key;
 IF FOUND THEN
 IF (e.branch_id,e.ticket_id,e.actor_id,e.action,e.detail->>'reason') IS DISTINCT FROM (p_branch,t.id,a,'cancelled'::text,p_reason) THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;
 RETURN jsonb_build_object('ticket_id',t.id,'state','cancelled','replayed',true);
 END IF;
 IF t.state<>'pending' THEN RAISE EXCEPTION 'Only pending tickets may be cancelled'; END IF;
 SELECT * INTO s FROM public.sales WHERE (org_id,branch_id,id)=(p_org,p_branch,t.sale_id) FOR UPDATE;
 IF NOT FOUND OR s.status<>'confirmed' THEN RAISE EXCEPTION 'Sale not confirmed'; END IF;
 IF EXISTS(SELECT 1 FROM public.payments WHERE (org_id,branch_id,sale_id)=(p_org,p_branch,s.id) AND method<>'cash') THEN RAISE EXCEPTION 'External payment refund workflow required'; END IF;
 PERFORM 1 FROM public.cash_sessions WHERE (org_id,branch_id,id)=(p_org,p_branch,s.session_id) AND closed_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Original cash session closed'; END IF;
 SELECT COALESCE(sum(amount_minor),0) INTO cash FROM public.payments WHERE (org_id,branch_id,sale_id)=(p_org,p_branch,s.id);
 SELECT cs.opening_minor+COALESCE((SELECT sum(delta_minor) FROM public.cash_movements m WHERE (m.org_id,m.branch_id,m.session_id)=(p_org,p_branch,s.session_id)),0) INTO expected FROM public.cash_sessions cs WHERE (cs.org_id,cs.branch_id,cs.id)=(p_org,p_branch,s.session_id);
 IF cash<>s.total_minor OR expected<cash THEN RAISE EXCEPTION 'Cash refund not available'; END IF;
 FOR r IN SELECT item_id,lot_id,-sum(delta)::bigint AS quantity FROM public.stock_movements WHERE (org_id,branch_id,sale_id)=(p_org,p_branch,s.id) AND kind='sale' GROUP BY item_id,lot_id LOOP
 UPDATE public.stock_balances SET quantity=quantity+r.quantity WHERE (org_id,branch_id,item_id,lot_id)=(p_org,p_branch,r.item_id,r.lot_id);
 IF NOT FOUND THEN RAISE EXCEPTION 'Missing original lot balance'; END IF;
 INSERT INTO public.stock_movements(org_id,branch_id,item_id,lot_id,actor_id,kind,delta,sale_id,idempotency_key,reason) VALUES(p_org,p_branch,r.item_id,r.lot_id,a,'return',r.quantity,s.id,gen_random_uuid(),p_reason);
 END LOOP;
 IF cash>0 THEN INSERT INTO public.cash_movements(org_id,branch_id,session_id,actor_id,kind,delta_minor,reason,idempotency_key) VALUES(p_org,p_branch,s.session_id,a,'refund',-cash,'Cancellation '||s.id,gen_random_uuid()); END IF;
 UPDATE public.sales SET status='voided' WHERE (org_id,branch_id,id)=(p_org,p_branch,s.id);
 UPDATE public.preparation_tickets SET state='cancelled',cancelled_by=a,cancelled_at=clock_timestamp(),cancel_reason=p_reason WHERE (org_id,branch_id,id)=(p_org,p_branch,t.id);
 INSERT INTO public.preparation_events(org_id,branch_id,ticket_id,actor_id,action,request_key,detail) VALUES(p_org,p_branch,t.id,a,'cancelled',p_key,jsonb_build_object('reason',p_reason,'refund_minor',cash));
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'sale.cancel_cash','sale',s.id,jsonb_build_object('reason',p_reason,'refund_minor',cash));
 RETURN jsonb_build_object('ticket_id',t.id,'state','cancelled','replayed',false);
END $$;


CREATE OR REPLACE FUNCTION chegelato_private.daily_ticket_control(p_org uuid,p_branch uuid,p_date date) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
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
 RETURN out_data||jsonb_build_object('business_date',p_date,'print_requests',prints,'reprint_requests',reprints,
 'cancelled_orders',(SELECT count(*) FROM public.preparation_tickets WHERE org_id=p_org AND branch_id=p_branch AND business_date=p_date AND state='cancelled'),
 'cancelled_minor',(SELECT COALESCE(sum(s.total_minor),0) FROM public.sales s JOIN public.preparation_tickets t ON (t.org_id,t.branch_id,t.sale_id)=(s.org_id,s.branch_id,s.id) WHERE s.org_id=p_org AND s.branch_id=p_branch AND t.business_date=p_date AND t.state='cancelled'));
END $$;


REVOKE ALL ON FUNCTION chegelato_private.check_flavor_capacity(uuid,uuid),chegelato_private.assign_ticket_flavors(uuid,uuid,uuid,uuid,jsonb,uuid),chegelato_private.cancel_pending_cash_sale(uuid,uuid,uuid,text,uuid) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.assign_ticket_flavors(uuid,uuid,uuid,uuid,jsonb,uuid),chegelato_private.cancel_pending_cash_sale(uuid,uuid,uuid,text,uuid) TO chegelato_reader;
COMMIT;
