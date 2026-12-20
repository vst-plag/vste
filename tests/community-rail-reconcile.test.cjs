const fs=require('fs'),vm=require('vm'),assert=require('assert');
const source=fs.readFileSync('app.js','utf8'),code=source.slice(source.indexOf('function renderRailChannels()'),source.indexOf('\n// Список показывается только'));
class Node{
 constructor(tag){this.tagName=tag.toUpperCase();this.children=[];this.dataset={};this.attrs={};this.parent=null;this.className='';this.textContent='';this.classList={toggle:(key,on)=>{const s=new Set(this.className.split(' ').filter(Boolean));on?s.add(key):s.delete(key);this.className=[...s].join(' ')}}}
 setAttribute(k,v){this.attrs[k]=v} getAttribute(k){return k==='src'?this.src:this.attrs[k]}
 get firstElementChild(){return this.children[0]||null} get nextElementSibling(){if(!this.parent)return null;return this.parent.children[this.parent.children.indexOf(this)+1]||null}
 querySelector(sel){return sel==='.community-icon'?this.children.find(n=>n.className==='community-icon')||null:null}
 replaceChildren(...nodes){this.children.forEach(n=>n.parent=null);this.children=[];for(const n of nodes)this.insertBefore(n,null)}
 insertBefore(child,ref){if(child.parent)child.remove();const i=ref?this.children.indexOf(ref):this.children.length;if(i<0)throw Error('invalid reference');this.children.splice(i,0,child);child.parent=this}
 remove(){if(this.parent){const list=this.parent.children;list.splice(list.indexOf(this),1);this.parent=null}}
}
const root=new Node('div');const context={document:{createElement:tag=>new Node(tag)},$:()=>root,Map,Set,initial:name=>name[0],communities:[{id:'a',name:'One',avatar_url:'one'},{id:'b',name:'Two',avatar_url:'two'}],selectedCommunityId:'a'};
vm.createContext(context);vm.runInContext(code,context);context.renderRailChannels();const a=root.children[0],b=root.children[1],img=a.children[0];
context.selectedCommunityId='b';context.renderRailChannels();assert.strictEqual(root.children[0],a);assert.strictEqual(root.children[1],b);assert.strictEqual(a.children[0],img);assert.equal(a.attrs['aria-pressed'],'false');assert.equal(b.attrs['aria-pressed'],'true');
context.communities.reverse();context.renderRailChannels();assert.strictEqual(root.children[0],b);assert.strictEqual(root.children[1],a);assert.strictEqual(a.children[0],img);
context.communities.splice(1,1);context.renderRailChannels();assert.equal(root.children.length,1);assert.strictEqual(root.children[0],b);
console.log('Community rail preserves icons during selection and reordering: OK');
