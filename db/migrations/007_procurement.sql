-- Che Gelato! | purchase orders, costed receipts and procurement reconciliation.
-- Orders are commitments, not invoices, payables or payment authorizations.
-- Agreed total cost in minor units allocated cumulatively across receipts; price changes require a new order.
-- Food lots require expiry. Multiple lots per line permitted. No automatic supplier payments.
BEGIN;
CREATE TABLE public.suppliers (
 org_id uuid NOT NULL REFERENCES public.organizations(id), id uuid NOT NULL, name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 160),
 tax_id text, contact_name text, phone text, email text, active boolean NOT NULL DEFAULT true,
 created_by uuid NOT NULL, created_at timestamptz NOT NULL DEFAULT clock_timestamp(), request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 PRIMARY KEY(org_id,id), UNIQUE(org_id,tax_id), FOREIGN KEY(org_id,created_by) REFERENCES public.memberships(org_id,user_id)
);


CREATE TABLE public.purchase_orders (
 org_id uuid NOT NULL,branch_id uuid NOT NULL,id uuid NOT NULL,supplier_id uuid NOT NULL,
 order_number bigint NOT NULL CHECK(order_number>0), currency char(3) NOT NULL,
 status text NOT NULL DEFAULT 'open' CHECK(status IN ('open','partial','received','cancelled','closed_partial')),
 created_by uuid NOT NULL,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),expected_on date,
 request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 closed_at timestamptz,closed_by uuid,close_reason text,close_key uuid,
 PRIMARY KEY(org_id,branch_id,id), UNIQUE(org_id,branch_id,order_number), UNIQUE(org_id,close_key),
 FOREIGN KEY(org_id,branch_id) REFERENCES public.branches(org_id,id),
 FOREIGN KEY(org_id,supplier_id) REFERENCES public.suppliers(org_id,id),
 FOREIGN KEY(org_id,created_by) REFERENCES public.memberships(org_id,user_id),
 FOREIGN KEY(org_id,closed_by) REFERENCES public.memberships(org_id,user_id),
 CHECK((status IN ('cancelled','closed_partial') AND closed_at IS NOT NULL AND closed_by IS NOT NULL AND close_key IS NOT NULL AND close_reason IS NOT NULL AND length(btrim(close_reason))>0) OR (status NOT IN ('cancelled','closed_partial') AND closed_at IS NULL AND closed_by IS NULL AND close_key IS NULL AND close_reason IS NULL))
);


CREATE TABLE public.purchase_order_lines (
 org_id uuid NOT NULL,branch_id uuid NOT NULL,order_id uuid NOT NULL,item_id uuid NOT NULL,
 item_name text NOT NULL,base_unit text NOT NULL CHECK(base_unit IN ('g','ml','ea')),
 ordered_qty bigint NOT NULL CHECK(ordered_qty>0), ordered_cost_minor bigint NOT NULL CHECK(ordered_cost_minor>=0),
 received_qty bigint NOT NULL DEFAULT 0 CHECK(received_qty>=0 AND received_qty<=ordered_qty),
 received_cost_minor bigint NOT NULL DEFAULT 0 CHECK(received_cost_minor>=0 AND received_cost_minor<=ordered_cost_minor),
 PRIMARY KEY(org_id,branch_id,order_id,item_id),
 FOREIGN KEY(org_id,branch_id,order_id) REFERENCES public.purchase_orders(org_id,branch_id,id),
 FOREIGN KEY(org_id,item_id) REFERENCES public.items(org_id,id),
 CHECK(received_qty<>ordered_qty OR received_cost_minor=ordered_cost_minor)
);


CREATE TABLE public.purchase_receipts (
 org_id uuid NOT NULL,branch_id uuid NOT NULL,id uuid NOT NULL,order_id uuid NOT NULL,document_ref text NOT NULL CHECK(length(btrim(document_ref)) BETWEEN 1 AND 160),
 received_by uuid NOT NULL,received_at timestamptz NOT NULL DEFAULT clock_timestamp(),request_hash text NOT NULL CHECK(request_hash ~ '^[0-9a-f]{64}$'),
 PRIMARY KEY(org_id,branch_id,id), UNIQUE(org_id,branch_id,order_id,document_ref), UNIQUE(org_id,branch_id,id,order_id),
 FOREIGN KEY(org_id,branch_id,order_id) REFERENCES public.purchase_orders(org_id,branch_id,id),
 FOREIGN KEY(org_id,received_by) REFERENCES public.memberships(org_id,user_id)
);


CREATE TABLE public.purchase_receipt_lines (
 org_id uuid NOT NULL,branch_id uuid NOT NULL,receipt_id uuid NOT NULL,order_id uuid NOT NULL,item_id uuid NOT NULL,lot_id uuid NOT NULL,
 supplier_lot_code text NOT NULL CHECK(length(btrim(supplier_lot_code)) BETWEEN 1 AND 120),
 quantity bigint NOT NULL CHECK(quantity>0),cost_minor bigint NOT NULL CHECK(cost_minor>=0),
 PRIMARY KEY(org_id,branch_id,receipt_id,item_id,lot_id), UNIQUE(org_id,branch_id,item_id,lot_id),
 FOREIGN KEY(org_id,branch_id,receipt_id,order_id) REFERENCES public.purchase_receipts(org_id,branch_id,id,order_id),
 FOREIGN KEY(org_id,branch_id,order_id,item_id) REFERENCES public.purchase_order_lines(org_id,branch_id,order_id,item_id),
 FOREIGN KEY(org_id,branch_id,item_id,lot_id) REFERENCES public.stock_lots(org_id,branch_id,item_id,id)
);


CREATE INDEX purchase_order_status_idx ON public.purchase_orders(org_id,branch_id,status,expected_on);


CREATE INDEX purchase_receipt_order_idx ON public.purchase_receipts(org_id,branch_id,order_id);


CREATE INDEX purchase_supplier_idx ON public.purchase_orders(org_id,supplier_id,created_at);


CREATE FUNCTION chegelato_private.create_supplier(p_org uuid,p_id uuid,p_name text,p_tax_id text,p_contact text,p_phone text,p_email text) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); h text; old public.suppliers%ROWTYPE;
BEGIN
 IF NOT chegelato_private.has_org(p_org,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501'; END IF;
 IF p_id IS NULL OR p_name IS NULL OR length(btrim(p_name)) NOT BETWEEN 1 AND 160 THEN RAISE EXCEPTION 'Invalid supplier'; END IF;
 PERFORM 1 FROM public.organizations WHERE id=p_org FOR UPDATE;
 h:=encode(sha256(convert_to(jsonb_build_array(a,p_name,p_tax_id,p_contact,p_phone,p_email)::text,'UTF8')),'hex');
 SELECT * INTO old FROM public.suppliers WHERE org_id=p_org AND id=p_id;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM h THEN RAISE EXCEPTION 'Idempotency conflict'; END IF; RETURN p_id; END IF;
 INSERT INTO public.suppliers(org_id,id,name,tax_id,contact_name,phone,email,created_by,request_hash)
 VALUES(p_org,p_id,btrim(p_name),NULLIF(btrim(p_tax_id),''),p_contact,p_phone,p_email,a,h);
 INSERT INTO public.audit_events(org_id,actor_id,action,entity_type,entity_id) VALUES(p_org,a,'supplier.create','supplier',p_id);
 RETURN p_id;
END $$;


CREATE FUNCTION chegelato_private.open_purchase_order(p_org uuid,p_branch uuid,p_id uuid,p_supplier uuid,p_expected date,p_lines jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); h text; old public.purchase_orders%ROWTYPE; line jsonb; item public.items%ROWTYPE; qty bigint; cost bigint; num bigint; curr char(3);
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 IF p_id IS NULL OR p_lines IS NULL OR jsonb_typeof(p_lines)<>'array' THEN RAISE EXCEPTION 'Invalid order'; END IF;
 IF jsonb_array_length(p_lines) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Invalid order line count'; END IF;
 h:=encode(sha256(convert_to(jsonb_build_array(a,p_supplier,p_expected,p_lines)::text,'UTF8')),'hex');
 SELECT * INTO old FROM public.purchase_orders WHERE (org_id,branch_id,id)=(p_org,p_branch,p_id);
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM h THEN RAISE EXCEPTION 'Idempotency conflict'; END IF; RETURN p_id; END IF;
 PERFORM 1 FROM public.suppliers WHERE org_id=p_org AND id=p_supplier AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid supplier'; END IF;
 SELECT currency INTO curr FROM public.organizations WHERE id=p_org;
 SELECT COALESCE(max(order_number),0)+1 INTO num FROM public.purchase_orders WHERE org_id=p_org AND branch_id=p_branch;
 INSERT INTO public.purchase_orders(org_id,branch_id,id,supplier_id,order_number,currency,created_by,expected_on,request_hash)
 VALUES(p_org,p_branch,p_id,p_supplier,num,curr,a,p_expected,h);
 FOR line IN SELECT value FROM jsonb_array_elements(p_lines) LOOP
 qty:=(line->>'quantity')::bigint; cost:=(line->>'total_cost_minor')::bigint;
 IF qty IS NULL OR qty<=0 OR cost IS NULL OR cost<0 OR cost>=1000000000000000000 THEN RAISE EXCEPTION 'Invalid ordered quantity or cost'; END IF;
 SELECT * INTO item FROM public.items WHERE org_id=p_org AND id=(line->>'item_id')::uuid AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid item'; END IF;
 INSERT INTO public.purchase_order_lines(org_id,branch_id,order_id,item_id,item_name,base_unit,ordered_qty,ordered_cost_minor) VALUES(p_org,p_branch,p_id,item.id,item.name,item.base_unit,qty,cost);
 END LOOP;
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'purchase.open','purchase_order',p_id,jsonb_build_object('order_number',num));
 RETURN p_id;
END $$;


CREATE FUNCTION chegelato_private.receive_purchase(p_org uuid,p_branch uuid,p_order uuid,p_receipt uuid,p_document text,p_lines jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); h text; old public.purchase_receipts%ROWTYPE; po public.purchase_orders%ROWTYPE; ol public.purchase_order_lines%ROWTYPE; line jsonb; item uuid; lot uuid; qty bigint; cost bigint; cumulative bigint; supplier_code text; expiry date; day date;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 IF p_receipt IS NULL OR p_document IS NULL OR length(btrim(p_document)) NOT BETWEEN 1 AND 160 OR p_lines IS NULL OR jsonb_typeof(p_lines)<>'array' THEN RAISE EXCEPTION 'Invalid receipt'; END IF;
 IF jsonb_array_length(p_lines) NOT BETWEEN 1 AND 200 THEN RAISE EXCEPTION 'Invalid receipt line count'; END IF;
 h:=encode(sha256(convert_to(jsonb_build_array(a,p_order,p_document,p_lines)::text,'UTF8')),'hex');
 SELECT * INTO old FROM public.purchase_receipts WHERE (org_id,branch_id,id)=(p_org,p_branch,p_receipt);
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM h THEN RAISE EXCEPTION 'Idempotency conflict'; END IF; RETURN p_receipt; END IF;
 SELECT * INTO po FROM public.purchase_orders WHERE (org_id,branch_id,id)=(p_org,p_branch,p_order) FOR UPDATE;
 IF NOT FOUND OR po.status NOT IN ('open','partial') THEN RAISE EXCEPTION 'Order not receivable'; END IF;
 SELECT (clock_timestamp() AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=p_org AND id=p_branch;
 INSERT INTO public.purchase_receipts(org_id,branch_id,id,order_id,document_ref,received_by,request_hash) VALUES(p_org,p_branch,p_receipt,p_order,btrim(p_document),a,h);
 FOR line IN SELECT value FROM jsonb_array_elements(p_lines) LOOP
 item:=(line->>'item_id')::uuid; lot:=(line->>'lot_id')::uuid; qty:=(line->>'quantity')::bigint; supplier_code:=btrim(line->>'supplier_lot_code'); expiry:=(line->>'expires_on')::date;
 IF lot IS NULL OR qty IS NULL OR qty<=0 OR supplier_code IS NULL OR length(supplier_code) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Invalid lot receipt'; END IF;
 IF expiry IS NOT NULL AND expiry<day THEN RAISE EXCEPTION 'Expired purchase lot'; END IF;
 SELECT * INTO ol FROM public.purchase_order_lines WHERE (org_id,branch_id,order_id,item_id)=(p_org,p_branch,p_order,item) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Item not ordered'; END IF;
 IF qty>ol.ordered_qty-ol.received_qty THEN RAISE EXCEPTION 'Receipt exceeds order'; END IF;
 IF EXISTS(SELECT 1 FROM public.items i WHERE i.org_id=p_org AND i.id=item AND i.kind IN ('ingredient','flavor')) AND expiry IS NULL THEN RAISE EXCEPTION 'Food lot expiry required'; END IF;
 cumulative:=round(ol.ordered_cost_minor::numeric*(ol.received_qty+qty)/ol.ordered_qty)::bigint; cost:=cumulative-ol.received_cost_minor;
 PERFORM chegelato_private.receive_costed_lot(p_org,p_branch,item,lot,'PO-'||lot::text,expiry,qty,cost,gen_random_uuid());
 INSERT INTO public.purchase_receipt_lines(org_id,branch_id,receipt_id,order_id,item_id,lot_id,supplier_lot_code,quantity,cost_minor)
 VALUES(p_org,p_branch,p_receipt,p_order,item,lot,supplier_code,qty,cost);
 UPDATE public.purchase_order_lines SET received_qty=received_qty+qty,received_cost_minor=cumulative WHERE (org_id,branch_id,order_id,item_id)=(p_org,p_branch,p_order,item);
 END LOOP;
 UPDATE public.purchase_orders SET status=CASE WHEN EXISTS(SELECT 1 FROM public.purchase_order_lines WHERE (org_id,branch_id,order_id)=(p_org,p_branch,p_order) AND received_qty<ordered_qty) THEN 'partial' ELSE 'received' END WHERE (org_id,branch_id,id)=(p_org,p_branch,p_order);
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'purchase.receive','purchase_receipt',p_receipt,jsonb_build_object('order_id',p_order,'document_ref',btrim(p_document)));
 RETURN p_receipt;
END $$;


CREATE FUNCTION chegelato_private.close_purchase_balance(p_org uuid,p_branch uuid,p_order uuid,p_reason text,p_key uuid) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); po public.purchase_orders%ROWTYPE; target text;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 IF p_key IS NULL OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Closure reason required'; END IF;
 SELECT * INTO po FROM public.purchase_orders WHERE (org_id,branch_id,id)=(p_org,p_branch,p_order) FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
 IF po.status IN ('cancelled','closed_partial') THEN
 IF (po.close_key,po.close_reason,po.closed_by) IS DISTINCT FROM (p_key,p_reason,a) THEN RAISE EXCEPTION 'Idempotency conflict'; END IF; RETURN po.status; END IF;
 IF po.status NOT IN ('open','partial') THEN RAISE EXCEPTION 'Order already completed'; END IF;
 target:=CASE WHEN po.status='partial' THEN 'closed_partial' ELSE 'cancelled' END;
 UPDATE public.purchase_orders SET status=target,closed_at=clock_timestamp(),closed_by=a,close_reason=p_reason,close_key=p_key WHERE (org_id,branch_id,id)=(p_org,p_branch,p_order);
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'purchase.close_balance','purchase_order',p_order,jsonb_build_object('reason',p_reason,'status',target));
 RETURN target;
END $$;


CREATE FUNCTION chegelato_private.purchase_summary(p_org uuid,p_branch uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE result jsonb;
BEGIN
 IF NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501'; END IF;
 SELECT jsonb_build_object('open_orders',count(*) FILTER(WHERE status='open'),'partial_orders',count(*) FILTER(WHERE status='partial'),'received_orders',count(*) FILTER(WHERE status='received'),'cancelled_orders',count(*) FILTER(WHERE status='cancelled'),'closed_partial_orders',count(*) FILTER(WHERE status='closed_partial'),
 'received_cost_minor',COALESCE(sum(received_cost),0),'outstanding_order_cost_minor',COALESCE(sum(ordered_cost-received_cost) FILTER(WHERE status IN ('open','partial')),0))
 INTO result FROM (SELECT po.status,sum(l.ordered_cost_minor) ordered_cost,sum(l.received_cost_minor) received_cost FROM public.purchase_orders po JOIN public.purchase_order_lines l ON (l.org_id,l.branch_id,l.order_id)=(po.org_id,po.branch_id,po.id) WHERE po.org_id=p_org AND po.branch_id=p_branch GROUP BY po.id,po.status) s;
 RETURN result;
END $$;


ALTER TABLE public.suppliers ENABLE ROW LEVEL SECURITY;


REVOKE ALL ON public.suppliers FROM PUBLIC,chegelato_reader;


GRANT SELECT ON public.suppliers TO chegelato_reader;


CREATE POLICY suppliers_read ON public.suppliers FOR SELECT TO chegelato_reader USING(chegelato_private.has_org(org_id,ARRAY['owner','manager']));


ALTER TABLE public.purchase_orders ENABLE ROW LEVEL SECURITY;


REVOKE ALL ON public.purchase_orders FROM PUBLIC,chegelato_reader;


GRANT SELECT ON public.purchase_orders TO chegelato_reader;


CREATE POLICY purchase_orders_read ON public.purchase_orders FOR SELECT TO chegelato_reader USING(chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']));


ALTER TABLE public.purchase_order_lines ENABLE ROW LEVEL SECURITY;


REVOKE ALL ON public.purchase_order_lines FROM PUBLIC,chegelato_reader;


GRANT SELECT ON public.purchase_order_lines TO chegelato_reader;


CREATE POLICY purchase_order_lines_read ON public.purchase_order_lines FOR SELECT TO chegelato_reader USING(chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']));


ALTER TABLE public.purchase_receipts ENABLE ROW LEVEL SECURITY;


REVOKE ALL ON public.purchase_receipts FROM PUBLIC,chegelato_reader;


GRANT SELECT ON public.purchase_receipts TO chegelato_reader;


CREATE POLICY purchase_receipts_read ON public.purchase_receipts FOR SELECT TO chegelato_reader USING(chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']));


ALTER TABLE public.purchase_receipt_lines ENABLE ROW LEVEL SECURITY;


REVOKE ALL ON public.purchase_receipt_lines FROM PUBLIC,chegelato_reader;


GRANT SELECT ON public.purchase_receipt_lines TO chegelato_reader;


CREATE POLICY purchase_receipt_lines_read ON public.purchase_receipt_lines FOR SELECT TO chegelato_reader USING(chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']));


REVOKE ALL ON FUNCTION chegelato_private.create_supplier(uuid,uuid,text,text,text,text,text) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.create_supplier(uuid,uuid,text,text,text,text,text) TO chegelato_reader;


REVOKE ALL ON FUNCTION chegelato_private.open_purchase_order(uuid,uuid,uuid,uuid,date,jsonb) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.open_purchase_order(uuid,uuid,uuid,uuid,date,jsonb) TO chegelato_reader;


REVOKE ALL ON FUNCTION chegelato_private.receive_purchase(uuid,uuid,uuid,uuid,text,jsonb) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.receive_purchase(uuid,uuid,uuid,uuid,text,jsonb) TO chegelato_reader;


REVOKE ALL ON FUNCTION chegelato_private.close_purchase_balance(uuid,uuid,uuid,text,uuid) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.close_purchase_balance(uuid,uuid,uuid,text,uuid) TO chegelato_reader;


REVOKE ALL ON FUNCTION chegelato_private.purchase_summary(uuid,uuid) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.purchase_summary(uuid,uuid) TO chegelato_reader;
COMMIT;
