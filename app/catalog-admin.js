'use client';
import {useState} from 'react';
import {minor,money} from '../lib/pos-core.mjs';

const kinds={flavor:'Sabor de helado',retail:'Producto de reventa',ingredient:'Insumo',packaging:'Envase'};
const units={g:'Gramos',ml:'Mililitros',ea:'Unidades'};
const newItem=()=>({id:crypto.randomUUID(),name:'',sku:'',kind:'flavor',base_unit:'g',barcode:'',active:true,fresh:true});
const newFormat=()=>({id:crypto.randomUUID(),name:'',kind:'fixed_weight',target_g:'250',max_flavors:'3',retail_item_id:'',price:'',active:true,fresh:true});
export default function CatalogAdmin({items,formats,busy,onSave}){
 const [tab,setTab]=useState('formats'),[search,setSearch]=useState(''),[edit,setEdit]=useState(null),[error,setError]=useState('');
 const isFormat=tab==='formats';
 function open(row){setError('');setEdit(row?{...row,price:row.price_minor==null?'':(Number(row.price_minor)/100).toFixed(2),fresh:false}:isFormat?newFormat():newItem())}
 function patch(values){setEdit(v=>({...v,...values}))}
 function chooseTab(value){setTab(value);setEdit(null);setSearch('');setError('')}
 async function submit(e){
  e.preventDefault();setError('');
  try{
   let body;
   if(isFormat){
    if(!edit.price.trim())throw Error('Ingresá un precio.');
    const grams=edit.kind==='unit'?null:Number(edit.target_g),max=edit.kind==='unit'?0:Number(edit.max_flavors);
    if(edit.kind==='fixed_weight'&&(!Number.isInteger(grams)||grams<1||!Number.isInteger(max)||max<1||max>20))throw Error('Revisá el peso y la cantidad de sabores.');
    if(edit.kind==='unit'&&!edit.retail_item_id)throw Error('Seleccioná un artículo de reventa.');
    body={action:'catalog-format',id:edit.id,name:edit.name,kind:edit.kind,grams,maxFlavors:max,retail:edit.kind==='unit'?edit.retail_item_id:null,price:minor(edit.price),active:edit.active};
   }else body={action:'catalog-item',id:edit.id,name:edit.name,sku:edit.sku,kind:edit.kind,unit:edit.base_unit,barcode:edit.barcode||null,active:edit.active};
   await onSave(body);setEdit(null);
  }catch(e){setError(e.message)}
 }
 const rows=(isFormat?formats:items).filter(r=>[r.name,r.sku,r.barcode,kinds[r.kind]].some(v=>String(v||'').toLowerCase().includes(search.toLowerCase())));
 return <div className="catalog-admin"><div className="filter"><button className={isFormat?'active':''} disabled={busy} onClick={()=>chooseTab('formats')}>Formatos y precios</button><button className={!isFormat?'active':''} disabled={busy} onClick={()=>chooseTab('items')}>Sabores e insumos</button></div>
 <section className="catalog"><div className="catalog-admin-head"><div><h2>{isFormat?'Catálogo de venta':'Artículos de inventario'}</h2><p className="muted">{isFormat?'Configurá lo que aparece en caja.':'Administrá sabores, productos, insumos y envases.'}</p></div><button className="primary" disabled={busy} onClick={()=>open(null)}>{isFormat?'+ Nuevo formato':'+ Nuevo artículo'}</button></div>
 <input className="catalog-search" aria-label="Buscar catálogo" placeholder="Buscar por nombre o código…" value={search} onChange={e=>setSearch(e.target.value)}/>
 <div className="catalog-table">{rows.map(r=><div className="catalog-entry" key={r.id}><div><strong>{r.name}</strong><small>{isFormat?(r.kind==='unit'?'Por unidad':r.kind==='fixed_weight'?r.target_g+' g · hasta '+r.max_flavors+' sabores':'Peso variable'):(r.sku+' · '+(kinds[r.kind]||r.kind)+' · '+units[r.base_unit])}</small></div>{isFormat&&<b>{r.price_minor==null?'Sin precio':money(r.price_minor)}</b>}<span className={'pill '+(r.active?'delivered':'cancelled')}>{r.active?'Activo':'Inactivo'}</span><button disabled={busy||r.kind==='variable_weight'} onClick={()=>open(r)}>Editar</button></div>)}{!rows.length&&<p className="empty">No hay resultados.</p>}</div></section>
 {edit&&<section className="catalog catalog-edit"><div className="catalog-admin-head"><div><h2>{edit.fresh?'Nuevo':'Editar'} {isFormat?'formato':'artículo'}</h2><p className="muted">Los cambios quedan registrados en auditoría.</p></div><button disabled={busy} onClick={()=>{setEdit(null);setError('')}}>Cerrar</button></div><form onSubmit={submit} className="catalog-form">
 <label>Nombre<input required maxLength={120} value={edit.name} onChange={e=>patch({name:e.target.value})}/></label>
 {isFormat?<><label>Tipo<select disabled={!edit.fresh||busy} value={edit.kind} onChange={e=>patch({kind:e.target.value})}><option value="fixed_weight">Helado · peso fijo</option><option value="unit">Producto por unidad</option></select></label>{edit.kind==='unit'?<label>Artículo de inventario<select required disabled={!edit.fresh||busy} value={edit.retail_item_id||''} onChange={e=>patch({retail_item_id:e.target.value})}><option value="">Elegir artículo</option>{items.filter(i=>i.kind==='retail'&&(i.active||i.id===edit.retail_item_id)).map(i=><option value={i.id} key={i.id}>{i.name}</option>)}</select></label>:<><label>Peso (g)<input required disabled={!edit.fresh||busy} type="number" min="1" max="20000" value={edit.target_g} onChange={e=>patch({target_g:e.target.value})}/></label><label>Máximo de sabores<input required disabled={!edit.fresh||busy} type="number" min="1" max="20" value={edit.max_flavors} onChange={e=>patch({max_flavors:e.target.value})}/></label></>}<label>Precio ($)<input required inputMode="decimal" value={edit.price} onChange={e=>patch({price:e.target.value})}/></label></>:<><label>Código SKU<input required maxLength={60} value={edit.sku} onChange={e=>patch({sku:e.target.value})}/></label><label>Tipo<select disabled={!edit.fresh||busy} value={edit.kind} onChange={e=>patch({kind:e.target.value,base_unit:e.target.value==='flavor'?'g':e.target.value==='ingredient'?'g':'ea'})}>{Object.entries(kinds).map(([k,v])=><option key={k} value={k}>{v}</option>)}</select></label><label>Unidad<select disabled={!edit.fresh||edit.kind!=='ingredient'||busy} value={edit.base_unit} onChange={e=>patch({base_unit:e.target.value})}>{Object.entries(units).map(([k,v])=><option key={k} value={k}>{v}</option>)}</select></label><label>Código de barras (opcional)<input maxLength={80} value={edit.barcode||''} onChange={e=>patch({barcode:e.target.value})}/></label></>}
 <label className="catalog-active"><input type="checkbox" checked={edit.active} onChange={e=>patch({active:e.target.checked})}/> Activo</label>
 {!edit.fresh&&<p className="muted catalog-wide">{isFormat?'Para cambiar el peso o la cantidad de sabores, creá un nuevo formato.':'El tipo y la unidad se conservan para proteger el historial de inventario.'}</p>}{error&&<p className="error catalog-wide" role="alert">{error}</p>}<div className="catalog-wide"><button className="primary" disabled={busy}>{busy?'Guardando…':'Guardar cambios'}</button></div></form></section>}
 </div>
}