'use client';
import {useState,useEffect,useRef} from 'react';
import {minor,money,integer} from '../lib/pos-core.mjs';

const kinds={flavor:'Helado',retail:'Reventa',ingredient:'Insumo',packaging:'Envase'};
const movements={receipt:'Ingreso',sale:'Venta',return:'Devolución',waste:'Merma',adjustment:'Ajuste',production_input:'Consumo de producción',production_output:'Producción',transfer_in:'Transferencia entrante',transfer_out:'Transferencia saliente'};
const nf=new Intl.NumberFormat('es-AR',{maximumFractionDigits:3});
function qty(n,u){const v=Number(n);return nf.format(v)+' '+(u==='ea'?'u.':u)}
function readQty(v,min=0){if(!/^\d+$/.test(String(v).trim()))throw Error('Ingresá una cantidad entera en la unidad indicada.');return integer(Number(v),min)}
async function fetchJson(url,body){const r=await fetch(url,body?{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body),cache:'no-store'}:{cache:'no-store'});const data=await r.json();if(!r.ok){const e=Error(data.error||'Operación no confirmada');e.status=r.status;throw e}return data}

export default function InventoryAdmin({actor,admin=true}){
 const [data,setData]=useState(null),[search,setSearch]=useState(''),[filter,setFilter]=useState('all'),[tab,setTab]=useState('items'),[form,setForm]=useState(null),[busy,setBusy]=useState(false),[error,setError]=useState(''),[notice,setNotice]=useState(''),[pending,setPending]=useState(null);
 const running=useRef(false),storageKey='cg.inventory.pending.'+actor;
 async function refresh(){try{const v=await fetchJson('/api/pos?view=inventory');setData(v);return true}catch(e){setError(e.message);return false}}
 useEffect(()=>{let saved=null;try{saved=JSON.parse(sessionStorage.getItem(storageKey)||'null')}catch{};setPending(saved);refresh()},[storageKey]);
 const itemById=id=>data?.items.find(i=>i.id===id);
 const item=itemById(form?.item),lot=data?.lots.find(l=>l.id===form?.lot&&l.item_id===form?.item);
 const isLow=i=>i.active&&Number(i.minimum_qty)>0&&Number(i.usable_qty)<Number(i.minimum_qty);
 function edit(kind,id='',lotId=''){setError('');setNotice('');setForm({kind,item:id,lot:lotId,quantity:kind==='minimum'?String(itemById(id)?.minimum_qty||0):'',code:'',expiry:'',cost:'',reason:''})}
 function patch(v){setForm(f=>({...f,...v}))}
 async function send(body){
  if(running.current)return;running.current=true;setBusy(true);setError('');setNotice('');
  try{
   if(!pending){sessionStorage.setItem(storageKey,JSON.stringify(body));setPending(body)}
   await fetchJson('/api/pos',body);
   sessionStorage.removeItem(storageKey);setPending(null);setForm(null);
   const loaded=await refresh();setNotice(loaded?'Movimiento registrado.':'Movimiento registrado. Actualizá el inventario para consultar el saldo.');
  }catch(e){
   if([400,403,409,413].includes(e.status)&&!e.message.includes('solicitud no coincide')){
    sessionStorage.removeItem(storageKey);setPending(null);
   }
   setError(e.message);
  }finally{running.current=false;setBusy(false)}
 }
 function submit(e){e.preventDefault();if(pending||busy)return;setError('');try{
  const quantity=readQty(form.quantity,form.kind==='minimum'?0:1);
  let body;
  if(form.kind==='minimum')body={action:'inventory-minimum',item:form.item,quantity};
  else if(form.kind==='receive'){
   if(!form.cost.trim())throw Error('Ingresá el costo total del lote; cero solo si realmente no tiene costo.');
   if(!form.code.trim())throw Error('Ingresá el código del lote.');
   if(item?.kind!=='packaging'&&!form.expiry)throw Error('Ingresá el vencimiento.');
   body={action:'inventory-receive',item:form.item,lot:crypto.randomUUID(),key:crypto.randomUUID(),code:form.code.trim(),expiry:form.expiry||null,quantity,cost:minor(form.cost)};
  }else{
   if(!lot||quantity>Number(lot.quantity)||!form.reason.trim())throw Error('Revisá el lote, la cantidad y el motivo.');
   if(!window.confirm('¿Registrar la merma y descontar el stock del lote seleccionado?'))return;
   body={action:'inventory-waste',item:form.item,lot:form.lot,quantity,reason:form.reason.trim(),key:crypto.randomUUID()};
  }
  send(body);
 }catch(e){setError(e.message)}}
 if(!data)return <section className="catalog"><h2>Inventario</h2>{error?<p className="error">{error}</p>:<p className="muted">Cargando existencias…</p>}<button onClick={refresh}>Reintentar</button></section>;
 const query=search.trim().toLowerCase();
 const matches=i=>i&&[i.name,i.sku,kinds[i.kind]].some(v=>String(v||'').toLowerCase().includes(query));
 const rows=data.items.filter(i=>matches(i)&&(filter==='all'||filter==='low'&&isLow(i)||filter==='expiry'&&(Number(i.expiring_qty)>0||Number(i.expired_qty)>0)||filter===i.kind));
 return <div className="inventory-admin">
 <div className="metrics inventory-metrics">{[['Artículos activos',data.items.filter(i=>i.active).length],['Bajo mínimo',data.items.filter(isLow).length],['Lotes próximos a vencer',data.lots.filter(l=>l.expires_on&&l.expires_on>=data.date&&l.expires_on<=new Date(Date.parse(data.date+'T00:00:00Z')+7*86400000).toISOString().slice(0,10)).length],['Helado reservado',qty(data.reserved_flavor_g,'g')]].map(([label,value])=><article key={label}><small>{label}</small><strong>{value}</strong></article>)}</div>
 <p className="muted">El stock utilizable excluye vencidos. La reserva de helado es global hasta que el mostrador asigna sabores; no se descuenta dos veces.</p>
 {error&&<div className="alert error" role="alert">{error}</div>}{notice&&<div className="alert good" role="status">{notice}</div>}
 {pending&&<section className="catalog"><h2>Operación sin confirmación</h2><p>Reintentá la misma solicitud para evitar duplicar ingresos o mermas.</p><button className="primary" disabled={busy} onClick={()=>send(pending)}>Reintentar operación</button></section>}
 <section className="catalog"><div className="catalog-admin-head"><div><h2>Control de existencias</h2><p className="muted">Inventario del local · {data.date}</p></div><div className="inline inventory-actions"><button disabled={busy} onClick={refresh}>Actualizar</button>{admin&&<button className="primary" disabled={busy||!!pending} onClick={()=>edit('receive')}>+ Ingreso</button>}<button disabled={busy||!!pending} onClick={()=>edit('waste')}>Registrar merma</button></div></div>
 <div className="filter">{[['items','Existencias'],['lots','Lotes y vencimientos'],['moves','Movimientos recientes']].map(([k,v])=><button key={k} className={tab===k?'active':''} onClick={()=>{setTab(k);setFilter('all')}}>{v}</button>)}</div>
 <div className="inventory-search"><input aria-label="Buscar inventario" placeholder="Buscar artículo o código…" value={search} onChange={e=>setSearch(e.target.value)}/>{tab==='items'&&<select aria-label="Filtrar existencias" value={filter} onChange={e=>setFilter(e.target.value)}><option value="all">Todos los artículos</option><option value="low">Bajo mínimo</option><option value="expiry">Vencidos o próximos a vencer</option>{Object.entries(kinds).map(([k,v])=><option key={k} value={k}>{v}</option>)}</select>}</div>
 {tab==='items'&&<div>{rows.map(i=><div className="inventory-entry" key={i.id}><div><strong>{i.name}</strong><small>{i.sku} · {kinds[i.kind]}</small><small>Mínimo: {qty(i.minimum_qty,i.base_unit)}{Number(i.expiring_qty)>0?' · Próximo a vencer: '+qty(i.expiring_qty,i.base_unit):''}</small></div><div className="inventory-amount"><b>{qty(i.usable_qty,i.base_unit)}</b><small>Utilizable · total {qty(i.total_qty,i.base_unit)}</small>{Number(i.expired_qty)>0&&<small className="inventory-expired">Vencido: {qty(i.expired_qty,i.base_unit)}</small>}</div><span className={'pill '+(!i.active?'cancelled':isLow(i)?'pending':'delivered')}>{!i.active?'Inactivo':isLow(i)?'Bajo mínimo':'Disponible'}</span>{admin&&<button disabled={busy||!!pending} onClick={()=>edit('minimum',i.id)}>Mínimo</button>}</div>)}{!rows.length&&<p className="empty">No hay artículos en esta vista.</p>}</div>}
 {tab==='lots'&&<div>{data.lots.filter(l=>matches(itemById(l.item_id))||query&&l.lot_code.toLowerCase().includes(query)).map(l=>{const i=itemById(l.item_id);return <div className="inventory-entry" key={l.id}><div><strong>{i?.name} · {l.lot_code}</strong><small>Vence: {l.expires_on||'Sin vencimiento'}</small></div><div className="inventory-amount"><b>{qty(l.quantity,i?.base_unit)}</b>{admin&&<small>{l.total_cost_minor==null?'Costo no registrado':'Costo original: '+money(l.total_cost_minor)}</small>}</div><span className={'pill '+(l.expires_on&&l.expires_on<data.date?'cancelled':'delivered')}>{l.expires_on&&l.expires_on<data.date?'Vencido':'Vigente'}</span><button disabled={busy||!!pending} onClick={()=>edit('waste',l.item_id,l.id)}>Merma</button></div>})}{!data.lots.length&&<p className="empty">No hay lotes con saldo.</p>}</div>}
 {tab==='moves'&&<div>{data.movements.filter(m=>matches(itemById(m.item_id))||query&&m.lot_code.toLowerCase().includes(query)).map(m=>{const i=itemById(m.item_id);return <div className="inventory-entry inventory-move" key={m.id}><div><strong>{i?.name} · {movements[m.kind]||m.kind}</strong><small>{m.lot_code} · {new Date(m.occurred_at).toLocaleString('es-AR',{timeZone:'America/Argentina/Mendoza'})}</small><small>{m.reason}</small></div><b className={Number(m.delta)<0?'inventory-expired':'delivered-text'}>{Number(m.delta)>0?'+':''}{qty(m.delta,i?.base_unit)}</b></div>})}{!data.movements.length&&<p className="empty">No hay movimientos registrados.</p>}<p className="muted">Se muestran hasta los últimos 100 movimientos.</p></div>}
 </section>
 {form&&<section className="catalog catalog-edit"><div className="catalog-admin-head"><h2>{form.kind==='receive'?'Ingreso de mercadería':form.kind==='waste'?'Registrar merma':'Stock mínimo'}</h2><button disabled={busy||!!pending} onClick={()=>setForm(null)}>Cerrar</button></div><form className="catalog-form" onSubmit={submit}>
 <label>Artículo<select required disabled={busy||!!pending} value={form.item} onChange={e=>patch({item:e.target.value,lot:''})}><option value="">Seleccionar</option>{data.items.filter(i=>form.kind!=='receive'||i.active).map(i=><option value={i.id} key={i.id}>{i.name} ({i.base_unit})</option>)}</select></label>
 {form.kind==='waste'&&<label>Lote<select required disabled={busy||!!pending} value={form.lot} onChange={e=>patch({lot:e.target.value})}><option value="">Seleccionar</option>{data.lots.filter(l=>l.item_id===form.item).map(l=><option key={l.id} value={l.id}>{l.lot_code} · {qty(l.quantity,item?.base_unit)}</option>)}</select></label>}
 <label>{form.kind==='minimum'?'Cantidad mínima':'Cantidad'} ({item?.base_unit||'unidad base'})<input required type="number" min={form.kind==='minimum'?0:1} step="1" disabled={busy||!!pending} value={form.quantity} onChange={e=>patch({quantity:e.target.value})}/></label>
 {form.kind==='receive'&&<><label>Código del lote<input required maxLength={120} disabled={busy||!!pending} value={form.code} onChange={e=>patch({code:e.target.value})}/></label><label>Vencimiento<input type="date" min={data.date} required={!!item&&item.kind!=='packaging'} disabled={busy||!!pending} value={form.expiry} onChange={e=>patch({expiry:e.target.value})}/></label><label>Costo total del lote ($)<input required inputMode="decimal" disabled={busy||!!pending} value={form.cost} onChange={e=>patch({cost:e.target.value})}/></label></>}
 {form.kind==='waste'&&<label className="catalog-wide">Motivo<input required maxLength={500} disabled={busy||!!pending} value={form.reason} onChange={e=>patch({reason:e.target.value})}/></label>}
 {form.kind==='minimum'&&<p className="muted catalog-wide">Un mínimo de cero desactiva la alerta. No cambia el stock.</p>}
 <div className="catalog-wide"><button className="primary" disabled={busy||!!pending}>{busy?'Guardando…':'Confirmar'}</button></div></form></section>}
 </div>;
}
