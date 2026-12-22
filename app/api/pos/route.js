import {withActor,ApiError} from '../../../lib/db';
import {uuid,integer} from '../../../lib/pos-core.mjs';
export const runtime='nodejs';
export const dynamic='force-dynamic';
const cashRoles=['owner','manager','cashier'],counterRoles=['owner','manager','production','counter'];
function allow(s,roles){if(!roles.includes(s.role))throw new ApiError(403,'Operación no autorizada')}
const json=(v,status=200)=>Response.json(v,{status,headers:{'Cache-Control':'no-store'}});
function failure(e){
 if(e instanceof ApiError)return json({error:e.message},e.status);
 if(e.code==='42501')return json({error:'Operación no autorizada'},403);
 const messages={'Insufficient ingredient stock':'No hay suficiente stock de ingredientes vigente.','Missing cost for consumed lot':'Un lote de ingrediente no tiene costo registrado.','Valid output expiry required':'Ingresá un vencimiento válido del helado terminado.','Invalid output flavor':'El sabor debe estar activo.','Invalid ingredient':'El ingrediente debe estar activo.','Invalid actual input':'Revisá las cantidades consumidas.','Input list must match recipe':'Los ingredientes deben coincidir con la receta.','Recipe not found':'Receta no encontrada.','Invalid recipe':'Revisá los datos de la receta.','Valid stock expiry required':'Ingresá un vencimiento válido. Los alimentos no pueden ingresar vencidos.','Invalid stock minimum':'Revisá el mínimo de stock.','Insufficient lot stock':'La cantidad supera las existencias del lote.','Invalid receipt':'Revisá los datos del ingreso.','Invalid waste':'Ingresá una cantidad y motivo válidos.','Invalid item':'El artículo no está activo.','Invalid catalog item':'Revisá los datos del artículo.','Invalid sale format':'Revisá el peso, sabores y precio.','Invalid retail item':'Seleccioná un artículo de reventa activo.','Deactivate linked formats first':'Desactivá primero los formatos vinculados.','Item kind and unit are immutable':'El tipo y la unidad no pueden modificarse.','Format structure is immutable':'Creá un nuevo formato para modificar peso o cantidad de sabores.','Payments do not match sale':'El precio cambió o el pago no coincide. Revisá la operación.','Insufficient stock for reserved flavors':'Stock insuficiente para el pedido.','Insufficient unexpired stock':'Stock disponible insuficiente.','Cash session not open':'La caja está cerrada.','Already delivered':'El pedido ya fue entregado.','Choose flavors before preparation':'Asigná primero todos los sabores.','Idempotency conflict':'La solicitud no coincide con la operación original.','Ticket not found':'Ticket no encontrado.','Invalid transition':'El pedido no admite ese cambio de estado.'};
 if(messages[e.message])return json({error:messages[e.message]},409);
 if(e.code==='23505')return json({error:'La operación ya existe o la caja está abierta.'},409);
 if(e.code==='P0001'||e.code==='23514'||e.code==='22P02')return json({error:'Operación rechazada por las reglas del sistema.'},409);
 console.error('pos failure',e.code||e.name);return json({error:'No se pudo confirmar la operación. Reintentá con la misma solicitud.'},500);
}
export async function GET(req){
 try{return json(await withActor(async(db,s)=>{
 if(new URL(req.url).searchParams.get('view')==='production'){
 allow(s,['owner','manager','production']);
 const args=[s.org_id,s.branch_id],admin=['owner','manager'].includes(s.role);
 const day=(await db.query("SELECT (now() AT TIME ZONE $1)::date::text AS day",[s.timezone])).rows[0].day;
 const items=(await db.query("SELECT i.id,i.name,i.kind,i.base_unit,i.active,COALESCE(sum(b.quantity) FILTER (WHERE l.expires_on IS NULL OR l.expires_on >= $3::date),0) AS usable_qty FROM public.items i LEFT JOIN public.stock_balances b ON (b.org_id,b.item_id,b.branch_id)=(i.org_id,i.id,$2) LEFT JOIN public.stock_lots l ON (l.org_id,l.branch_id,l.item_id,l.id)=(b.org_id,b.branch_id,b.item_id,b.lot_id) WHERE i.org_id=$1 AND i.kind IN ('ingredient','flavor') GROUP BY i.id,i.name,i.kind,i.base_unit,i.active ORDER BY i.name",[...args,day])).rows;
 const recipes=(await db.query("SELECT r.id,r.output_item_id,r.version,r.expected_output,r.created_at,i.name AS flavor,i.active,COALESCE(jsonb_agg(jsonb_build_object('item_id',ri.item_id,'quantity',ri.quantity) ORDER BY ri.item_id) FILTER (WHERE ri.item_id IS NOT NULL),'[]'::jsonb) ingredients FROM public.recipes r JOIN public.items i ON (i.org_id,i.id)=(r.org_id,r.output_item_id) LEFT JOIN public.recipe_ingredients ri ON (ri.org_id,ri.recipe_id)=(r.org_id,r.id) WHERE r.org_id=$1 GROUP BY r.id,r.output_item_id,r.version,r.expected_output,r.created_at,i.name,i.active ORDER BY i.name,r.version DESC",[s.org_id])).rows;
 const batches=(await db.query("SELECT p.id,p.batch_code,p.planned_output,p.actual_output,p.completed_at,p.state,i.name AS flavor,r.version,c.ingredient_cost_minor,c.cost_per_kg_minor FROM public.production_batches p JOIN public.recipes r ON (r.org_id,r.id)=(p.org_id,p.recipe_id) JOIN public.items i ON (i.org_id,i.id)=(r.org_id,r.output_item_id) LEFT JOIN public.batch_costs c ON (c.org_id,c.branch_id,c.batch_id)=(p.org_id,p.branch_id,p.id) WHERE p.org_id=$1 AND p.branch_id=$2 ORDER BY p.completed_at DESC NULLS LAST,p.id LIMIT 100",args)).rows;
 const summary=admin?(await db.query("SELECT chegelato_private.production_summary($1,$2,date_trunc('month',$3::date)::date,$3::date) AS result",[...args,day])).rows[0].result:null;
 return {day,admin,items,recipes,batches,summary};
 }
 if(new URL(req.url).searchParams.get('view')==='inventory'){
 allow(s,['owner','manager']);
 return (await db.query('SELECT chegelato_private.inventory_snapshot($1,$2) AS result',[s.org_id,s.branch_id])).rows[0].result;
 }
 const a=[s.org_id,s.branch_id],data={role:s.role,actor:s.actor,branch:s.branch_name,formats:[],registers:[],sessions:[],tickets:[],flavors:[],summary:null};
 if(cashRoles.includes(s.role)){
 data.formats=(await db.query("SELECT f.id,f.name,f.kind,f.target_g,f.max_flavors,p.price_minor FROM public.sale_formats f JOIN public.branch_prices p ON p.org_id=f.org_id AND p.format_id=f.id WHERE f.org_id=$1 AND p.branch_id=$2 AND f.active ORDER BY f.kind,f.name",a)).rows;
 data.registers=(await db.query("SELECT id,name FROM public.registers WHERE org_id=$1 AND branch_id=$2 AND active ORDER BY name",a)).rows;
 data.sessions=(await db.query("SELECT id,register_id,opening_minor,opened_by FROM public.cash_sessions WHERE org_id=$1 AND branch_id=$2 AND closed_at IS NULL",a)).rows;
 }
 if(counterRoles.includes(s.role)){
 data.flavors=(await db.query("SELECT id,name FROM public.items WHERE org_id=$1 AND kind='flavor' AND active ORDER BY name",[s.org_id])).rows;
 data.tickets=(await db.query("SELECT id,order_number,business_date,scan_token,payload,state,issued_at,delivered_at FROM public.preparation_tickets WHERE org_id=$1 AND branch_id=$2 AND (state IN ('pending','preparing') OR issued_at>now()-interval '24 hours') ORDER BY CASE state WHEN 'pending' THEN 0 WHEN 'preparing' THEN 1 ELSE 2 END,issued_at LIMIT 200",a)).rows;
 }else if(cashRoles.includes(s.role)){
 data.tickets=(await db.query("SELECT id,order_number,business_date,scan_token,payload,state,issued_at FROM public.preparation_tickets WHERE org_id=$1 AND branch_id=$2 AND issued_at>now()-interval '24 hours' ORDER BY issued_at DESC LIMIT 100",a)).rows;
 }
 if(['owner','manager'].includes(s.role)){
 data.catalogItems=(await db.query("SELECT id,sku,name,kind,base_unit,barcode,active FROM public.items WHERE org_id=$1 ORDER BY kind,name",[s.org_id])).rows;
 data.catalogFormats=(await db.query("SELECT f.id,f.name,f.kind,f.target_g,f.max_flavors,f.retail_item_id,f.active,p.price_minor FROM public.sale_formats f LEFT JOIN public.branch_prices p ON p.org_id=f.org_id AND p.format_id=f.id AND p.branch_id=$2 WHERE f.org_id=$1 ORDER BY f.name",a)).rows;
 }
 if(['owner','manager'].includes(s.role))data.summary=(await db.query("SELECT chegelato_private.daily_ticket_control($1,$2,(now() AT TIME ZONE $3)::date) AS result",[...a,s.timezone])).rows[0].result;
 return data;
 }));}catch(e){return failure(e)}
}
export async function POST(req){
 try{
 const expected=process.env.APP_ORIGIN;
 if(!expected||req.headers.get('origin')!==expected||!req.headers.get('content-type')?.startsWith('application/json'))throw new ApiError(403,'Origen no autorizado');
 const text=await req.text();if(text.length>120000)throw new ApiError(413,'Pedido demasiado grande');
 let p;try{p=JSON.parse(text)}catch{throw new ApiError(400,'Solicitud inválida')}
 if(!p||typeof p!=='object'||Array.isArray(p))throw new ApiError(400,'Solicitud inválida');
 return json(await withActor(async(db,s)=>{
 const a=[s.org_id,s.branch_id];let row;
 async function call(sql,args){return (await db.query(sql,args)).rows[0]?.result}
 switch(p.action){
 case 'recipe-create':
 case 'production-complete':{
  const recipe=p.action==='recipe-create';
  allow(s,recipe?['owner','manager']:['owner','manager','production']);
  if(!Array.isArray(p.inputs)||p.inputs.length<1||p.inputs.length>100)throw new ApiError(400,'Ingresá los ingredientes.');
  const inputs=p.inputs.map(x=>({item_id:uuid(x.item_id),quantity:integer(x.quantity,1)})).sort((a,b)=>a.item_id.localeCompare(b.item_id));
  if(new Set(inputs.map(x=>x.item_id)).size!==inputs.length)throw new ApiError(400,'No repitas ingredientes.');
  if(recipe)return {id:await call('SELECT chegelato_private.create_recipe($1,$2,$3,$4,$5::jsonb) AS result',[s.org_id,uuid(p.id),uuid(p.output),integer(p.expected,1),JSON.stringify(inputs)])};
  if(typeof p.code!=='string'||!p.code.trim()||p.code.length>120||typeof p.expiry!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(p.expiry))throw new ApiError(400,'Ingresá lote y vencimiento.');
  return {id:await call('SELECT chegelato_private.produce_batch($1,$2,$3,$4,$5,$6,$7,$8::date,$9::jsonb) AS result',[...a,uuid(p.id),uuid(p.recipe),p.code.trim(),integer(p.planned,1),integer(p.actual,1),p.expiry,JSON.stringify(inputs)])};
 }
 case 'inventory-minimum':{
  allow(s,['owner','manager']);
  return {minimum:await call('SELECT chegelato_private.set_stock_minimum($1,$2,$3,$4) AS result',[...a,uuid(p.item),integer(p.quantity)])};
 }
 case 'inventory-receive':{
  allow(s,['owner','manager']);
  if(typeof p.code!=='string'||!p.code.trim()||p.code.length>120||(p.expiry!=null&&(typeof p.expiry!=='string'||!/^\\d{4}-\\d{2}-\\d{2}$/.test(p.expiry))))throw new ApiError(400,'Lote o vencimiento inválido');
  return {id:await call('SELECT chegelato_private.inventory_receive($1,$2,$3,$4,$5,$6::date,$7,$8,$9) AS result',[...a,uuid(p.item),uuid(p.lot),p.code.trim(),p.expiry||null,integer(p.quantity,1),integer(p.cost),uuid(p.key)])};
 }
 case 'inventory-waste':{
  allow(s,['owner','manager']);
  if(typeof p.reason!=='string'||!p.reason.trim()||p.reason.length>500)throw new ApiError(400,'Indicá el motivo de la merma.');
  return {id:await call('SELECT chegelato_private.record_waste($1,$2,$3,$4,$5,$6,$7) AS result',[...a,uuid(p.item),uuid(p.lot),integer(p.quantity,1),p.reason.trim(),uuid(p.key)])};
 }
 case 'catalog-item':{
  allow(s,['owner','manager']);
  if(typeof p.active!=='boolean'||typeof p.name!=='string'||typeof p.sku!=='string'||typeof p.kind!=='string'||typeof p.unit!=='string'||(p.barcode!=null&&typeof p.barcode!=='string'))throw new ApiError(400,'Datos del artículo inválidos');
  return {id:await call('SELECT chegelato_private.save_catalog_item($1,$2,$3,$4,$5,$6,$7,$8,$9) AS result',[...a,uuid(p.id),p.sku,p.name,p.kind,p.unit,p.barcode||null,p.active])};
 }
 case 'catalog-format':{
  allow(s,['owner','manager']);
  if(typeof p.active!=='boolean'||typeof p.name!=='string'||typeof p.kind!=='string')throw new ApiError(400,'Datos del formato inválidos');
  return {id:await call('SELECT chegelato_private.save_catalog_format($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) AS result',[...a,uuid(p.id),p.name,p.kind,p.grams==null?null:integer(p.grams),integer(p.maxFlavors),p.retail?uuid(p.retail):null,integer(p.price),p.active])};
 }
 case 'open':allow(s,cashRoles);return {id:await call('SELECT chegelato_private.open_cash($1,$2,$3,$4,$5) AS result',[...a,uuid(p.register),uuid(p.key),integer(p.amount)])};
 case 'close':allow(s,cashRoles);return {result:await call('SELECT chegelato_private.close_cash($1,$2,$3,$4) AS result',[...a,uuid(p.session),integer(p.amount)])};
 case 'sale':
  allow(s,cashRoles);
  if(!Array.isArray(p.lines)||!Array.isArray(p.payments))throw new ApiError(400,'Pedido inválido');
  row=await call('SELECT chegelato_private.confirm_sale($1,$2,$3,$4,$5::jsonb,$6::jsonb) AS result',[...a,uuid(p.session),uuid(p.key),JSON.stringify(p.lines),JSON.stringify(p.payments)]);
  return {sale_id:row,ticket:(await db.query('SELECT id,order_number,business_date,scan_token,payload,state,issued_at FROM public.preparation_tickets WHERE org_id=$1 AND branch_id=$2 AND sale_id=$3',[...a,row])).rows[0]};
 case 'print':allow(s,cashRoles);return {ticket:await call('SELECT chegelato_private.request_ticket_print($1,$2,$3,$4) AS result',[...a,uuid(p.ticket),uuid(p.key)])};
 case 'assign':allow(s,counterRoles);if(!Array.isArray(p.flavors))throw new ApiError(400,'Sabores inválidos');return {result:await call('SELECT chegelato_private.assign_ticket_flavors($1,$2,$3,$4,$5::jsonb,$6) AS result',[...a,uuid(p.token),uuid(p.line),JSON.stringify(p.flavors),uuid(p.key)])};
 case 'advance':allow(s,counterRoles);if(!['preparing','delivered'].includes(p.state))throw new ApiError(400,'Estado inválido');return {result:await call('SELECT chegelato_private.advance_ticket($1,$2,$3,$4,$5) AS result',[...a,uuid(p.token),p.state,uuid(p.key)])};
 case 'cancel':allow(s,['owner','manager']);if(typeof p.reason!=='string'||!p.reason.trim())throw new ApiError(400,'Indicá el motivo');return {result:await call('SELECT chegelato_private.cancel_pending_cash_sale($1,$2,$3,$4,$5) AS result',[...a,uuid(p.token),p.reason,uuid(p.key)])};
 default:throw new ApiError(400,'Operación desconocida');
 }
 }));
 }catch(e){return failure(e)}
}
