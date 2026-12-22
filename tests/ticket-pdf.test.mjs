import test from 'node:test';
import assert from 'node:assert/strict';
import {ticketPdf} from '../lib/ticket-pdf.mjs';
const t={scan_token:'11111111-1111-4111-8111-111111111111',order_number:17,business_date:'2026-12-22',copy_number:2,state:'pending',items:[{units:1,format:'Cucurucho doble de chocolate y dulce de leche',choose_at_counter:true,grams:180},{units:2,format:'Agua mineral',flavors:[{name:'Limón',grams:100}]}]};
const qr={size:21,data:new Uint8Array(441).fill(1)};
function inspect(width){return String.fromCharCode(...ticketPdf(t,width,qr))}
test('thermal dimensions and PDF xref offsets',()=>{for(const width of ['58','80']){const d=inspect(width),m=d.match(/\/MediaBox \[0 0 ([\d.]+) ([\d.]+)\]/);assert.ok(m);assert.ok(Math.abs(Number(m[1])-Number(width)*72/25.4)<.001);assert.ok(Number(m[2])>100);const off=Number(d.match(/startxref\n(\d+)/)[1]);assert.equal(d.slice(off,off+4),'xref');const refs=d.slice(off).split('\n').slice(3,9);refs.forEach((l,i)=>{const at=Number(l.slice(0,10));assert.ok(d.slice(at).startsWith((i+1)+' 0 obj'))});assert.ok(d.includes('4C696DF36E'));assert.ok(d.includes('5245494D50524553494F4E2032'));assert.ok(d.includes(' re\n'));assert.ok(d.endsWith('%%EOF\n'))}});
test('validates bad widths and QR matrices',()=>{assert.throws(()=>ticketPdf(t,'A4',qr));assert.throws(()=>ticketPdf(t,'58',{size:21,data:[]}))});
