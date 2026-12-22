// Parse explicitly entered physical ticket numbers or inclusive ranges. No inferred tickets.
export function parsePhysicalNumbers(value){
 const parts=String(value||'').trim().split(/[\s,;]+/).filter(Boolean),out=[],seen=new Set();
 if(!parts.length)throw Error('Ingresá los números de los tickets físicos.');
 for(const part of parts){const m=part.match(/^(\d{1,12})(?:-(\d{1,12}))?$/);if(!m)throw Error('Usá números separados por espacios o rangos, por ejemplo 1-5, 7, 9.');
 const a=Number(m[1]),b=Number(m[2]||m[1]);if(a<1||b<a||b-a>=1000||out.length+b-a+1>1000)throw Error('Rango inválido o más de 1000 tickets.');
 for(let n=a;n<=b;n++){if(seen.has(n))throw Error('Número repetido: '+n);seen.add(n);out.push(n)}
 }return out.sort((a,b)=>a-b)
}
