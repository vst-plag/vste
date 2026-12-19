// Локальная проверка остановки звука, включая отложенные повторы и разблокировку AudioContext.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync('app.js', 'utf8');
const code = source.slice(source.indexOf('// Рингтоны синтезируются локально'), source.indexOf('let callChannel = null'));
const intervals = [], gains = [], oscillators = [];
let resumeSound;
class FakeContext {
  constructor() { this.state = 'running'; this.currentTime = 1; this.destination = {}; }
  resume() { return new Promise(resolve => { resumeSound = () => { this.state = 'running'; resolve(); }; }); }
  createGain() {
    const node = {disconnected:false, lastValue:null, gain:{cancelScheduledValues(){}, setValueAtTime(value){node.lastValue=value;}, linearRampToValueAtTime(){}}, connect(){}, disconnect(){this.disconnected=true;}};
    gains.push(node); return node;
  }
  createOscillator() {
    const node = {frequency:{}, disconnected:false, stopCount:0, connect(){}, disconnect(){this.disconnected=true;}, start(){}, stop(){this.stopCount++;}};
    oscillators.push(node); return node;
  }
}
const context = {window:{AudioContext:FakeContext}, document:{addEventListener(){}}, console,
  setInterval(callback){intervals.push(callback); return intervals.length;}, clearInterval(){}, Set, Promise};
vm.createContext(context); vm.runInContext(code, context);
(async () => {
  context.startRinging('incoming');
  assert.equal(oscillators.length, 4);
  const staleInterval = intervals[0];
  context.stopRinging();
  assert.ok(gains.every(node => node.disconnected && node.lastValue === 0));
  assert.ok(oscillators.every(node => node.disconnected && node.stopCount === 2));
  staleInterval(); assert.equal(oscillators.length, 4, 'stopped interval must not restart ringtone');
  context.startRinging('incoming'); const afterNewCall = oscillators.length;
  staleInterval(); assert.equal(oscillators.length, afterNewCall, 'old timer must not ring during new call');
  context.stopRinging();
  vm.runInContext("soundContext.state = 'suspended'", context);
  context.startRinging('incoming'); context.unlockCallSound();
  context.stopRinging(); resumeSound(); await Promise.resolve();
  assert.equal(oscillators.length, afterNewCall, 'late AudioContext resume must not restart ringtone');
  console.log('Ringtone stops immediately and stale timers remain silent: OK');
})().catch(error => { console.error(error); process.exitCode = 1; });
