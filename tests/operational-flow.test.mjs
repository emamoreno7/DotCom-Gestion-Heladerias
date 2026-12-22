import test from 'node:test';
import assert from 'node:assert/strict';
import {equalGrams,refreshCart,cashChange,validateAllocation} from '../lib/pos-core.mjs';
const a='11111111-1111-4111-8111-111111111111',b='22222222-2222-4222-8222-222222222222';
test('split weight without losing grams',()=>{assert.deepEqual(equalGrams(250,3),[84,83,83]);assert.deepEqual(equalGrams(1000,1),[1000]);assert.throws(()=>equalGrams(1,2));assert.throws(()=>equalGrams(100,0));});
test('allocation remains exact',()=>{const g=equalGrams(250,2);assert.equal(validateAllocation([{item_id:a,grams:g[0]},{item_id:b,grams:g[1]}],250,2).length,2)});
test('price changes are explicit and inactive formats removed',()=>{const cart=[{id:a,kind:'unit',name:'Agua',price:100,qty:2},{id:b,kind:'unit',name:'Otro',price:100,qty:1}];const r=refreshCart(cart,[{id:a,kind:'unit',name:'Agua',price_minor:'120'}]);assert.equal(r.changed,true);assert.equal(r.cart.length,1);assert.equal(r.cart[0].price,120);assert.equal(r.cart[0].qty,2);assert.equal(refreshCart(r.cart,[{id:a,kind:'unit',name:'Agua',price_minor:120}]).changed,false)});
test('change uses minor units, rejects underpayment',()=>{assert.equal(cashChange(750000,1000000),250000);assert.equal(cashChange(750000,750000),0);assert.throws(()=>cashChange(750000,700000));assert.throws(()=>cashChange(1.5,10))});
