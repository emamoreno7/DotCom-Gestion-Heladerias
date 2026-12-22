import test from 'node:test';
import assert from 'node:assert/strict';
import {parsePhysicalNumbers} from '../lib/physical-audit.mjs';
import {ticketPdf} from '../lib/ticket-pdf.mjs';
test('explicit numbers and inclusive ranges',()=>{assert.deepEqual(parsePhysicalNumbers('0001-3, 5; 7'),[1,2,3,5,7]);for(const s of ['1,1','1-3,2','0','5-2','1-1001','all',''])assert.throws(()=>parsePhysicalNumbers(s))});
test('physical ticket PDF without QR',()=>{const t={order_number:1,scan_token:'test',business_date:'2026-12-22',state:'pending',items:[{units:1,format:'1/2 kg'}]};const d=String.fromCharCode(...ticketPdf(t,'58',null,false));assert.ok(d.startsWith('%PDF-1.4'));assert.ok(!d.includes(' re\n'));assert.ok(d.includes('50656469646F2030303031'))});
