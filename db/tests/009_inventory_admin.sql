-- Verified pilot owner required; rollback only.
BEGIN;
SELECT set_config('chegelato.actor_id',(SELECT user_id::text FROM public.memberships WHERE role='owner' AND active LIMIT 1),true),set_config('cg.test_org',(SELECT id::text FROM public.organizations LIMIT 1),true),set_config('cg.test_branch',(SELECT id::text FROM public.branches LIMIT 1),true);
SET LOCAL ROLE chegelato_reader;
DO $$
DECLARE o uuid:=current_setting('cg.test_org')::uuid;b uuid:=current_setting('cg.test_branch')::uuid;i uuid:=gen_random_uuid();l uuid:=gen_random_uuid();k uuid:=gen_random_uuid();w uuid:=gen_random_uuid(); n int:=0;blocked boolean; actor text:=current_setting('chegelato.actor_id');snap jsonb;day date;mid uuid;
BEGIN
 day:=(chegelato_private.inventory_snapshot(o,b)->>'date')::date;
 PERFORM chegelato_private.save_catalog_item(o,b,i,'TEST-'||left(i::text,8),'Inventario prueba','ingredient','g',NULL,true);
 PERFORM chegelato_private.set_stock_minimum(o,b,i,900); n:=n+1;
 mid:=chegelato_private.inventory_receive(o,b,i,l,'TEST-LOT',day+3,1000,10000,k);
 IF chegelato_private.inventory_receive(o,b,i,l,'TEST-LOT',day+3,1000,10000,k)<>mid THEN RAISE EXCEPTION 'receipt retry';END IF;n:=n+1;
 snap:=chegelato_private.inventory_snapshot(o,b);
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(snap->'items') v WHERE v->>'id'=i::text AND (v->>'usable_qty')::bigint=1000 AND (v->>'minimum_qty')::bigint=900 AND (v->>'expiring_qty')::bigint=1000) THEN RAISE EXCEPTION 'inventory totals';END IF;n:=n+1;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(snap->'lots') v WHERE v->>'id'=l::text AND (v->>'quantity')::bigint=1000 AND (v->>'unit_cost_minor')::numeric=10) THEN RAISE EXCEPTION 'lot cost';END IF;n:=n+1;
 PERFORM chegelato_private.record_waste(o,b,i,l,200,'Merma prueba',w);
 PERFORM chegelato_private.record_waste(o,b,i,l,200,'Merma prueba',w);
 snap:=chegelato_private.inventory_snapshot(o,b);
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(snap->'items') v WHERE v->>'id'=i::text AND (v->>'usable_qty')::bigint=800) THEN RAISE EXCEPTION 'waste balance';END IF;n:=n+1;
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(snap->'movements') v WHERE v->>'item_id'=i::text AND v->>'kind'='waste' AND (v->>'delta')::bigint=-200) THEN RAISE EXCEPTION 'waste history';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.inventory_receive(o,b,i,gen_random_uuid(),'TEST-expired',day-1,100,100,k);EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Idempotency conflict';END;IF NOT blocked THEN RAISE EXCEPTION 'receipt key conflict';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.inventory_receive(o,b,i,gen_random_uuid(),'TEST-expired',day-1,100,100,gen_random_uuid());EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Valid stock expiry required';END;IF NOT blocked THEN RAISE EXCEPTION 'expiry';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.inventory_receive(o,b,i,gen_random_uuid(),'TEST-noexpiry',NULL,100,100,gen_random_uuid());EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Valid stock expiry required';END;IF NOT blocked THEN RAISE EXCEPTION 'missing expiry';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.record_waste(o,b,i,l,801,'Overdraw',gen_random_uuid());EXCEPTION WHEN raise_exception THEN blocked:=SQLERRM='Insufficient lot stock';END;IF NOT blocked THEN RAISE EXCEPTION 'overdraw';END IF;n:=n+1;
 blocked:=false;BEGIN UPDATE public.stock_minimums SET minimum_qty=0 WHERE item_id=i;EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'direct update';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',gen_random_uuid()::text,true);
 blocked:=false;BEGIN PERFORM chegelato_private.inventory_snapshot(o,b);EXCEPTION WHEN insufficient_privilege THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'unauthorized snapshot';END IF;n:=n+1;
 blocked:=false;BEGIN PERFORM chegelato_private.set_stock_minimum(o,b,i,0);EXCEPTION WHEN insufficient_privilege OR raise_exception THEN blocked:=true;END;IF NOT blocked THEN RAISE EXCEPTION 'unauthorized threshold';END IF;n:=n+1;
 PERFORM set_config('chegelato.actor_id',actor,true);
 PERFORM set_config('cg.inventory_pass',n::text,true);
END $$;
RESET ROLE;
SELECT current_setting('cg.inventory_pass')::int AS passed;
ROLLBACK;
