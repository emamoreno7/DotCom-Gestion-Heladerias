-- Che Gelato! ByDotCom | commerce 002
-- All mutations through trusted backend, using verified actor in transaction.
-- Branch-wide serialization is deliberate for MVP; no processor authorization inferred from payment records.
-- Fixed formats use total allocated grams; variable format price per kilogram. Discounts manager-only.
BEGIN;
ALTER TABLE public.cash_sessions ADD COLUMN expected_minor bigint, ADD COLUMN difference_minor bigint GENERATED ALWAYS AS (counted_minor-expected_minor) STORED, ADD CONSTRAINT cash_expected_when_closed CHECK ((closed_at IS NULL AND expected_minor IS NULL) OR (closed_at IS NOT NULL AND expected_minor IS NOT NULL));

CREATE FUNCTION chegelato_private.lock_branch(p_org uuid,p_branch uuid,p_roles text[]) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT chegelato_private.has_branch(p_org,p_branch,p_roles) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.branches WHERE org_id=p_org AND id=p_branch AND active FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Inactive or missing branch'; END IF;
END $$;

CREATE FUNCTION chegelato_private.open_cash(p_org uuid,p_branch uuid,p_register uuid,p_session uuid,p_opening bigint) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); old public.cash_sessions%ROWTYPE;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager','cashier']);
 IF p_session IS NULL OR p_opening IS NULL OR p_opening<0 THEN RAISE EXCEPTION 'Invalid opening'; END IF;
 SELECT * INTO old FROM public.cash_sessions WHERE org_id=p_org AND branch_id=p_branch AND id=p_session;
 IF FOUND THEN
  IF old.register_id IS DISTINCT FROM p_register OR old.opened_by<>a OR old.opening_minor<>p_opening THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;
  RETURN old.id;
 END IF;
 PERFORM 1 FROM public.registers WHERE org_id=p_org AND branch_id=p_branch AND id=p_register AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Inactive or missing register'; END IF;
 INSERT INTO public.cash_sessions(org_id,branch_id,id,register_id,opened_by,opening_minor) VALUES(p_org,p_branch,p_session,p_register,a,p_opening);
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id) VALUES(p_org,p_branch,a,'cash.open','cash_session',p_session);
 RETURN p_session;
END $$;

CREATE FUNCTION chegelato_private.receive_stock(p_org uuid,p_branch uuid,p_item uuid,p_lot uuid,p_quantity bigint,p_key uuid) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); old public.stock_movements%ROWTYPE; mid uuid;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager','stock']);
 IF p_quantity IS NULL OR p_quantity<=0 OR p_key IS NULL THEN RAISE EXCEPTION 'Invalid receipt'; END IF;
 SELECT * INTO old FROM public.stock_movements WHERE org_id=p_org AND idempotency_key=p_key;
 IF FOUND THEN
  IF old.branch_id<>p_branch OR old.item_id IS DISTINCT FROM p_item OR old.lot_id IS DISTINCT FROM p_lot OR old.delta<>p_quantity OR old.kind<>'receipt' OR old.actor_id<>a THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;
  RETURN old.id;
 END IF;
 PERFORM 1 FROM public.stock_lots l JOIN public.items i ON i.org_id=l.org_id AND i.id=l.item_id WHERE l.org_id=p_org AND l.branch_id=p_branch AND l.item_id=p_item AND l.id=p_lot AND i.active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid lot'; END IF;
 INSERT INTO public.stock_balances(org_id,branch_id,item_id,lot_id,quantity) VALUES(p_org,p_branch,p_item,p_lot,p_quantity)
 ON CONFLICT(org_id,branch_id,item_id,lot_id) DO UPDATE SET quantity=public.stock_balances.quantity+EXCLUDED.quantity;
 INSERT INTO public.stock_movements(org_id,branch_id,item_id,lot_id,actor_id,kind,delta,idempotency_key,reason) VALUES(p_org,p_branch,p_item,p_lot,a,'receipt',p_quantity,p_key,'Stock receipt') RETURNING id INTO mid;
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id) VALUES(p_org,p_branch,a,'stock.receive','stock_movement',mid);
 RETURN mid;
END $$;

CREATE FUNCTION chegelato_private.consume_for_sale(p_org uuid,p_branch uuid,p_item uuid,p_qty bigint,p_sale uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE r record; remaining bigint:=p_qty; used bigint; local_day date;
BEGIN
 SELECT (statement_timestamp() AT TIME ZONE timezone)::date INTO local_day FROM public.branches WHERE org_id=p_org AND id=p_branch;
 FOR r IN SELECT b.lot_id,b.quantity FROM public.stock_balances b JOIN public.stock_lots l ON (l.org_id,l.branch_id,l.item_id,l.id)=(b.org_id,b.branch_id,b.item_id,b.lot_id)
 WHERE b.org_id=p_org AND b.branch_id=p_branch AND b.item_id=p_item AND b.quantity>0 AND (l.expires_on IS NULL OR l.expires_on>=local_day)
 ORDER BY l.expires_on NULLS LAST,l.received_at,l.id FOR UPDATE OF b
 LOOP
  used:=LEAST(remaining,r.quantity);
  UPDATE public.stock_balances SET quantity=quantity-used WHERE org_id=p_org AND branch_id=p_branch AND item_id=p_item AND lot_id=r.lot_id;
  INSERT INTO public.stock_movements(org_id,branch_id,item_id,lot_id,actor_id,kind,delta,sale_id,idempotency_key,reason)
  VALUES(p_org,p_branch,p_item,r.lot_id,chegelato_private.actor_id(),'sale',-used,p_sale,gen_random_uuid(),'FEFO sale');
  remaining:=remaining-used; EXIT WHEN remaining=0;
 END LOOP;
 IF remaining<>0 THEN RAISE EXCEPTION 'Insufficient unexpired stock'; END IF;
END $$;

CREATE FUNCTION chegelato_private.confirm_sale(p_org uuid,p_branch uuid,p_session uuid,p_key uuid,p_lines jsonb,p_payments jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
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
 IF cash>0 THEN
  INSERT INTO public.cash_movements(org_id,branch_id,session_id,actor_id,kind,delta_minor,reason,idempotency_key) VALUES(p_org,p_branch,p_session,a,'sale',cash,'Sale '||sid,gen_random_uuid());
 END IF;
 UPDATE public.sales SET status='confirmed',total_minor=total WHERE org_id=p_org AND branch_id=p_branch AND id=sid;
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'sale.confirm','sale',sid,jsonb_build_object('total_minor',total));
 RETURN sid;
END $$;

CREATE FUNCTION chegelato_private.close_cash(p_org uuid,p_branch uuid,p_session uuid,p_counted bigint) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); s public.cash_sessions%ROWTYPE; expected bigint;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager','cashier']);
 IF p_counted IS NULL OR p_counted<0 THEN RAISE EXCEPTION 'Invalid counted amount'; END IF;
 SELECT * INTO s FROM public.cash_sessions WHERE org_id=p_org AND branch_id=p_branch AND id=p_session FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Session not found'; END IF;
 IF s.opened_by<>a AND NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Forbidden session' USING ERRCODE='42501'; END IF;
 IF s.closed_at IS NOT NULL THEN
  IF s.counted_minor<>p_counted OR s.closed_by<>a THEN RAISE EXCEPTION 'Close conflict'; END IF;
  RETURN jsonb_build_object('expected_minor',s.expected_minor,'counted_minor',s.counted_minor,'difference_minor',s.difference_minor);
 END IF;
 SELECT s.opening_minor+COALESCE(sum(delta_minor),0) INTO expected FROM public.cash_movements WHERE org_id=p_org AND branch_id=p_branch AND session_id=p_session;
 UPDATE public.cash_sessions SET closed_at=clock_timestamp(),closed_by=a,counted_minor=p_counted,expected_minor=expected WHERE org_id=p_org AND branch_id=p_branch AND id=p_session;
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'cash.close','cash_session',p_session,jsonb_build_object('expected_minor',expected,'counted_minor',p_counted));
 RETURN jsonb_build_object('expected_minor',expected,'counted_minor',p_counted,'difference_minor',p_counted-expected);
END $$;

REVOKE ALL ON FUNCTION chegelato_private.lock_branch(uuid,uuid,text[]) FROM PUBLIC,chegelato_reader;

REVOKE ALL ON FUNCTION chegelato_private.open_cash(uuid,uuid,uuid,uuid,bigint) FROM PUBLIC,chegelato_reader;

REVOKE ALL ON FUNCTION chegelato_private.receive_stock(uuid,uuid,uuid,uuid,bigint,uuid) FROM PUBLIC,chegelato_reader;

REVOKE ALL ON FUNCTION chegelato_private.consume_for_sale(uuid,uuid,uuid,bigint,uuid) FROM PUBLIC,chegelato_reader;

REVOKE ALL ON FUNCTION chegelato_private.confirm_sale(uuid,uuid,uuid,uuid,jsonb,jsonb) FROM PUBLIC,chegelato_reader;

REVOKE ALL ON FUNCTION chegelato_private.close_cash(uuid,uuid,uuid,bigint) FROM PUBLIC,chegelato_reader;

GRANT EXECUTE ON FUNCTION chegelato_private.open_cash(uuid,uuid,uuid,uuid,bigint) TO chegelato_reader;

GRANT EXECUTE ON FUNCTION chegelato_private.receive_stock(uuid,uuid,uuid,uuid,bigint,uuid) TO chegelato_reader;

GRANT EXECUTE ON FUNCTION chegelato_private.confirm_sale(uuid,uuid,uuid,uuid,jsonb,jsonb) TO chegelato_reader;

GRANT EXECUTE ON FUNCTION chegelato_private.close_cash(uuid,uuid,uuid,bigint) TO chegelato_reader;

COMMIT;
