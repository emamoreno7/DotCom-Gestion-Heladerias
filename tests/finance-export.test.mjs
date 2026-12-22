import test from 'node:test';
import assert from 'node:assert/strict';
import {csvText,cell} from '../lib/finance-export.mjs';
test('CSV safe spreadsheet text and ARS decimals',()=>{assert.equal(cell('=SUM(1,2)'),"\"'=SUM(1,2)\"");assert.equal(cell('  +1'),"\"'  +1\"");assert.equal(cell(123.45),'123,45');assert.equal(cell(-123.45),'-123,45');assert.equal(cell('a"b'),'"a""b"');assert.ok(csvText([['a',1]]).startsWith('\uFEFF'))});
