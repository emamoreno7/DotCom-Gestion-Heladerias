-- Catalog management: single-store, owner/manager, audited, no direct writes.
BEGIN;
CREATE FUNCTION chegelato_private.save_catalog_item(p_org uuid,p_branch uuid,p_id uuid,p_sku text,p_name text,p_kind text,p_unit text,p_barcode text,p_active boolean) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE prior public.items%ROWTYPE; saved public.items%ROWTYPE; actor uuid:=chegelato_private.actor_id();
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 p_sku:=upper(btrim(p_sku));p_name:=btrim(p_name);p_barcode:=NULLIF(btrim(p_barcode),'');
 IF p_id IS NULL OR p_sku IS NULL OR length(p_sku) NOT BETWEEN 1 AND 60 OR p_name IS NULL OR length(p_name) NOT BETWEEN 1 AND 120 OR p_kind IS NULL OR p_kind NOT IN ('flavor','retail','ingredient','packaging') OR p_unit IS NULL OR p_unit NOT IN ('g','ml','ea') OR (p_kind='flavor' AND p_unit<>'g') OR (p_kind IN ('retail','packaging') AND p_unit<>'ea') OR p_active IS NULL OR length(p_barcode)>80 THEN RAISE EXCEPTION 'Invalid catalog item'; END IF;
 SELECT * INTO prior FROM public.items WHERE org_id=p_org AND id=p_id FOR UPDATE;
 IF FOUND THEN
  IF (prior.kind,prior.base_unit) IS DISTINCT FROM (p_kind,p_unit) THEN RAISE EXCEPTION 'Item kind and unit are immutable'; END IF;
  IF NOT p_active AND EXISTS(SELECT 1 FROM public.sale_formats WHERE org_id=p_org AND retail_item_id=p_id AND active) THEN RAISE EXCEPTION 'Deactivate linked formats first'; END IF;
  UPDATE public.items SET sku=p_sku,name=p_name,barcode=p_barcode,active=p_active WHERE org_id=p_org AND id=p_id RETURNING * INTO saved;
 ELSE
  INSERT INTO public.items(org_id,id,sku,name,kind,base_unit,barcode,active) VALUES(p_org,p_id,p_sku,p_name,p_kind,p_unit,p_barcode,p_active) RETURNING * INTO saved;
 END IF;
 IF p_kind='flavor' THEN PERFORM chegelato_private.check_flavor_capacity(p_org,p_branch); END IF;
 IF to_jsonb(prior) IS DISTINCT FROM to_jsonb(saved) THEN
  INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,actor,'catalog.item.save','item',p_id,jsonb_build_object('before',to_jsonb(prior),'after',to_jsonb(saved)));
 END IF;
 RETURN p_id;
END $$;
CREATE FUNCTION chegelato_private.save_catalog_format(p_org uuid,p_branch uuid,p_id uuid,p_name text,p_kind text,p_grams integer,p_max integer,p_retail uuid,p_price bigint,p_active boolean) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE prior public.sale_formats%ROWTYPE; saved public.sale_formats%ROWTYPE; prev_price bigint; actor uuid:=chegelato_private.actor_id();
BEGIN
 PERFORM chegelato_private.lock_branch(p_org,p_branch,ARRAY['owner','manager']);
 p_name:=btrim(p_name);
 IF p_id IS NULL OR p_name IS NULL OR length(p_name) NOT BETWEEN 1 AND 120 OR p_active IS NULL OR p_price IS NULL OR p_price NOT BETWEEN 0 AND 100000000000 OR p_kind IS NULL OR p_kind NOT IN ('fixed_weight','unit') OR p_max IS NULL OR NOT ((p_kind='fixed_weight' AND p_grams IS NOT NULL AND p_grams BETWEEN 1 AND 20000 AND p_max BETWEEN 1 AND 20 AND p_retail IS NULL) OR (p_kind='unit' AND p_grams IS NULL AND p_max=0 AND p_retail IS NOT NULL)) THEN RAISE EXCEPTION 'Invalid sale format'; END IF;
 IF p_kind='unit' AND NOT EXISTS(SELECT 1 FROM public.items WHERE org_id=p_org AND id=p_retail AND kind='retail' AND base_unit='ea' AND (active OR NOT p_active)) THEN RAISE EXCEPTION 'Invalid retail item'; END IF;
 SELECT * INTO prior FROM public.sale_formats WHERE org_id=p_org AND id=p_id FOR UPDATE;
 IF FOUND THEN
  IF (prior.kind,prior.target_g,prior.max_flavors,prior.retail_item_id) IS DISTINCT FROM (p_kind,p_grams,p_max,p_retail) THEN RAISE EXCEPTION 'Format structure is immutable'; END IF;
  UPDATE public.sale_formats SET name=p_name,active=p_active WHERE org_id=p_org AND id=p_id RETURNING * INTO saved;
 ELSE
  INSERT INTO public.sale_formats(org_id,id,name,kind,target_g,max_flavors,retail_item_id,active) VALUES(p_org,p_id,p_name,p_kind,p_grams,p_max,p_retail,p_active) RETURNING * INTO saved;
 END IF;
 SELECT price_minor INTO prev_price FROM public.branch_prices WHERE org_id=p_org AND branch_id=p_branch AND format_id=p_id;
 INSERT INTO public.branch_prices(org_id,branch_id,format_id,price_minor) VALUES(p_org,p_branch,p_id,p_price) ON CONFLICT(org_id,branch_id,format_id) DO UPDATE SET price_minor=EXCLUDED.price_minor;
 IF to_jsonb(prior) IS DISTINCT FROM to_jsonb(saved) OR prev_price IS DISTINCT FROM p_price THEN
  INSERT INTO public.audit_events(org_id,branch_id,actor_id,action,entity_type,entity_id,detail) VALUES(p_org,p_branch,actor,'catalog.format.save','sale_format',p_id,jsonb_build_object('before',to_jsonb(prior),'after',to_jsonb(saved),'previous_price_minor',prev_price,'price_minor',p_price));
 END IF;
 RETURN p_id;
END $$;
REVOKE ALL ON FUNCTION chegelato_private.save_catalog_item(uuid,uuid,uuid,text,text,text,text,text,boolean),chegelato_private.save_catalog_format(uuid,uuid,uuid,text,text,integer,integer,uuid,bigint,boolean) FROM PUBLIC,chegelato_reader;
GRANT EXECUTE ON FUNCTION chegelato_private.save_catalog_item(uuid,uuid,uuid,text,text,text,text,text,boolean),chegelato_private.save_catalog_format(uuid,uuid,uuid,text,text,integer,integer,uuid,bigint,boolean) TO chegelato_reader;
COMMIT;
