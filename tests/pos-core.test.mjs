import test from 'node:test';
import assert from 'node:assert/strict';
import {minor,cartTotal,saleLines,splitPayments,validateAllocation} from '../lib/pos-core.mjs';
const id='11111111-1111-1111-1111-111111111111',other='22222222-2222-2222-2222-222222222222';
test('minor units avoid float rounding',()=>{assert.equal(minor('123,45'),12345);assert.equal(minor('0.1'),10);assert.throws(()=>minor('1.001'));assert.throws(()=>minor('-1'))});
test('one deferred line per fixed-weight container',()=>{const cart=[{id,kind:'fixed_weight',price:12345,qty:2},{id:other,kind:'unit',price:100,qty:3}];assert.equal(cartTotal(cart),24990);assert.deepEqual(saleLines(cart),[{format_id:id,units:1,choose_at_counter:true},{format_id:id,units:1,choose_at_counter:true},{format_id:other,units:3}])});
test('no unsupported variable format',()=>assert.throws(()=>saleLines([{id,kind:'variable_weight',qty:1}])));
test('mixed payments sum exactly',()=>{assert.deepEqual(splitPayments(1000,'qr',300),[{method:'cash',amount_minor:300},{method:'qr',amount_minor:700}]);assert.throws(()=>splitPayments(1000,'qr',1001))});
test('flavor allocation must match purchased weight',()=>{assert.equal(validateAllocation([{item_id:id,grams:100},{item_id:other,grams:150}],250,2).length,2);assert.throws(()=>validateAllocation([{item_id:id,grams:200}],250,2));assert.throws(()=>validateAllocation([{item_id:id,grams:100},{item_id:id,grams:150}],250,2))});
