-- Che Gelato! 006 | actual ingredient consumption, FEFO, immutable lot cost, yield and waste.
-- Costs are direct ingredient costs only; currency minor units per organization. Labor/overhead excluded.
-- Known lot cost cannot be diluted by uncosted receipts; production rejects missing input costs.
BEGIN;
CREATE TABLE public.lot_costs (
 org_id uuid NOT NULL,branch_id uuid NOT NULL,item_id uuid NOT NULL,lot_id uuid NOT NULL,
 source_quantity bigint NOT NULL CHECK(source_quantity>0),
 total_cost_minor numeric NOT NULL CHECK(total_cost_minor>=0 AND total_cost_minor<1000000000000000000),
 unit_cost_minor numeric GENERATED ALWAYS AS (total_cost_minor/source_quantity::numeric) STORED,
 PRIMARY KEY(org_id,branch_id,item_id,lot_id),
 FOREIGN KEY(org_id,branch_id,item_id,lot_id) REFERENCES public.stock_lots(org_id,branch_id,item_id,id)
);


CREATE TABLE public.batch_costs (
 org_id uuid NOT NULL,branch_id uuid NOT NULL,batch_id uuid NOT NULL,
 ingredient_cost_minor numeric NOT NULL CHECK(ingredient_cost_minor>=0),
 actual_output_g bigint NOT NULL CHECK(actual_output_g>0),
 cost_per_kg_minor numeric GENERATED ALWAYS AS (ingredient_cost_minor*1000/actual_output_g::numeric) STORED,
 PRIMARY KEY(org_id,branch_id,batch_id),
 FOREIGN KEY(org_id,branch_id,batch_id) REFERENCES public.production_batches(org_id,branch_id,id)
);


ALTER TABLE public.recipes ADD COLUMN request_hash text, ADD COLUMN created_by uuid, ADD FOREIGN KEY(org_id,created_by) REFERENCES public.memberships(org_id,user_id), ADD CHECK(request_hash IS NULL OR request_hash ~ '^[0-9a-f]{64}$');


ALTER TABLE public.production_batches ADD COLUMN request_hash text, ADD COLUMN completed_by uuid, ADD COLUMN completed_at timestamptz, ADD COLUMN output_lot_id uuid, ADD COLUMN output_item_id uuid, ADD FOREIGN KEY(org_id,completed_by) REFERENCES public.memberships(org_id,user_id), ADD FOREIGN KEY(org_id,branch_id,output_item_id,output_lot_id) REFERENCES public.stock_lots(org_id,branch_id,item_id,id), ADD CHECK(request_hash IS NULL OR request_hash ~ '^[0-9a-f]{64}$');


ALTER TABLE public.lot_costs ENABLE ROW LEVEL SECURITY;


ALTER TABLE public.batch_costs ENABLE ROW LEVEL SECURITY;


REVOKE ALL ON public.lot_costs,public.batch_costs FROM PUBLIC,chegelato_reader;


GRANT SELECT ON public.lot_costs,public.batch_costs TO chegelato_reader;


CREATE POLICY lot_costs_read ON public.lot_costs FOR SELECT TO chegelato_reader USING(chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']));


CREATE POLICY batch_costs_read ON public.batch_costs FOR SELECT TO chegelato_reader USING(chegelato_private.has_branch(org_id,branch_id,ARRAY['owner','manager']));


CREATE FUNCTION chegelato_private.create_recipe(p_org uuid,p_id uuid,p_output uuid,p_expected bigint,p_ingredients jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); h text; old public.recipes%ROWTYPE; r jsonb; item uuid; qty bigint; ver integer;
BEGIN
 IF NOT chegelato_private.has_org(p_org,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501'; END IF;
 IF p_id IS NULL OR p_expected IS NULL OR p_expected<=0 OR p_ingredients IS NULL OR jsonb_typeof(p_ingredients)<>'array' THEN RAISE EXCEPTION 'Invalid recipe'; END IF;
 IF jsonb_array_length(p_ingredients) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid ingredient count'; END IF;
 PERFORM 1 FROM public.organizations WHERE id=p_org FOR UPDATE;
 h:=encode(sha256(convert_to(jsonb_build_array(p_output,p_expected,p_ingredients,a)::text,'UTF8')),'hex');
 SELECT * INTO old FROM public.recipes WHERE org_id=p_org AND id=p_id;
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM h THEN RAISE EXCEPTION 'Idempotency conflict'; END IF; RETURN p_id; END IF;
 PERFORM 1 FROM public.items WHERE org_id=p_org AND id=p_output AND kind='flavor' AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid output flavor'; END IF;
 SELECT COALESCE(max(version),0)+1 INTO ver FROM public.recipes WHERE org_id=p_org AND output_item_id=p_output;
 INSERT INTO public.recipes(org_id,id,output_item_id,version,expected_output,created_by,request_hash) VALUES(p_org,p_id,p_output,ver,p_expected,a,h);
 FOR r IN SELECT value FROM jsonb_array_elements(p_ingredients) LOOP
 item:=(r->>'item_id')::uuid; qty:=(r->>'quantity')::bigint;
 IF qty IS NULL OR qty<=0 THEN RAISE EXCEPTION 'Invalid ingredient quantity'; END IF;
 PERFORM 1 FROM public.items WHERE org_id=p_org AND id=item AND kind='ingredient' AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid ingredient'; END IF;
 INSERT INTO public.recipe_ingredients(org_id,recipe_id,item_id,quantity) VALUES(p_org,p_id,item,qty);
 END LOOP;
 INSERT INTO public.audit_events(org_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,a,'recipe.create','recipe',p_id,jsonb_build_object('version',ver));
 RETURN p_id;
END $$;


CREATE FUNCTION chegelato_private.receive_costed_lot(p_org uuid,p_branch uuid,p_item uuid,p_lot uuid,p_code text,p_expiry date,p_qty bigint,p_cost_minor bigint,p_key uuid) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); h text; old public.stock_movements%ROWTYPE; mid uuid;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 IF p_key IS NULL OR p_lot IS NULL OR p_qty IS NULL OR p_qty<=0 OR p_cost_minor IS NULL OR p_cost_minor<0 OR p_code IS NULL OR length(btrim(p_code)) NOT BETWEEN 1 AND 120 THEN RAISE EXCEPTION 'Invalid receipt'; END IF;
 h:=encode(sha256(convert_to(jsonb_build_array(p_branch,p_item,p_lot,p_code,p_expiry,p_qty,p_cost_minor,a)::text,'UTF8')),'hex');
 SELECT * INTO old FROM public.stock_movements WHERE org_id=p_org AND idempotency_key=p_key;
 IF FOUND THEN IF old.reason IS DISTINCT FROM 'Costed receipt '||h THEN RAISE EXCEPTION 'Idempotency conflict'; END IF; RETURN old.id; END IF;
 PERFORM 1 FROM public.items WHERE org_id=p_org AND id=p_item AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid item'; END IF;
 INSERT INTO public.stock_lots(org_id,branch_id,item_id,id,lot_code,expires_on) VALUES(p_org,p_branch,p_item,p_lot,p_code,p_expiry);
 INSERT INTO public.stock_balances(org_id,branch_id,item_id,lot_id,quantity) VALUES(p_org,p_branch,p_item,p_lot,p_qty);
 INSERT INTO public.lot_costs(org_id,branch_id,item_id,lot_id,source_quantity,total_cost_minor) VALUES(p_org,p_branch,p_item,p_lot,p_qty,p_cost_minor);
 INSERT INTO public.stock_movements(org_id,branch_id,item_id,lot_id,actor_id,kind,delta,idempotency_key,reason) VALUES(p_org,p_branch,p_item,p_lot,a,'receipt',p_qty,p_key,'Costed receipt '||h) RETURNING id INTO mid;
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id) VALUES(p_org,p_branch,a,'stock.receive_costed','stock_movement',mid);
 RETURN mid;
END $$;


CREATE FUNCTION chegelato_private.produce_batch(p_org uuid,p_branch uuid,p_batch uuid,p_recipe uuid,p_code text,p_planned bigint,p_actual bigint,p_expiry date,p_inputs jsonb) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); old public.production_batches%ROWTYPE; rec public.recipes%ROWTYPE; h text; r jsonb; x record; item uuid; qty bigint; rem bigint; used bigint; cost numeric:=0; output_lot uuid:=gen_random_uuid(); day date;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager','production']);
 IF p_batch IS NULL OR p_code IS NULL OR length(btrim(p_code)) NOT BETWEEN 1 AND 120 OR p_planned IS NULL OR p_actual IS NULL OR p_planned<=0 OR p_actual<=0 OR p_inputs IS NULL OR jsonb_typeof(p_inputs)<>'array' THEN RAISE EXCEPTION 'Invalid batch'; END IF;
 h:=encode(sha256(convert_to(jsonb_build_array(p_recipe,p_code,p_planned,p_actual,p_expiry,p_inputs,a)::text,'UTF8')),'hex');
 SELECT * INTO old FROM public.production_batches WHERE (org_id,branch_id,id)=(p_org,p_branch,p_batch);
 IF FOUND THEN IF old.request_hash IS DISTINCT FROM h OR old.state<>'completed' THEN RAISE EXCEPTION 'Idempotency conflict'; END IF; RETURN p_batch; END IF;
 SELECT (clock_timestamp() AT TIME ZONE timezone)::date INTO day FROM public.branches WHERE org_id=p_org AND id=p_branch;
 IF p_expiry IS NULL OR p_expiry<day THEN RAISE EXCEPTION 'Valid output expiry required'; END IF;
 SELECT * INTO rec FROM public.recipes WHERE org_id=p_org AND id=p_recipe;
 IF NOT FOUND THEN RAISE EXCEPTION 'Recipe not found'; END IF;
 PERFORM 1 FROM public.items WHERE org_id=p_org AND id=rec.output_item_id AND kind='flavor' AND active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid output flavor'; END IF;
 IF jsonb_array_length(p_inputs)=0 OR jsonb_array_length(p_inputs)<>(SELECT count(*) FROM public.recipe_ingredients WHERE org_id=p_org AND recipe_id=p_recipe) OR jsonb_array_length(p_inputs)<>(SELECT count(DISTINCT value->>'item_id') FROM jsonb_array_elements(p_inputs)) THEN RAISE EXCEPTION 'Input list must match recipe'; END IF;
 INSERT INTO public.production_batches(org_id,branch_id,id,recipe_id,batch_code,planned_output,state,request_hash) VALUES(p_org,p_branch,p_batch,p_recipe,p_code,p_planned,'planned',h);
 FOR r IN SELECT value FROM jsonb_array_elements(p_inputs) ORDER BY value->>'item_id' LOOP
 item:=(r->>'item_id')::uuid; qty:=(r->>'quantity')::bigint;
 IF qty IS NULL OR qty<=0 THEN RAISE EXCEPTION 'Invalid actual input'; END IF;
 PERFORM 1 FROM public.recipe_ingredients ri JOIN public.items it ON (it.org_id,it.id)=(ri.org_id,ri.item_id) WHERE ri.org_id=p_org AND ri.recipe_id=p_recipe AND ri.item_id=item AND it.active AND it.kind='ingredient';
 IF NOT FOUND THEN RAISE EXCEPTION 'Input not in recipe'; END IF;
 rem:=qty;
 FOR x IN SELECT b.lot_id,b.quantity,lc.unit_cost_minor FROM public.stock_balances b JOIN public.stock_lots l ON (l.org_id,l.branch_id,l.item_id,l.id)=(b.org_id,b.branch_id,b.item_id,b.lot_id) LEFT JOIN public.lot_costs lc ON (lc.org_id,lc.branch_id,lc.item_id,lc.lot_id)=(b.org_id,b.branch_id,b.item_id,b.lot_id) WHERE b.org_id=p_org AND b.branch_id=p_branch AND b.item_id=item AND b.quantity>0 AND (l.expires_on IS NULL OR l.expires_on>=day) ORDER BY l.expires_on NULLS LAST,l.received_at,l.id FOR UPDATE OF b LOOP
 used:=LEAST(rem,x.quantity);
 IF x.unit_cost_minor IS NULL THEN RAISE EXCEPTION 'Missing cost for consumed lot'; END IF;
 UPDATE public.stock_balances SET quantity=quantity-used WHERE (org_id,branch_id,item_id,lot_id)=(p_org,p_branch,item,x.lot_id);
 INSERT INTO public.stock_movements(org_id,branch_id,item_id,lot_id,actor_id,kind,delta,production_id,idempotency_key,reason) VALUES(p_org,p_branch,item,x.lot_id,a,'production_input',-used,p_batch,gen_random_uuid(),'Actual ingredient consumption');
 cost:=cost+x.unit_cost_minor*used; rem:=rem-used; EXIT WHEN rem=0;
 END LOOP;
 IF rem<>0 THEN RAISE EXCEPTION 'Insufficient ingredient stock'; END IF;
 END LOOP;
 INSERT INTO public.stock_lots(org_id,branch_id,item_id,id,lot_code,expires_on) VALUES(p_org,p_branch,rec.output_item_id,output_lot,p_code,p_expiry);
 INSERT INTO public.stock_balances(org_id,branch_id,item_id,lot_id,quantity) VALUES(p_org,p_branch,rec.output_item_id,output_lot,p_actual);
 INSERT INTO public.lot_costs(org_id,branch_id,item_id,lot_id,source_quantity,total_cost_minor) VALUES(p_org,p_branch,rec.output_item_id,output_lot,p_actual,cost);
 INSERT INTO public.batch_costs(org_id,branch_id,batch_id,ingredient_cost_minor,actual_output_g) VALUES(p_org,p_branch,p_batch,cost,p_actual);
 INSERT INTO public.stock_movements(org_id,branch_id,item_id,lot_id,actor_id,kind,delta,production_id,idempotency_key,reason) VALUES(p_org,p_branch,rec.output_item_id,output_lot,a,'production_output',p_actual,p_batch,gen_random_uuid(),'Completed production');
 UPDATE public.production_batches SET actual_output=p_actual,state='completed',completed_by=a,completed_at=clock_timestamp(),output_item_id=rec.output_item_id,output_lot_id=output_lot WHERE (org_id,branch_id,id)=(p_org,p_branch,p_batch);
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'production.complete','production_batch',p_batch,jsonb_build_object('planned_g',p_planned,'actual_g',p_actual));
 RETURN p_batch;
END $$;


CREATE FUNCTION chegelato_private.record_waste(p_org uuid,p_branch uuid,p_item uuid,p_lot uuid,p_quantity bigint,p_reason text,p_key uuid) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); old public.stock_movements%ROWTYPE; mid uuid;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager','production','stock']);
 IF p_key IS NULL OR p_quantity IS NULL OR p_quantity<=0 OR p_reason IS NULL OR length(btrim(p_reason)) NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Invalid waste'; END IF;
 SELECT * INTO old FROM public.stock_movements WHERE org_id=p_org AND idempotency_key=p_key;
 IF FOUND THEN
 IF (old.branch_id,old.item_id,old.lot_id,old.actor_id,old.delta,old.kind,old.reason) IS DISTINCT FROM (p_branch,p_item,p_lot,a,-p_quantity,'waste'::text,p_reason) THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;
 RETURN old.id; END IF;
 UPDATE public.stock_balances SET quantity=quantity-p_quantity WHERE (org_id,branch_id,item_id,lot_id)=(p_org,p_branch,p_item,p_lot) AND quantity>=p_quantity;
 IF NOT FOUND THEN RAISE EXCEPTION 'Insufficient lot stock'; END IF;
 PERFORM chegelato_private.check_flavor_capacity(p_org,p_branch);
 INSERT INTO public.stock_movements(org_id,branch_id,item_id,lot_id,actor_id,kind,delta,idempotency_key,reason) VALUES(p_org,p_branch,p_item,p_lot,a,'waste',-p_quantity,p_key,p_reason) RETURNING id INTO mid;
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,a,'stock.waste','stock_movement',mid,jsonb_build_object('quantity',p_quantity,'reason',p_reason));
 RETURN mid;
END $$;


CREATE FUNCTION chegelato_private.production_summary(p_org uuid,p_branch uuid,p_from date,p_to date) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE tz text; result jsonb; waste jsonb;
BEGIN
 IF NOT chegelato_private.has_branch(p_org,p_branch,ARRAY['owner','manager']) THEN RAISE EXCEPTION 'Forbidden' USING ERRCODE='42501'; END IF;
 IF p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>366 THEN RAISE EXCEPTION 'Invalid date range'; END IF;
 SELECT timezone INTO tz FROM public.branches WHERE org_id=p_org AND id=p_branch;
 SELECT jsonb_build_object('batches',count(*),'planned_g',COALESCE(sum(b.planned_output),0),'actual_g',COALESCE(sum(b.actual_output),0),'ingredient_cost_minor',COALESCE(sum(c.ingredient_cost_minor),0),'weighted_cost_per_kg_minor',CASE WHEN sum(b.actual_output)>0 THEN sum(c.ingredient_cost_minor)*1000/sum(b.actual_output) ELSE NULL END,'uncosted_batches',count(*) FILTER(WHERE c.batch_id IS NULL)) INTO result FROM public.production_batches b LEFT JOIN public.batch_costs c ON (c.org_id,c.branch_id,c.batch_id)=(b.org_id,b.branch_id,b.id) WHERE b.org_id=p_org AND b.branch_id=p_branch AND b.state='completed' AND b.completed_at>=(p_from::timestamp AT TIME ZONE tz) AND b.completed_at<((p_to+1)::timestamp AT TIME ZONE tz);
 SELECT jsonb_build_object('waste_events',count(*),'known_waste_cost_minor',COALESCE(sum(-m.delta*c.unit_cost_minor),0),'uncosted_waste_events',count(*) FILTER(WHERE c.lot_id IS NULL)) INTO waste FROM public.stock_movements m LEFT JOIN public.lot_costs c ON (c.org_id,c.branch_id,c.item_id,c.lot_id)=(m.org_id,m.branch_id,m.item_id,m.lot_id) WHERE m.org_id=p_org AND m.branch_id=p_branch AND m.kind='waste' AND m.occurred_at>=(p_from::timestamp AT TIME ZONE tz) AND m.occurred_at<((p_to+1)::timestamp AT TIME ZONE tz);
 RETURN result||waste;
END $$;


CREATE OR REPLACE FUNCTION chegelato_private.receive_stock(p_org uuid,p_branch uuid,p_item uuid,p_lot uuid,p_quantity bigint,p_key uuid) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a uuid:=chegelato_private.actor_id(); old public.stock_movements%ROWTYPE; mid uuid;
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager','stock']);
 IF p_quantity IS NULL OR p_quantity<=0 OR p_key IS NULL THEN RAISE EXCEPTION 'Invalid receipt'; END IF;
 SELECT * INTO old FROM public.stock_movements WHERE org_id=p_org AND idempotency_key=p_key;
 IF FOUND THEN
  IF old.branch_id<>p_branch OR old.item_id IS DISTINCT FROM p_item OR old.lot_id IS DISTINCT FROM p_lot OR old.delta<>p_quantity OR old.kind<>'receipt' OR old.actor_id<>a THEN RAISE EXCEPTION 'Idempotency conflict'; END IF;
  RETURN old.id;
 END IF;
 IF EXISTS(SELECT 1 FROM public.lot_costs WHERE (org_id,branch_id,item_id,lot_id)=(p_org,p_branch,p_item,p_lot)) THEN RAISE EXCEPTION 'Costed lot cannot receive uncosted stock'; END IF;
 PERFORM 1 FROM public.stock_lots l JOIN public.items i ON i.org_id=l.org_id AND i.id=l.item_id WHERE l.org_id=p_org AND l.branch_id=p_branch AND l.item_id=p_item AND l.id=p_lot AND i.active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Invalid lot'; END IF;
 INSERT INTO public.stock_balances(org_id,branch_id,item_id,lot_id,quantity) VALUES(p_org,p_branch,p_item,p_lot,p_quantity)
 ON CONFLICT(org_id,branch_id,item_id,lot_id) DO UPDATE SET quantity=public.stock_balances.quantity+EXCLUDED.quantity;
 INSERT INTO public.stock_movements(org_id,branch_id,item_id,lot_id,actor_id,kind,delta,idempotency_key,reason) VALUES(p_org,p_branch,p_item,p_lot,a,'receipt',p_quantity,p_key,'Stock receipt') RETURNING id INTO mid;
 INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id) VALUES(p_org,p_branch,a,'stock.receive','stock_movement',mid);
 RETURN mid;
END $$;


REVOKE ALL ON FUNCTION chegelato_private.create_recipe(uuid,uuid,uuid,bigint,jsonb) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.create_recipe(uuid,uuid,uuid,bigint,jsonb) TO chegelato_reader;


REVOKE ALL ON FUNCTION chegelato_private.receive_costed_lot(uuid,uuid,uuid,uuid,text,date,bigint,bigint,uuid) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.receive_costed_lot(uuid,uuid,uuid,uuid,text,date,bigint,bigint,uuid) TO chegelato_reader;


REVOKE ALL ON FUNCTION chegelato_private.produce_batch(uuid,uuid,uuid,uuid,text,bigint,bigint,date,jsonb) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.produce_batch(uuid,uuid,uuid,uuid,text,bigint,bigint,date,jsonb) TO chegelato_reader;


REVOKE ALL ON FUNCTION chegelato_private.record_waste(uuid,uuid,uuid,uuid,bigint,text,uuid) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.record_waste(uuid,uuid,uuid,uuid,bigint,text,uuid) TO chegelato_reader;


REVOKE ALL ON FUNCTION chegelato_private.production_summary(uuid,uuid,date,date) FROM PUBLIC,chegelato_reader;


GRANT EXECUTE ON FUNCTION chegelato_private.production_summary(uuid,uuid,date,date) TO chegelato_reader;
COMMIT;
