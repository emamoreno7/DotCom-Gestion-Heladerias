'use client';
import {useEffect,useRef,useState} from 'react';
const roles={owner:'Propietario',manager:'Administrador',cashier:'Caja',counter:'Mostrador',production:'Producción',stock:'Inventario'};
const descriptions={owner:'Control total y administración de empleados.',manager:'Operación y administración del negocio, sin gestión de personal.',cashier:'Ventas, cobros y tickets.',counter:'Asignación de sabores, preparación y entrega.',production:'Recetas existentes, elaboración y consumo de ingredientes; también mostrador.',stock:'Existencias, lotes y mermas, sin costos.'};
async function request(body){const r=await fetch(body?'/api/pos':'/api/pos?view=staff',body?{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body),cache:'no-store'}:{cache:'no-store'});const v=await r.json();if(!r.ok)throw Error(v.error||'Operación no confirmada');return v}
export default function StaffAdmin({actor}){
 const [data,setData]=useState(null),[search,setSearch]=useState(''),[form,setForm]=useState(null),[busy,setBusy]=useState(false),[error,setError]=useState(''),[notice,setNotice]=useState('');
 const running=useRef(false);
 async function refresh(){try{setData(await request());return true}catch(e){setError(e.message);return false}}
 useEffect(()=>{refresh()},[actor]);
 function edit(s){setError('');setNotice('');setForm(s?{email:s.email,role:s.role,active:s.active,existing:true}:{email:'',role:'cashier',active:true,existing:false})}
 async function submit(e){e.preventDefault();if(running.current||!form)return;if(form.existing&&!form.active&&!window.confirm('¿Suspender el acceso de este empleado? Se conservará el historial.'))return;
 running.current=true;setBusy(true);setError('');setNotice('');
 try{await request({action:'staff-save',email:form.email,role:form.role,active:form.active});setForm(null);const ok=await refresh();setNotice(ok?'Permisos actualizados.':'Permisos guardados. Actualizá la lista.')}catch(e){setError(e.message)}finally{running.current=false;setBusy(false)}
 }
 if(!data)return <section className="catalog"><h2>Personal</h2><p>{error||'Cargando personal…'}</p><button onClick={refresh}>Actualizar</button></section>;
 const rows=data.staff.filter(s=>[s.name,s.email,roles[s.role]].some(v=>String(v||'').toLowerCase().includes(search.trim().toLowerCase())));
 return <div className="inventory-admin">
 <div className="metrics inventory-metrics">{[['Personal registrado',data.staff.length],['Accesos habilitados',data.staff.filter(s=>s.active&&s.verified&&!s.banned).length],['Suspendidos o bloqueados',data.staff.filter(s=>!s.active||!s.verified||s.banned).length]].map(([l,v])=><article key={l}><small>{l}</small><strong>{v}</strong></article>)}</div>
 {error&&<div className="alert error" role="alert">{error}</div>}{notice&&<div className="alert good" role="status">{notice}</div>}
 <section className="catalog"><div className="catalog-admin-head"><div><h2>Equipo de trabajo</h2><p className="muted">Cada persona tiene su propio acceso. El propietario asigna permisos.</p></div><div className="inline inventory-actions"><button disabled={busy} onClick={refresh}>Actualizar</button><button className="primary" disabled={busy} onClick={()=>edit()}>+ Habilitar empleado</button></div></div>
 <input className="catalog-search" placeholder="Buscar por nombre, correo o rol…" aria-label="Buscar personal" value={search} onChange={e=>setSearch(e.target.value)}/>
 {rows.map(s=><div className="inventory-entry staff-entry" key={s.id}><div><strong>{s.name||s.email}</strong><small>{s.email}</small></div><div><strong>{roles[s.role]||s.role}</strong><small>{descriptions[s.role]}</small></div><span className={'pill '+(s.active&&s.verified&&!s.banned?'delivered':'cancelled')}>{s.banned?'Bloqueado':!s.verified?'Sin verificar':s.active?'Activo':'Suspendido'}</span>{s.role!=='owner'&&<button disabled={busy} onClick={()=>edit(s)}>Editar acceso</button>}</div>)}{!rows.length&&<p className="empty">No hay resultados.</p>}</section>
 {form&&<section className="catalog catalog-edit"><div className="catalog-admin-head"><h2>{form.existing?'Editar acceso':'Habilitar empleado'}</h2><button disabled={busy} onClick={()=>setForm(null)}>Cerrar</button></div><form className="catalog-form" onSubmit={submit}>
 {!form.existing&&<p className="muted catalog-wide">El empleado debe registrarse en la pantalla de acceso y verificar su correo. Después ingresá aquí ese mismo correo para habilitarlo. No necesitás conocer su contraseña.</p>}
 <label>Correo electrónico<input type="email" maxLength={254} required disabled={busy||form.existing} value={form.email} onChange={e=>setForm(f=>({...f,email:e.target.value}))}/></label>
 <label>Rol<select disabled={busy} value={form.role} onChange={e=>setForm(f=>({...f,role:e.target.value}))}>{Object.entries(roles).filter(([k])=>k!=='owner').map(([k,v])=><option key={k} value={k}>{v}</option>)}</select></label>
 <p className="muted catalog-wide">{descriptions[form.role]}</p>{form.existing&&<label className="catalog-wide inline"><input type="checkbox" checked={form.active} disabled={busy} onChange={e=>setForm(f=>({...f,active:e.target.checked}))}/> Acceso activo</label>}
 <div className="catalog-wide"><button className="primary" disabled={busy}>{busy?'Guardando…':'Guardar acceso'}</button></div></form></section>}
 <section className="catalog"><h2>Permisos por función</h2><div className="staff-role-grid">{Object.entries(roles).map(([k,v])=><article className="recipe-card" key={k}><strong>{v}</strong><small>{descriptions[k]}</small></article>)}</div></section></div>
}
