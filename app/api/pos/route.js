import {withActor,ApiError} from '../../../lib/db';
import {uuid,integer,UUID} from '../../../lib/pos-core.mjs';
export const runtime='nodejs';
export const dynamic='force-dynamic';
const cashRoles=['owner','manager','cashier'],counterRoles=['owner','manager','production','counter'];
function allow(s,roles){if(!roles.includes(s.role))throw new ApiError(403,'Operación no autorizada')}
const json=(v,status=200)=>Response.json(v,{status,headers:{'Cache-Control':'no-store'}});
function failure(e){
 if(e instanceof ApiError)return json({error:e.message},e.status);
 if(e.code==='42501')return json({error:'Operación no autorizada'},403);
 const messages={'Invalid physical audit':'Revisá la fecha y los números de los tickets.','Duplicate or invalid physical tickets':'Hay tickets repetidos o inválidos.','Unknown or cancelled physical ticket':'Algún número no corresponde a una venta confirmada de esa fecha.','Ticket already physically audited':'El ticket ya fue cotejado físicamente.','Invalid physical stock':'Revisá los sabores y cantidades.','No physical stock pending':'No hay stock pendiente de conciliar para esos tickets.','Physical grams must match sold weight':'Los gramos deben coincidir con el peso nominal pendiente de los tickets.','Invalid finance period':'Seleccioná un período válido de hasta 366 días, sin fechas futuras.','Invalid finance operation':'Revisá el importe, motivo y medio de pago.','Insufficient cash balance':'El efectivo disponible no alcanza para ese movimiento.','Staff email unavailable':'No hay una cuenta habilitable con ese correo. Debe registrarse y verificarlo primero.','Invalid staff data':'Revisá el correo y el rol.','Owner protected':'La cuenta propietaria está protegida.','Staff member not found':'El empleado no pertenece al local.','Staff assigned elsewhere':'La cuenta ya pertenece a otro local.','Receipt exceeds order':'La cantidad recibida supera el saldo del pedido.','Expired purchase lot':'No se puede ingresar un lote vencido.','Food lot expiry required':'El lote de alimento requiere vencimiento.','Order not receivable':'La orden ya no admite recepciones.','Order already completed':'La orden ya está completada.','Invalid supplier':'Revisá el proveedor.','Closure reason required':'Indicá un motivo para cerrar el saldo.','Item not ordered':'El artículo no pertenece a esta orden.','Insufficient ingredient stock':'No hay suficiente stock de ingredientes vigente.','Missing cost for consumed lot':'Un lote de ingrediente no tiene costo registrado.','Valid output expiry required':'Ingresá un vencimiento válido del helado terminado.','Invalid output flavor':'El sabor debe estar activo.','Invalid ingredient':'El ingrediente debe estar activo.','Invalid actual input':'Revisá las cantidades consumidas.','Input list must match recipe':'Los ingredientes deben coincidir con la receta.','Recipe not found':'Receta no encontrada.','Invalid recipe':'Revisá los datos de la receta.','Valid stock expiry required':'Ingresá un vencimiento válido. Los alimentos no pueden ingresar vencidos.','Invalid stock minimum':'Revisá el mínimo de stock.','Insufficient lot stock':'La cantidad supera las existencias del lote.','Invalid receipt':'Revisá los datos del ingreso.','Invalid waste':'Ingresá una cantidad y motivo válidos.','Invalid item':'El artículo no está activo.','Invalid catalog item':'Revisá los datos del artículo.','Invalid sale format':'Revisá el peso, sabores y precio.','Invalid retail item':'Seleccioná un artículo de reventa activo.','Deactivate linked formats first':'Desactivá primero los formatos vinculados.','Item kind and unit are immutable':'El tipo y la unidad no pueden modificarse.','Format structure is immutable':'Creá un nuevo formato para modificar peso o cantidad de sabores.','Payments do not match sale':'El precio cambió o el pago no coincide. Revisá la operación.','Insufficient stock for reserved flavors':'Stock insuficiente para el pedido.','Insufficient unexpired stock':'Stock disponible insuficiente.','Cash session not open':'La caja está cerrada.','Already delivered':'El pedido ya fue entregado.','Choose flavors before preparation':'Asigná primero todos los sabores.','Idempotency conflict':'La solicitud no coincide con la operación original.','Ticket not found':'Ticket no encontrado.','Invalid transition':'El pedido no admite ese cambio de estado.'};
 if(messages[e.message])return json({error:messages[e.message]},409);
 if(e.code==='23505')return json({error:'La operación ya existe o la caja está abierta.'},409);
 if(e.code==='P0001'||e.code==='23514'||e.code==='22P02')return json({error:'Operación rechazada por las reglas del sistema.'},409);
 console.error('pos failure',e.code||e.name);return json({error:'No se pudo confirmar la operación. Reintentá con la misma solicitud.'},500);
}
export async function GET(req){
 try{return json(await withActor(async(db,s)=>{
 if(new URL(req.url).searchParams.get('view')==='sales-export'){
 allow(s,['owner','manager']);
 const q=new URL(req.url).searchParams,from=q.get('from'),to=q.get('to');
 if(!/^\d{4}-\d{2}-\d{2}$/.test(from||'')||!/^\d{4}-\d{2}-\d{2}$/.test(to||''))throw new ApiError(400,'Período inválido.');
 const check=(await db.query("SELECT ($2::date-$1::date) BETWEEN 0 AND 365 AND $2::date<=(now() AT TIME ZONE $3)::date valid",[from,to,s.timezone])).rows[0].valid;
 if(!check)throw new ApiError(400,'Seleccioná hasta 366 días, sin fechas futuras.');
 const rows=(await db.query("SELECT t.business_date::text,t.order_number,s.status,s.total_minor,t.physical_checked_at IS NOT NULL checked,COALESCE(sum(p.amount_minor) FILTER(WHERE p.method='cash'),0) cash_minor,COALESCE(sum(p.amount_minor) FILTER(WHERE p.method='card'),0) card_minor,COALESCE(sum(p.amount_minor) FILTER(WHERE p.method='transfer'),0) transfer_minor,COALESCE(sum(p.amount_minor) FILTER(WHERE p.method='qr'),0) qr_minor,COALESCE(sum(p.amount_minor) FILTER(WHERE p.method='other'),0) other_minor FROM public.sales s JOIN public.preparation_tickets t ON (t.org_id,t.branch_id,t.sale_id)=(s.org_id,s.branch_id,s.id) LEFT JOIN public.payments p ON (p.org_id,p.branch_id,p.sale_id)=(s.org_id,s.branch_id,s.id) WHERE s.org_id=$1 AND s.branch_id=$2 AND t.business_date BETWEEN $3::date AND $4::date AND s.status IN ('confirmed','voided') GROUP BY t.business_date,t.order_number,s.status,s.total_minor,t.physical_checked_at ORDER BY t.business_date,t.order_number LIMIT 10001",[s.org_id,s.branch_id,from,to])).rows;
 if(rows.length>10000)throw new ApiError(413,'Más de 10.000 ventas. Elegí un período más corto.');
 return {sales:rows};
 }
 if(new URL(req.url).searchParams.get('view')==='physical'){
 allow(s,['owner','manager']);
 const q=new URL(req.url).searchParams;
 const day=(await db.query("SELECT (now() AT TIME ZONE $1)::date::text AS day",[s.timezone])).rows[0].day;
 const date=q.get('date')||day;
 if(!/^\d{4}-\d{2}-\d{2}$/.test(date))throw new ApiError(400,'Fecha inválida.');
 return (await db.query('SELECT chegelato_private.physical_snapshot($1,$2,$3::date) AS result',[s.org_id,s.branch_id,date])).rows[0].result;
 }
 if(new URL(req.url).searchParams.get('view')==='ticket'){
 allow(s,counterRoles);
 const value=(new URL(req.url).searchParams.get('q')||'').trim().toLowerCase();
 const args=[s.org_id,s.branch_id],isToken=UUID.test(value);
 if(!isToken&&!/^[0-9]{1,15}$/.test(value))throw new ApiError(400,'Ingresá el número de pedido o su QR.');
 const result=await db.query("SELECT id,order_number,business_date,scan_token,payload,state,issued_at,delivered_at,physical_checked_at FROM public.preparation_tickets WHERE org_id=$1 AND branch_id=$2 AND "+(isToken?"scan_token=$3::uuid":"order_number=$3::bigint AND business_date=(now() AT TIME ZONE $4)::date"),isToken?[...args,value]:[...args,value,s.timezone]);
 if(result.rows.length!==1)throw new ApiError(404,'Pedido no encontrado. Para pedidos de días anteriores, usá el QR.');
 return {ticket:result.rows[0]};
 }
 if(new URL(req.url).searchParams.get('view')==='finance'){
 allow(s,['owner','manager']);
 const q=new URL(req.url).searchParams;
 const day=(await db.query("SELECT (now() AT TIME ZONE $1)::date::text AS day",[s.timezone])).rows[0].day;
 const from=q.get('from')||day.slice(0,8)+'01',to=q.get('to')||day;
 if(!/^\d{4}-\d{2}-\d{2}$/.test(from)||!/^\d{4}-\d{2}-\d{2}$/.test(to))throw new ApiError(400,'Fecha inválida.');
 return (await db.query('SELECT chegelato_private.finance_snapshot($1,$2,$3::date,$4::date) AS result',[s.org_id,s.branch_id,from,to])).rows[0].result;
 }
 if(new URL(req.url).searchParams.get('view')==='staff'){
 allow(s,['owner']);
 return {staff:(await db.query('SELECT chegelato_private.staff_list($1,$2) AS result',[s.org_id,s.branch_id])).rows[0].result};
 }
 if(new URL(req.url).searchParams.get('view')==='purchases'){
 allow(s,['owner','manager']);
 const args=[s.org_id,s.branch_id];
 const day=(await db.query("SELECT (now() AT TIME ZONE $1)::date::text AS day",[s.timezone])).rows[0].day;
 const suppliers=(await db.query("SELECT id,name,tax_id,contact_name,phone,email,active FROM public.suppliers WHERE org_id=$1 ORDER BY name",[s.org_id])).rows;
 const items=(await db.query("SELECT id,name,kind,base_unit,active FROM public.items WHERE org_id=$1 ORDER BY name",[s.org_id])).rows;
 const orders=(await db.query("SELECT p.id,p.order_number,p.status,p.expected_on::text,p.created_at,p.close_reason,s.name AS supplier,COALESCE((SELECT jsonb_agg(jsonb_build_object('item_id',l.item_id,'name',l.item_name,'unit',l.base_unit,'ordered',l.ordered_qty,'received',l.received_qty,'ordered_cost',l.ordered_cost_minor,'received_cost',l.received_cost_minor) ORDER BY l.item_name) FROM public.purchase_order_lines l WHERE (l.org_id,l.branch_id,l.order_id)=(p.org_id,p.branch_id,p.id)),'[]'::jsonb) AS lines FROM public.purchase_orders p JOIN public.suppliers s ON (s.org_id,s.id)=(p.org_id,p.supplier_id) WHERE p.org_id=$1 AND p.branch_id=$2 AND (p.status IN ('open','partial') OR p.created_at>=now()-interval '90 days') ORDER BY CASE WHEN p.status IN ('open','partial') THEN 0 ELSE 1 END,p.created_at DESC",args)).rows;
 const receipts=(await db.query("SELECT r.id,r.order_id,r.document_ref,r.received_at,p.order_number,COALESCE((SELECT jsonb_agg(jsonb_build_object('name',l.item_name,'unit',l.base_unit,'quantity',x.quantity,'cost',x.cost_minor,'supplier_lot',x.supplier_lot_code,'expires_on',sl.expires_on) ORDER BY l.item_name,x.lot_id) FROM public.purchase_receipt_lines x JOIN public.purchase_order_lines l ON (l.org_id,l.branch_id,l.order_id,l.item_id)=(x.org_id,x.branch_id,x.order_id,x.item_id) JOIN public.stock_lots sl ON (sl.org_id,sl.branch_id,sl.item_id,sl.id)=(x.org_id,x.branch_id,x.item_id,x.lot_id) WHERE (x.org_id,x.branch_id,x.receipt_id)=(r.org_id,r.branch_id,r.id)),'[]'::jsonb) AS lines FROM public.purchase_receipts r JOIN public.purchase_orders p ON (p.org_id,p.branch_id,p.id)=(r.org_id,r.branch_id,r.order_id) WHERE r.org_id=$1 AND r.branch_id=$2 ORDER BY r.received_at DESC LIMIT 100",args)).rows;
 const summary=(await db.query("SELECT chegelato_private.purchase_summary($1,$2) AS result",args)).rows[0].result;
 return {day,suppliers,items,orders,receipts,summary};
 }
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
 allow(s,['owner','manager','stock']);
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
 data.tickets=(await db.query("SELECT id,order_number,business_date,scan_token,payload,state,issued_at,delivered_at,physical_checked_at FROM public.preparation_tickets WHERE org_id=$1 AND branch_id=$2 AND (state IN ('pending','preparing') OR issued_at>now()-interval '24 hours') ORDER BY CASE state WHEN 'pending' THEN 0 WHEN 'preparing' THEN 1 ELSE 2 END,issued_at LIMIT 200",a)).rows;
 }else if(cashRoles.includes(s.role)){
 data.tickets=(await db.query("SELECT id,order_number,business_date,scan_token,payload,state,issued_at,physical_checked_at FROM public.preparation_tickets WHERE org_id=$1 AND branch_id=$2 AND issued_at>now()-interval '24 hours' ORDER BY issued_at DESC LIMIT 100",a)).rows;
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
 case 'physical-audit':
 case 'physical-stock':{
  allow(s,['owner','manager']);
  if(typeof p.date!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(p.date))throw new ApiError(400,'Fecha inválida.');
  if(p.action==='physical-audit'){
   if(!Array.isArray(p.numbers)||p.numbers.length<1||p.numbers.length>1000)throw new ApiError(400,'Ingresá entre 1 y 1000 números.');
   const numbers=p.numbers.map(n=>integer(n,1)).sort((a,b)=>a-b);
   if(new Set(numbers).size!==numbers.length)throw new ApiError(400,'Hay números repetidos.');
   return {id:await call('SELECT chegelato_private.physical_reconcile($1,$2,$3,$4::date,$5::jsonb) AS result',[...a,uuid(p.id),p.date,JSON.stringify(numbers)])};
  }
  if(!Array.isArray(p.inputs)||p.inputs.length<1||p.inputs.length>100)throw new ApiError(400,'Ingresá los sabores consumidos.');
  const inputs=p.inputs.map(x=>({item_id:uuid(x.item_id),quantity:integer(x.quantity,1)})).sort((a,b)=>a.item_id.localeCompare(b.item_id));
  return {id:await call('SELECT chegelato_private.settle_physical_stock($1,$2,$3,$4::date,$5::jsonb) AS result',[...a,uuid(p.id),p.date,JSON.stringify(inputs)])};
 }
 case 'finance-record':{
  allow(s,['owner','manager']);
  if(typeof p.reason!=='string'||!p.reason.trim()||p.reason.trim().length>500||!['expense','deposit','withdrawal'].includes(p.kind)||!['cash','card','transfer','qr','other'].includes(p.method)||!['electricity','rent','payroll','maintenance','services','taxes','fees','other','cash_transfer'].includes(p.category))throw new ApiError(400,'Revisá los datos del movimiento.');
  return {id:await call('SELECT chegelato_private.record_finance_operation($1,$2,$3,$4,$5,$6,$7,$8,$9) AS result',[...a,uuid(p.id),p.kind,p.method,integer(p.amount,1),p.category,p.reason.trim(),p.session?uuid(p.session):null])};
 }
 case 'staff-save':{
  allow(s,['owner']);
  if(typeof p.email!=='string'||p.email.trim().length>254||!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(p.email.trim())||!['manager','cashier','counter','production','stock'].includes(p.role)||typeof p.active!=='boolean')throw new ApiError(400,'Revisá correo, rol y estado.');
  return {id:await call('SELECT chegelato_private.staff_save($1,$2,$3,$4,$5) AS result',[...a,p.email.trim(),p.role,p.active])};
 }
 case 'supplier-create':
 case 'purchase-open':
 case 'purchase-receive':
 case 'purchase-close':{
  allow(s,['owner','manager']);
  const str=(v,max,required=false)=>{if(v==null&&!required)return null;if(typeof v!=='string'||v.trim().length>max||(required&&!v.trim()))throw new ApiError(400,'Revisá los campos de compras.');return v.trim()||null};
  const date=v=>{if(v==null||v==='')return null;if(typeof v!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(v))throw new ApiError(400,'Fecha inválida');return v};
  if(p.action==='supplier-create')return {id:await call('SELECT chegelato_private.create_supplier($1,$2,$3,$4,$5,$6,$7) AS result',[s.org_id,uuid(p.id),str(p.name,160,true),str(p.taxId,40),str(p.contact,120),str(p.phone,80),str(p.email,160)])};
  if(p.action==='purchase-close')return {state:await call('SELECT chegelato_private.close_purchase_balance($1,$2,$3,$4,$5) AS result',[...a,uuid(p.order),str(p.reason,500,true),uuid(p.key)])};
  if(!Array.isArray(p.lines)||p.lines.length<1||p.lines.length>200)throw new ApiError(400,'Ingresá los artículos.');
  if(p.action==='purchase-open'){
   const lines=p.lines.map(x=>({item_id:uuid(x.item_id),quantity:integer(x.quantity,1),total_cost_minor:integer(x.total_cost_minor)}));
   if(new Set(lines.map(x=>x.item_id)).size!==lines.length)throw new ApiError(400,'No repitas artículos en la orden.');
   return {id:await call('SELECT chegelato_private.open_purchase_order($1,$2,$3,$4,$5::date,$6::jsonb) AS result',[...a,uuid(p.id),uuid(p.supplier),date(p.expected),JSON.stringify(lines)])};
  }
  const lines=p.lines.map(x=>({item_id:uuid(x.item_id),lot_id:uuid(x.lot_id),quantity:integer(x.quantity,1),supplier_lot_code:str(x.supplier_lot_code,120,true),expires_on:date(x.expires_on)}));
  return {id:await call('SELECT chegelato_private.receive_purchase($1,$2,$3,$4,$5,$6::jsonb) AS result',[...a,uuid(p.order),uuid(p.id),str(p.document,160,true),JSON.stringify(lines)])};
 }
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
  if(typeof p.code!=='string'||!p.code.trim()||p.code.length>120||(p.expiry!=null&&(typeof p.expiry!=='string'||!/^\d{4}-\d{2}-\d{2}$/.test(p.expiry))))throw new ApiError(400,'Lote o vencimiento inválido');
  return {id:await call('SELECT chegelato_private.inventory_receive($1,$2,$3,$4,$5,$6::date,$7,$8,$9) AS result',[...a,uuid(p.item),uuid(p.lot),p.code.trim(),p.expiry||null,integer(p.quantity,1),integer(p.cost),uuid(p.key)])};
 }
 case 'inventory-waste':{
  allow(s,['owner','manager','stock']);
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
  return {sale_id:row,ticket:(await db.query('SELECT id,order_number,business_date,scan_token,payload,state,issued_at,physical_checked_at FROM public.preparation_tickets WHERE org_id=$1 AND branch_id=$2 AND sale_id=$3',[...a,row])).rows[0]};
 case 'print':allow(s,cashRoles);return {ticket:await call('SELECT chegelato_private.request_ticket_print($1,$2,$3,$4) AS result',[...a,uuid(p.ticket),uuid(p.key)])};
 case 'assign':allow(s,counterRoles);if(!Array.isArray(p.flavors))throw new ApiError(400,'Sabores inválidos');return {result:await call('SELECT chegelato_private.assign_ticket_flavors($1,$2,$3,$4,$5::jsonb,$6) AS result',[...a,uuid(p.token),uuid(p.line),JSON.stringify(p.flavors),uuid(p.key)])};
 case 'advance':allow(s,counterRoles);if(!['preparing','delivered'].includes(p.state))throw new ApiError(400,'Estado inválido');return {result:await call('SELECT chegelato_private.advance_ticket($1,$2,$3,$4,$5) AS result',[...a,uuid(p.token),p.state,uuid(p.key)])};
 case 'cancel':allow(s,['owner','manager']);if(typeof p.reason!=='string'||!p.reason.trim())throw new ApiError(400,'Indicá el motivo');return {result:await call('SELECT chegelato_private.cancel_pending_cash_sale($1,$2,$3,$4,$5) AS result',[...a,uuid(p.token),p.reason,uuid(p.key)])};
 default:throw new ApiError(400,'Operación desconocida');
 }
 }));
 }catch(e){return failure(e)}
}
