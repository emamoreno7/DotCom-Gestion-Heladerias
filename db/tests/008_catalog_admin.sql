-- Requires existing verified owner and pilot catalog. Rollback only.
BEGIN;
SELECT set_config('chegelato.actor_id',(SELECT user_id::text FROM public.memberships WHERE role='owner' AND active LIMIT 1),true),set_config('cg.test_org',(SELECT id::text FROM public.organizations LIMIT 1),true),set_config('cg.test_branch',(SELECT id::text FROM public.branches LIMIT 1),true);
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE o uuid:=current_setting('cg.test_org')::uuid;b uuid:=current_setting('cg.test_branch')::uuid;i uuid:=gen_random_uuid();f uuid:=gen_random_uuid(); n int:=0;blocked boolean; actor text:=current_setting('chegelato.actor_id');sku text:='TEST-'||left(i::text,8);
BEGIN
 PERFORM chegelato_private.save_catalog_item(o,b,i,sku,'Prueba sabor','flavor','g',NULL,true);
 IF NOT EXISTS(SELECT 1 FROM public.items WHERE id=i AND active AND kind='flavor') THEN RAISE EXCEPTION 'create item';END IF;n:=n+1;
 PERFORM chegelato_private.save_catalog_item(o,b,i,sku,'Prueba renombrada','flavor','g',NULL,true);
 IF NOT EXISTS(SELECT 1 FROM public.items WHERE id=i AND name='Prueba renombrada') THEN RAISE EXCEPTION 'rename';END IF;n:=n+1;
 PERFORM chegelato_private.save_catalog_format(o,b,f,'TEST formato '||left(f::text,8),'fixed_weight',350,3,NULL,750000,true);
 IF NOT EXISTS(SELECT 1 FROM public.branch_prices WHERE format_id=f AND price_minor=750000) THEN RAISE EXCEPTION 'format price';END IF;n:=n+1;
 PERFORM chegelato_private.save_catalog_format(o,b,f,'TEST formato '||left(f::text,8),'fixed_weight',350,3,NULL,810000,false);
 IF NOT EXISTS(SELECT 1 FROM public.sale_formats WHERE id=f AND NOT active) OR NOT EXISTS(SELECT 1 FROM public.branch_prices WHERE format_id=f AND price_minor=810000) THEN RAISE EXCEPTION 'format edit';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.save_catalog_item(o,b,i,sku,'wrong','retail','ea',NULL,true);EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Item kind and unit are immutable';END;IF NOT blocked THEN RAISE EXCEPTION 'immutable item';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.save_catalog_format(o,b,f,'Wrong','fixed_weight',400,3,NULL,500,true);EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Format structure is immutable';END;IF NOT blocked THEN RAISE EXCEPTION 'immutable format';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.save_catalog_format(o,b,gen_random_uuid(),'Wrong','fixed_weight',350,3,NULL,-1,true);EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Invalid sale format';END;IF NOT blocked THEN RAISE EXCEPTION 'negative price';END IF;n:=n+1;
 PERFORM chegelato_private.save_catalog_item(o,b,i,sku,'Prueba renombrada','flavor','g',NULL,false);IF EXISTS(SELECT 1 FROM public.items WHERE id=i AND active) THEN RAISE EXCEPTION 'deactivate';END IF;n:=n+1;
 blocked:=false;BEGIN UPDATE public.items SET name='Forbidden' WHERE id=i;EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'direct writes';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',gen_random_uuid()::text,true);
 blocked:=false;BEGIN PERFORM chegelato_private.save_catalog_item(o,b,i,sku,'Unauthorized','flavor','g',NULL,true);EXCEPTION WHEN insufficient_privilege OR raise_exception THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'unauthorized';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',actor,true);
 IF (SELECT count(*) FROM public.audit_events WHERE entity_id IN (i,f) AND action IN ('catalog.item.save','catalog.format.save'))<>5 THEN RAISE EXCEPTION 'audit count';END IF;n:=n+1;
 PERFORM set_config('cg.catalog_pass',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.catalog_pass')::int AS passed;
ROLLBACK;