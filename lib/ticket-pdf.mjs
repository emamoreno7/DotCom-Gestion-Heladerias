// Self-contained, text/vector thermal PDF. No additional runtime dependency.
// Only ASCII PDF operators; strings are hex-encoded WinAnsi to keep xref offsets exact.
const mm=n=>n*72/25.4;
const fmt=n=>Number(n.toFixed(3)).toString();
function textValue(v){return String(v??'').replace(/[\u0000-\u001f\u007f]/g,' ').replace(/\s+/g,' ').trim()}
function hex(v){return Array.from(textValue(v),c=>{const n=c.codePointAt(0);return (n<=255?n:63).toString(16).padStart(2,'0')}).join('').toUpperCase()}
function wrap(v,max){
 const words=textValue(v).split(' '),lines=[];let line='';
 for(let word of words){
  if(!word)continue;
  while(word.length>max){if(line){lines.push(line);line=''}lines.push(word.slice(0,max));word=word.slice(max)}
  if(!word)continue;
  if(line&&line.length+1+word.length>max){lines.push(line);line=word}else line+=(line?' ':'')+word;
 }
 if(line)lines.push(line);return lines.length?lines:[''];
}
export function ticketPdf(ticket,width,modules,showQr=true){
 if(!['58','80'].includes(String(width)))throw Error('Ancho de ticket inválido');
 if(!ticket||!ticket.scan_token||!Number.isSafeInteger(Number(ticket.order_number)))throw Error('Ticket inválido');
 const size=Number(modules?.size),data=modules?.data;
 if(showQr&&(!Number.isInteger(size)||size<21||size>177||!data||data.length!==size*size))throw Error('QR inválido');
 const paper=mm(Number(width)),margin=mm(3),usable=paper-2*margin,blocks=[];
 function line(v,sz=9,bold=false,center=false){
  const max=Math.max(1,Math.floor(usable/(sz*.6)));
  for(const part of wrap(v,max))blocks.push({type:'text',v:part,sz,bold,center,h:sz+3});
 }
 function rule(){blocks.push({type:'rule',h:9})}
 line('Che Gelato!',16,true,true);line('COMPROBANTE INTERNO',9,true,true);line('DE PREPARACION',9,true,true);
 line('Fecha: '+String(ticket.business_date||'').slice(0,10),9,false,true);
 line('Pedido '+String(ticket.order_number).padStart(4,'0'),15,true,true);
 if(Number(ticket.copy_number)>1)line('REIMPRESION '+ticket.copy_number,9,true,true);
 rule();
 for(const it of ticket.items||ticket.payload||[]){
  line(String(it.units)+' x '+String(it.format),10,true);
  if(it.choose_at_counter)line('Elegir sabores: '+it.grams+' g');
  for(const f of it.flavors||[])line(f.name+' - '+f.grams+' g');
 }
 rule();
 line(ticket.state==='delivered'?'YA ENTREGADO':'PAGO REGISTRADO',10,true,true);
 const qrWidth=Math.min(usable,mm(Number(width)===58?34:39));
 if(showQr)blocks.push({type:'qr',w:qrWidth,h:qrWidth+8});
 line(ticket.state==='delivered'?'Copia de pedido entregado.':'Entregar en mostrador.',9,false,true);
 line('ByDotCom',9,true,true);line('No es comprobante fiscal',8,false,true);
 const height=2*margin+blocks.reduce((a,b)=>a+b.h,0);
 if(height>14000)throw Error('Ticket demasiado largo para PDF térmico; usá la impresión normal.');
 let y=height-margin;const commands=['0 g 0 G'];
 for(const b of blocks){
  if(b.type==='text'){
   const x=b.center?(paper-b.v.length*b.sz*.6)/2:margin;
   commands.push('BT /'+(b.bold?'F2':'F1')+' '+fmt(b.sz)+' Tf 1 0 0 1 '+fmt(Math.max(margin,x))+' '+fmt(y-b.sz)+' Tm <'+hex(b.v)+'> Tj ET');
  }else if(b.type==='rule'){
   commands.push('0.45 w [2 2] 0 d '+fmt(margin)+' '+fmt(y-4)+' m '+fmt(paper-margin)+' '+fmt(y-4)+' l S [] 0 d');
  }else{
   const cell=b.w/(size+8),left=(paper-b.w)/2+4*cell,top=y-4-4*cell;
   for(let r=0;r<size;r++){for(let col=0;col<size;){if(!data[r*size+col]){col++;continue}let end=col+1;while(end<size&&data[r*size+end])end++;commands.push(fmt(left+col*cell)+' '+fmt(top-(r+1)*cell)+' '+fmt((end-col)*cell)+' '+fmt(cell)+' re');col=end}}
   commands.push('f');
  }
  y-=b.h;
 }
 const stream=commands.join('\n')+'\n';
 const objects=[
 '<< /Type /Catalog /Pages 2 0 R >>',
 '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
 '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 '+fmt(paper)+' '+fmt(height)+'] /Resources << /Font << /F1 4 0 R /F2 5 0 R >> >> /Contents 6 0 R >>',
 '<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>',
 '<< /Type /Font /Subtype /Type1 /BaseFont /Courier-Bold /Encoding /WinAnsiEncoding >>',
 '<< /Length '+stream.length+' >>\nstream\n'+stream+'endstream'
 ];
 let doc='%PDF-1.4\n';const offsets=[0];objects.forEach((o,i)=>{offsets.push(doc.length);doc+=(i+1)+' 0 obj\n'+o+'\nendobj\n'});
 const xref=doc.length;doc+='xref\n0 '+offsets.length+'\n0000000000 65535 f \n'+offsets.slice(1).map(n=>String(n).padStart(10,'0')+' 00000 n \n').join('')+'trailer\n<< /Size '+offsets.length+' /Root 1 0 R >>\nstartxref\n'+xref+'\n%%EOF\n';
 return new Uint8Array(Array.from(doc,c=>c.charCodeAt(0)));
}
