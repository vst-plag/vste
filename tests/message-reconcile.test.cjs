const fs=require('fs'),vm=require('vm'),assert=require('assert');
const source=fs.readFileSync('app.js','utf8');
const snippet=source.slice(source.indexOf('function reconcileMessages('),source.indexOf('\nfunction clearReply()'));
class Element {
  constructor(className,id,html=''){this.className=className;this.dataset=id?{messageId:id}:{};this.html=html;this.children=[];this.parent=null;}
  get classList(){const parts=this.className.split(' ');parts.contains=value=>parts.includes(value);return parts}
  get outerHTML(){return `${this.className}|${this.html}`}
  get firstElementChild(){return this.children[0]||null}
  get nextElementSibling(){if(!this.parent)return null;const i=this.parent.children.indexOf(this);return this.parent.children[i+1]||null}
  insertBefore(child,reference){if(reference && reference.parent!==this)throw Error('reference is not a child');if(child.parent)child.remove();let i=reference?this.children.indexOf(reference):this.children.length;if(i<0)throw Error('missing reference');this.children.splice(i,0,child);child.parent=this;return child}
  replaceWith(other){if(!this.parent)throw Error('missing parent');const p=this.parent,i=p.children.indexOf(this);if(other.parent)other.remove();p.children[i]=other;other.parent=p;this.parent=null}
  remove(){if(this.parent){const p=this.parent,i=p.children.indexOf(this);p.children.splice(i,1);this.parent=null}}
}
function item(id,text,avatar='same'){const m=new Element('message',id);m.insertBefore(new Element('message-author-avatar',null,avatar),null);m.insertBefore(new Element('message-meta',null,'name'),null);m.insertBefore(new Element('bubble',null,text),null);m.insertBefore(new Element('message-actions',null,'actions'),null);return m}
let next=[];const document={createElement(tag){assert.equal(tag,'template');return {content:{get children(){return next}},set innerHTML(_){}}}};
const ctx={document,Map,Set};vm.createContext(ctx);vm.runInContext(snippet,ctx);
const root=new Element('root');const a=item('a','один'),b=item('b','два');root.insertBefore(a,null);root.insertBefore(b,null);const avatar=a.children[0],bubble=a.children[2];
next=[item('a','изменено'),item('b','два'),item('c','три')];ctx.reconcileMessages(root,'ignored');assert.equal(root.children.length,3);assert.equal(root.children[0],a);assert.equal(a.children[0],avatar,'avatar replaced when message edited');assert.notEqual(a.children[2],bubble);assert.equal(a.children[2].html,'изменено');
next=[item('a','изменено'),item('c','три')];ctx.reconcileMessages(root,'ignored');assert.deepEqual(root.children.map(x=>x.dataset.messageId),['a','c']);assert.equal(a.children[0],avatar);
next=[item('c','три'),item('a','изменено')];ctx.reconcileMessages(root,'ignored');assert.deepEqual(root.children.map(x=>x.dataset.messageId),['c','a']);assert.equal(a.children[0],avatar);
next=[new Element('list-empty',null,'Пока тихо')];ctx.reconcileMessages(root,'ignored');assert.equal(root.children.length,1);assert.equal(root.children[0].className,'list-empty');
console.log('Keyed messages preserve avatars across edits, additions, deletion and reordering: OK');
