export const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function integer(v,min=0,max=1_000_000_000_000){
 if(typeof v!=='number'||!Number.isSafeInteger(v)||v<min||v>max) throw new Error('Importe o cantidad inválida');
 return v;
}
export function uuid(v){if(typeof v!=='string'||!UUID.test(v))throw new Error('Identificador inválido');return v}
export function minor(text){
 const s=String(text).trim();
 if(!/^\d{1,10}(?:[.,]\d{1,2})?$/.test(s))throw new Error('Importe inválido');
 const [a,b='']=s.replace(',','.').split('.');
 return integer(Number(a)*100+Number(b.padEnd(2,'0')));
}
export function cartTotal(cart){return integer(cart.reduce((sum,c)=>sum+integer(c.price,0)*integer(c.qty,1,100),0))}
export function saleLines(cart){
 const lines=[];
 for(const c of cart){
  uuid(c.id);integer(c.qty,1,100);
  if(c.kind==='fixed_weight'){for(let n=0;n<c.qty;n++)lines.push({format_id:c.id,units:1,choose_at_counter:true});}
  else if(c.kind==='unit')lines.push({format_id:c.id,units:c.qty});
  else throw new Error('Formato no habilitado en esta versión del POS');
 }
 if(!lines.length||lines.length>100)throw new Error('El pedido debe contener entre 1 y 100 líneas');
 return lines;
}
export function splitPayments(total,method,cash=0){
 integer(total);integer(cash,0,total);
 if(!['cash','card','transfer','qr','other'].includes(method))throw new Error('Medio de pago inválido');
 if(!total)return [];
 if(method==='cash')return [{method:'cash',amount_minor:total}];
 return [...(cash?[{method:'cash',amount_minor:cash}]:[]),...(total>cash?[{method,amount_minor:total-cash}]:[])];
}
export function validateAllocation(rows,grams,max){
 if(!Array.isArray(rows)||rows.length<1||rows.length>max)throw new Error('Cantidad de sabores inválida');
 const seen=new Set();let total=0;
 for(const r of rows){uuid(r.item_id);if(seen.has(r.item_id))throw new Error('Sabor repetido');seen.add(r.item_id);total+=integer(r.grams,1);}
 if(total!==Number(grams))throw new Error('Los gramos deben coincidir con el peso vendido');
 return rows.map(r=>({item_id:r.item_id,grams:r.grams,measured:r.measured===true}));
}
export function money(v){return new Intl.NumberFormat('es-AR',{style:'currency',currency:'ARS'}).format(Number(v)/100)}
