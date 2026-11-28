import test from 'node:test';
import assert from 'node:assert/strict';
import { runtimeMatches } from '../../scripts/runtime-code.js';
test('runtime equality is exact without immutable references',()=>{
  assert(runtimeMatches({object:'0x60006001'},'0x60006001'));
  assert(!runtimeMatches({object:'0x60006001'},'0x60006002'));
  assert(!runtimeMatches({object:'0x'},'0x'));
});
test('only declared immutable slots may differ',()=>{
  const d={object:'0x60000001',immutableReferences:{'1':[{start:1,length:2}]}};
  assert(!runtimeMatches(d,'0x60abcd01'));
  assert(runtimeMatches(d,'0x60abcd01',{allowImmutables:true}));
  assert(!runtimeMatches(d,'0x61abcd01',{allowImmutables:true}));
  assert(!runtimeMatches(d,'0x60abcd',{allowImmutables:true}));
});
test('malformed and overlapping compiler reference ranges are rejected',()=>{
  for(const refs of [[{start:3,length:2}],[{start:1,length:0}],[{start:1,length:2},{start:2,length:1}]]){
    assert(!runtimeMatches({object:'0x60000001',immutableReferences:{'1':refs}},'0x60000001',{allowImmutables:true}));
  }
});
