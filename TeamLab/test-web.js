const vm=require('node:vm'),assert=require('node:assert'),fs=require('node:fs');
const script=fs.readFileSync(__dirname+'/web/invite/index.html','utf8').split('<script>')[1].split('</script>')[0];
function run(search='',hash='') {
 const nodes={valid:{hidden:true},state:{},link:{},copy:{},launch:{}};
 vm.runInNewContext(script,{location:{hash,search},document:{getElementById:id=>nodes[id]}});
 return nodes;
}
const id='62A4A901-8CDA-4F57-8052-167B647C355A', now=Math.floor(Date.now()/1000);
const code=t=>'GPX-2-'+t.toString(36).toUpperCase()+'-'+id;
const query='?code='+code(now+3600);
for(const bad of ['',query+'&code=x',query.replace('GPX-2','GPX-1'),'?code='+code(now-60),'?code='+code(now+90000),'?code=<script>'])assert(run(bad).valid.hidden);
for(const active of [run(query),run('','#v1.'+id+'.2.'+(now+3600))]){
 assert(!active.valid.hidden);
 assert.equal(active.link.value,code(now+3600));
 assert.equal(active.launch.href,'geopix://invite/'+code(now+3600));
}
console.log("PASS web to app, copy payload, legacy, malformed and expired links");
