"use strict";
(()=>{
const native=window.webkit?.messageHandlers?.car;
const post=(...args)=>native?.postMessage(args);
const read=(key,d)=>{try{return JSON.parse(localStorage.getItem("auto37."+key))??d}catch{return d}};
const write=(key,v)=>{try{localStorage.setItem("auto37."+key,JSON.stringify(v))}catch{}};
const pending=new Map();let serial=0,voice,voiceGen=0;
window.networkReply=(i,data)=>{pending.get(i)?.(data);pending.delete(i)};
async function json(url){
 if(native)return new Promise(resolve=>{const i=++serial;pending.set(i,resolve);post("fetch",i,url);setTimeout(()=>networkReply(i,null),20000)});
 const ctrl=new AbortController(),timer=setTimeout(()=>ctrl.abort(),16000);
 try{const r=await fetch(url,{signal:ctrl.signal});return r.ok?await r.json():null}finally{clearTimeout(timer)}
}
let spoken=new Map();
function say(t,key){
 if(Date.now()-(spoken.get(key)||0)<15000)return;
 spoken.set(key,Date.now());
 if(native)post("say",t);
 else if(window.speechSynthesis){const u=new SpeechSynthesisUtterance(t);u.lang="vi-VN";speechSynthesis.speak(u)}
}
function stop(){voiceGen++;voice?.abort();voice=null;if(native)post("stop")}
let cue=0;
window.NavHost={
 satellite:()=>read("sat",true),setSatellite:x=>write("sat",x),
 recent:()=>JSON.stringify(read("places",[])),queries:()=>JSON.stringify(read("queries",[])),
 rememberQuery:q=>write("queries",[q,...read("queries",[]).filter(v=>v.toLowerCase()!==q.toLowerCase())].slice(0,15)),
 rememberPlace:(a,b,t)=>write("places",[[a,b,t],...read("places",[]).filter(p=>p[0]!==a||p[1]!==b)].slice(0,15)),
 clearRecent(){write("places",[]);write("queries",[])},
 speak(t,k){const id=cue;setTimeout(()=>{if(id===cue)say(t,k+t)},50)},cancelCue(){cue++},
 traffic(a,b){const url="https://www.google.com/maps/@?api=1&map_action=map&layer=traffic&zoom=15&center="+a+","+b;
 if(native)post("traffic",url);else window.open(url,"_blank","noopener")},
 async find(id,q){
  if(native)return post("find",id,q);
  try{const a=await json("https://nominatim.openstreetmap.org/search?format=jsonv2&limit=6&accept-language=vi&q="+encodeURIComponent(q));
   reply(id,a.map(p=>[+p.lat,+p.lon,p.display_name]))}catch{reply(id,[])}
 },
 async route(id,a,b,c,d){
  try{const data=await json("https://router.project-osrm.org/route/v1/driving/"+b+","+a+";"+d+","+c+"?alternatives=true&steps=true&overview=full&geometries=geojson&radiuses=60;250");
   reply(id,data.routes.filter(x=>x.duration>0&&x.geometry&&x.legs?.[0]?.steps?.length).sort((x,y)=>x.duration-y.duration)[0]||null)
  }catch{reply(id,null)}
 },
 stopAddress:stop,
 addressMic(){
  if(native)return post("mic");
  if(voice){stop();return addressState("cancel","")}
  const R=window.SpeechRecognition||window.webkitSpeechRecognition;
  if(!R)return addressState("error","Dùng micro trên bàn phím iPhone");
  const id=++voiceGen;voice=new R();voice.lang="vi-VN";
  voice.onresult=e=>{if(id===voiceGen){voice=null;voiceGen++;addressState("result",e.results[0][0].transcript)}};
  voice.onend=voice.onerror=()=>{if(id===voiceGen){voice=null;voiceGen++;addressState("error","Chưa nghe rõ địa chỉ")}};
  addressState("start","");try{voice.start()}catch{voice.onerror()}
 }
};
let area=null,loading=false,lastFetch=0,prev=null,lastWarn=0,prior=new Map();
const rad=Math.PI/180;
function relative(a,b,c,d){return [(d-b)*111320*Math.cos(a*rad),(c-a)*110540]}
function distance(a,b,c,d){return Math.hypot(...relative(a,b,c,d))}
async function load(a,b){
 if(loading||Date.now()-lastFetch<15000)return;
 loading=true;lastFetch=Date.now();
 const query='[out:json][timeout:10];(way(around:720,'+a+','+b+')["highway"~"^(motorway|trunk|primary|secondary|tertiary|residential|unclassified|living_street|service|motorway_link|trunk_link|primary_link|secondary_link)$"];node(around:720,'+a+','+b+')["highway"~"^(traffic_signals|speed_camera|stop|give_way)$"];node(around:720,'+a+','+b+')["enforcement"];node(around:720,'+a+','+b+')["traffic_sign"];);out body geom;';
 try{
  const data=await json("https://overpass-api.de/api/interpreter?data="+encodeURIComponent(query));
  const roads=[],pins=[],ways=[],nodes=[];
  for(const e of data.elements){
   const t=e.tags||{};
   if(e.type==="way"&&e.geometry){ways.push(e);roads.push([t.highway,t.name||t.ref||"",e.geometry.flatMap(g=>[g.lat,g.lon])]);continue}
   if(e.type!=="node")continue;
   const cam=t.highway==="speed_camera"||t.enforcement==="maxspeed";
   const red=["traffic_signals","red_light","red_light_camera"].includes(t.enforcement);
   const s=t.traffic_sign?.toLowerCase().replace(/^vn:/,"").replace(".","");
   const sign=cam?[5,"Camera tốc độ"]:red?[5,"Camera đèn đỏ"]:t.highway==="traffic_signals"?[7,"Đèn tín hiệu"]:
    t.highway==="stop"?[10,"Dừng lại"]:t.highway==="give_way"?[10,"Nhường đường"]:
    s==="p103a"?[9,"Cấm ô tô"]:s==="p123a"?[8,"Cấm rẽ trái"]:s==="p123b"?[8,"Cấm rẽ phải"]:
    s==="r420"||s==="r421"?[11,"Ranh giới khu dân cư"]:s==="p127"&&/^\d{1,3}$/.test(t.maxspeed)?[12,t.maxspeed]:null;
   if(sign){const p=[e.lat,e.lon,...sign];pins.push(p);nodes.push({id:e.id,p,t})}
  }
  area={a,b,time:Date.now(),ways,nodes,layer:{roads,pins}};prev=null;prior.clear();layerData(area.layer,[],null)
 }catch{}finally{loading=false}
}
function signs(a,b,acc,speed,h,tol){
 const d=area?distance(a,b,area.a,area.b):Infinity;
 if(d>240||Date.now()-area.time>180000)load(a,b);
 if(!area||d>455||Date.now()-area.time>600000||acc>15||!Number.isFinite(h)||speed<6){
  prev=null;prior.clear();layerData(d>455?null:undefined,[],null);return
 }
 const candidates=[];
 for(const w of area.ways){
  const t=w.tags;let best;
  for(let i=1;i<w.geometry.length;i++){
   const p=w.geometry[i-1],q=w.geometry[i], [x,y]=relative(a,b,p.lat,p.lon),[u,v]=relative(p.lat,p.lon,q.lat,q.lon);
   const len=Math.hypot(u,v);if(len<.1)continue;
   const f=Math.max(0,Math.min(1,-(x*u+y*v)/(len*len))),r=Math.hypot(x+u*f,y+v*f);
   if(r>Math.min(19,acc+6))continue;
   const angle=Math.abs((Math.atan2(u,v)/rad-h+540)%360-180),fw=angle<90,delta=Math.min(angle,180-angle);
   if(delta>32||(!fw&&["yes","1","true"].includes(t.oneway))||(fw&&t.oneway==="-1"))continue;
   const score=r+delta*.19;if(!best||score<best.score)best={w,score,fw,i,remain:len*(fw?1-f:f)}
  }
  if(best)candidates.push(best)
 }
 candidates.sort((x,y)=>x.score-y.score);
 const best=candidates[0];if(!best||candidates[1]?.score-best.score<Math.max(3,acc*.5)){
  prev=null;prior.clear();layerData(undefined,[],null);return
 }
 const {w,fw}=best,t=w.tags,dir=fw?"forward":"backward";
 const n=t["maxspeed:motorcar:"+dir]||t["maxspeed:motorcar"]||t["maxspeed:"+dir]||t.maxspeed;
 const limit=/^\d{1,3}$/.test(n)&&+n>=5&&+n<=130&&!Object.keys(t).some(k=>/^maxspeed:.*(conditional|lanes|variable)/.test(k))?+n:null;
 const current=w.id+dir+limit,confirmed=prev===current?limit:null;prev=current;
 const seen=new Map(),items=[];let m=best.remain;
 for(let i=fw?best.i:best.i-1;i>=0&&i<w.nodes.length&&m<220;i+=fw?1:-1){
  for(const node of area.nodes.filter(o=>o.id===w.nodes[i])){
   const {p,t,id}=node;
   if(![5,7].includes(p[2])||m<15||t.direction&&t.direction!==dir||t["traffic_signals:direction"]&&t["traffic_signals:direction"]!==dir)continue;
   items.push([...p,Math.round(m)]);seen.set(id,m);
   if(prior.get(id)>m+1&&Date.now()-lastWarn>12000&&m<Math.max(85,speed*3.6)&&Date.now()-(spoken.get(id)||0)>120000){
    say(p[2]===7?"Đến đoạn đường giao nhau có đèn tín hiệu, bạn chú ý quan sát.":"Phía trước, "+p[3],id);lastWarn=Date.now()
   }
  }
  const q=w.geometry[i],r=w.geometry[i+(fw?1:-1)];if(r)m+=distance(q.lat,q.lon,r.lat,r.lon)
 }
 prior=seen;layerData(undefined,items,confirmed);
 if(confirmed&&speed>confirmed+tol)say("Quá tốc độ. Giới hạn "+confirmed+" ki lô mét trên giờ.","over"+confirmed)
}
window.receiveGPS=(a,b,acc,age,speed,h,tol=0)=>{
 if(age>5000||acc>25){if(age<30000&&acc<=150)preview(a,b,acc);return}
 fix(a,b,acc,age,speed,h,tol);signs(a,b,acc,speed,h,tol)
};
if(!native)window.addEventListener("load",()=>{
 const gps=()=>navigator.geolocation.watchPosition(p=>{
 const c=p.coords;receiveGPS(c.latitude,c.longitude,c.accuracy,Math.max(0,Date.now()-p.timestamp),c.speed===null?null:c.speed*3.6,c.heading)
 },()=>document.getElementById("status").textContent="Cho phép Safari dùng vị trí để dẫn đường",{enableHighAccuracy:true,maximumAge:0,timeout:15000});
 if(navigator.geolocation)gps()
})
})();
