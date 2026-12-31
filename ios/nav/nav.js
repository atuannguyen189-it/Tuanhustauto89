"use strict";
const $=id=>document.getElementById(id), statusText=t=>$("status").textContent=t;
const map=L.map("map",{zoomControl:false,attributionControl:false}).setView([21.0285,105.8542],12);
const streets="https://tile.openstreetmap.org/{z}/{x}/{y}.png";
const imagery="https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}";
let satellite=NavHost.satellite();
const tiles=L.tileLayer(satellite?imagery:streets,{maxZoom:19,keepBuffer:2,updateWhenIdle:true}).addTo(map);
window.addEventListener("resize",()=>{fitViewport();map.invalidateSize()});
let gps,stamp=0,here,pin,target,route,line,sequence=0,callback,follow=true,sound=true,off=0,lastTry=0,busy=false;
const fresh=()=>gps&&Date.now()-stamp<6500,metres=(a,b)=>L.latLng(a).distanceTo(b);
let resumeAt=0,dragging=false;
let heading=0,headingKnown=false,rotation=0,manualZoomUntil=0,kmh=null,anchorFix=null;
const panel=$("map");
function fitViewport(){
 if(rotation)panel.style.setProperty("--span",Math.ceil(Math.hypot(innerWidth,innerHeight))+"px")
}
function steer(deg){
 const next=rotation+((deg-rotation+540)%360-180);
 if(Math.abs(next-rotation)<2&&deg!==0)return;
 const changed=!!rotation!==!!deg;
 rotation=deg?((next%360)+360)%360:0;
 if(changed){
  fitViewport();panel.classList.toggle("turning",!!rotation);
  map.invalidateSize({animate:false,pan:false})
 }
 panel.style.transform=rotation?"rotate("+(-rotation)+"deg)":"";
 panel.style.setProperty("--upright",rotation+"deg");
}
const originalPoint=map.mouseEventToContainerPoint;
map.mouseEventToContainerPoint=function(e){
 if(!rotation)return originalPoint.call(this,e);
 const t=rotation*Math.PI/180,x=e.clientX-innerWidth/2,y=e.clientY-innerHeight/2;
 return L.point(this.getSize().x/2+x*Math.cos(t)-y*Math.sin(t),this.getSize().y/2+x*Math.sin(t)+y*Math.cos(t))
};
function carMarker(p,dim=false){
 const icon=L.divIcon({className:"vehicle"+(dim?" approximate":""),iconSize:[40,40],iconAnchor:[20,20],
 html:'<svg viewBox="0 0 40 40"><path d="M20 2L36 36L20 29L4 36Z" stroke="white" stroke-width="3" stroke-linejoin="round"/></svg>'});
 return L.marker(p,{icon,interactive:false,keyboard:false,zIndexOffset:2000}).addTo(map)
}
function orient(){
 const el=here&&here.getElement();
 if(el)el.firstChild.style.transform="rotate("+heading+"deg)"
}
function trimRoute(r){
 let i=r.segment||1;
 while(i<r.ds.length-1&&r.ds[i]<=r.progress)i++;
 r.segment=i;
 const a=r.pts[i-1],b=r.pts[i],t=Math.min(1,Math.max(0,(r.progress-r.ds[i-1])/(r.ds[i]-r.ds[i-1]||1)));
 const p=[a[0]+(b[0]-a[0])*t,a[1]+(b[1]-a[1])*t];
 if(r.drawn===undefined||r.progress-r.drawn>=1){
  const rest=[p,...r.pts.slice(i)];
  line.eachLayer(l=>l.setLatLngs(rest));r.drawn=r.progress
 }
 return p
}
function track(p,turn){
 if(!follow)return;
 if(headingKnown)steer(heading);
 const zoom=turn<130?18:turn<350?17:kmh>=78?15:kmh>=42?16:17;
 if(Date.now()>=manualZoomUntil&&map.getZoom()!==zoom)map.setView(p,zoom,{animate:false});
 else if(map.getCenter().distanceTo(p)>0.7)map.panTo(p,{animate:false})
}
function updateHeading(p,accuracy,course){
 let angle=Number.isFinite(course)?course:null;
 if(!anchorFix||Date.now()-anchorFix.time>15000)anchorFix={p,accuracy,time:Date.now()};
 const prev=anchorFix.p;
 if(metres(prev,p)>Math.max(8,accuracy+anchorFix.accuracy)){
  if(angle===null&&(kmh===null||kmh>5))angle=Math.atan2((p[1]-prev[1])*Math.cos(p[0]*Math.PI/180),p[0]-prev[0])*180/Math.PI;
  anchorFix={p,accuracy,time:Date.now()}
 }
 if(angle!==null){
  const delta=(angle-heading+540)%360-180;
  if(!headingKnown||Math.abs(delta)>3)heading=(heading+delta+360)%360;
  headingKnown=true
 }
}
function manualZoom(){manualZoomUntil=Date.now()+7000}
$("traffic").onclick=()=>{
 const center=map.getCenter();
 NavHost.traffic(center.lat,center.lng)
};
let waiting=0,listening=false;
const q=$("q"),mic=$("mic"),box=$("results");
function cancelWait(){clearTimeout(waiting);waiting=0;$("go").textContent="Đi"}
function invalidate(){sequence++;callback=null;cancelWait();box.hidden=true}
function endMic(){
 if(listening)NavHost.stopAddress();
 listening=false;mic.setAttribute("aria-pressed","false")
}
function fold(s){return s.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g,"").replace(/đ/g,"d").replace(/[.,\s]+/g," ").trim()}
function suggest(text,all=false,placesOnly=false){
 const words=fold(text).split(" "),seen=new Set(),items=[];
 function add(entry){
  const key=fold(entry[2]);
  if(!key||seen.has(key)||!words.every(w=>key.includes(w)))return;
  seen.add(key);items.push(entry)
 }
 JSON.parse(NavHost.recent()).forEach(add);
 if(!placesOnly)JSON.parse(NavHost.queries()).forEach(t=>add([null,null,t]));
 if(!placesOnly&&!all&&area&&fold(text).length>=2)for(const [,name] of area.roads)if(name)add([null,null,name]);
 if(items.length)showResults(all?items:items.slice(0,7),all);
 else {box.hidden=true;if(all)statusText("Chưa có lịch sử tìm kiếm")}
}
$("recent").onclick=()=>{
 const open=!box.hidden&&box.historyMode;
 endMic();invalidate();q.blur();if(!open)suggest("",true)
};
q.onfocus=()=>{if(!busy&&!route&&!callback){endMic();invalidate();suggest(q.value||"")}};
q.oninput=()=>{endMic();invalidate();$("go").hidden=true;suggest(q.value)};
mic.onclick=()=>{q.blur();invalidate();NavHost.addressMic()};
window.addressState=(state,text="")=>{
 listening=state==="start"||state==="partial";
 mic.setAttribute("aria-pressed",String(listening));
 if(state==="start"){invalidate();$("go").hidden=true;statusText("Đang nghe địa chỉ…")}
 else if(state==="partial")q.value=text;
 else if(state==="result"){
  const name=text.trim().replace(/^(?:chỉ đường (?:đến|tới)|tìm địa chỉ|tìm kiếm|tìm)\s+/i,"").trim();
  if(name){lookup(name);return}
  statusText("Chưa nghe rõ địa chỉ")
 }else statusText(text||"Đã dừng nghe")
};
function showResults(items,history=false){
 box.replaceChildren();box.hidden=false;box.historyMode=history;box.scrollTop=0;
 for(const [a,b,name] of items){
  const button=document.createElement("button");button.textContent=name;
  button.onclick=()=>{q.blur();if(a===null)lookup(name);else choose([a,b],name)};
  box.appendChild(button)
 }
 if(history&&items.length){
  const clear=document.createElement("button");clear.textContent="Xóa lịch sử";clear.style.color="#ffaeaa";
  clear.onclick=()=>{NavHost.clearRecent();q.value="";stopTrip();statusText("Đã xóa lịch sử")};box.appendChild(clear)
 }
 const cancel=document.createElement("button");cancel.textContent="Đóng";cancel.onclick=()=>{q.blur();box.hidden=true;statusText("Chọn điểm đến")};box.appendChild(cancel)
}
window.carDestination=(a,b,name)=>{
 if(!Number.isFinite(a)||!Number.isFinite(b)||Math.abs(a)>90||Math.abs(b)>180)return;
 stopTrip();choose([a,b],name);start()
};
function choose(p,name){
 steer(0);
 endMic();invalidate();
 if(name==="Điểm đã chọn")name=p.map(v=>v.toFixed(5)).join(", ");
 NavHost.rememberPlace(p[0],p[1],name);$("q").value=name;
 $("results").hidden=true;target=p;follow=false;
 if(pin)pin.remove();pin=L.circleMarker(p,{radius:10,fillOpacity:1,fillColor:"#ed4e39",color:"white"}).addTo(map);
 map.setView(p,16);$("go").hidden=false;statusText(name+" · "+vehicleName()+" · Gửi tọa độ tới Valhalla khi bấm Đi")
}
window.reply=(id,result)=>{if(id===sequence&&callback){const run=callback;callback=null;run(result)}};
window.lookup=function(text){
 text=text.trim();if(!text)return;stopTrip();NavHost.rememberQuery(text);$("q").value=text;$("q").blur();
 const ll=text.split(",").map(Number);
 if(/^[-+]?\d+(\.\d+)?\s*,\s*[-+]?\d+(\.\d+)?$/.test(text)&&Math.abs(ll[0])<=85&&Math.abs(ll[1])<=180)return choose(ll,text);
 statusText("Đang tìm địa điểm…");callback=items=>{if(items&&items.length){statusText("Chọn địa chỉ");showResults(items)}else {statusText("Không tìm thấy. Thử địa chỉ khác.");suggest(text,false,true)}};
 const id=++sequence;
 const timeout=setTimeout(()=>{if(id===sequence&&callback){callback=null;statusText("Tìm kiếm quá lâu. Thử lại hoặc chọn địa chỉ đã lưu.");suggest(text,false,true)}},12000);
 const done=callback;callback=items=>{clearTimeout(timeout);done(items)};
 try{NavHost.find(id,text)}catch(e){window.reply(id,[])}
};
$("search").onsubmit=e=>{e.preventDefault();lookup($("q").value)};
map.on("contextmenu",e=>{if(!route&&!busy){sequence++;choose([e.latlng.lat,e.latlng.lng],"Điểm đã chọn")}});
map.on("dragstart",()=>{dragging=true;follow=false;resumeAt=0;steer(0);orient()});
map.on("dragend",()=>{dragging=false;resumeAt=Date.now()+7000});
map.on("zoomstart",()=>{if(!follow&&resumeAt)resumeAt=Date.now()+7000});
$("plus").onclick=()=>{manualZoom();map.zoomIn()};$("minus").onclick=()=>{manualZoom();map.zoomOut()};
$("center").onclick=()=>{dragging=false;follow=true;resumeAt=0;manualZoomUntil=0;if(fresh()&&route)guide();else if(fresh())map.setView(gps,17,{animate:false});else statusText("Chờ GPS chính xác")};
function sendCar(...data){window.webkit?.messageHandlers?.car?.postMessage(['carMap',...data])}
function stopTrip(){
 sendCar('clear');
 cancelWait();endMic();follow=true;resumeAt=0;steer(0);manualZoomUntil=0;
 NavHost.cancelCue();
 sequence++;callback=null;route=null;busy=false;off=0;target=null;
 if(line)line.remove();if(pin)pin.remove();
 $("guide").hidden=$("go").hidden=$("results").hidden=true;$("search").hidden=false;statusText("Chọn điểm đến")
}
$("stop").onclick=stopTrip;$("sound").onclick=()=>{sound=!sound;if(!sound)NavHost.cancelCue();$("sound").textContent=sound?"Loa bật":"Loa tắt"};
function say(t){if(sound)NavHost.speak(t,route?.active?.point||"arrival")}
const distance=n=>n>=1000?(n/1000).toFixed(1)+" km":Math.round(n/10)*10+" m";
function direction(s){
 const m=s.maneuver;
 if(m.type==="arrive")return "Đến điểm đích";
 if(["roundabout","rotary","roundabout turn"].includes(m.type))return "Vào vòng xuyến"+(m.exit?", ra lối thứ "+m.exit:"");
 const turn=({"left":"Rẽ trái","right":"Rẽ phải","sharp left":"Rẽ gấp trái","sharp right":"Rẽ gấp phải","slight left":"Chếch trái","slight right":"Chếch phải","uturn":"Quay đầu","straight":"Đi thẳng"})[m.modifier]||"Tiếp tục";
 return turn+(s.name?" · "+s.name.slice(0,55):"")
}
function arrowFor(m){
 if(m.type==="arrive")return "⚑";
 if((m.type||"").includes("roundabout")||m.type==="rotary")return "↻";
 return ({left:"←",right:"→","slight right":"↗","slight left":"↖","sharp left":"↙","sharp right":"↘",uturn:"↶"})[m.modifier]||"↑"
}
function prepare(r){
 const pts=r.geometry.coordinates.map(([x,y])=>[y,x]),ds=[0];
 for(let i=1;i<pts.length;i++)ds.push(ds[i-1]+metres(pts[i-1],pts[i]));
 if(!ds[ds.length-1])throw Error();
 let ix=0;
 const steps=r.legs[0].steps.slice(1).map(s=>{
 const [x,y]=s.maneuver.location;
 while(ix<pts.length-1&&metres(pts[ix],[y,x])>2)ix++;
 return {at:ds[ix],point:y.toFixed(5)+","+x.toFixed(5),label:direction(s),arrow:arrowFor(s.maneuver),arrive:s.maneuver.type==="arrive",said:false}
 });
 return {pts,ds,steps,progress:0,duration:r.duration,total:ds[ds.length-1]}
}
function project(r,p){
 let best=Infinity,pos=0,scale=Math.cos(p[0]*Math.PI/180)*111320;
 for(let i=1;i<r.pts.length;i++){
 if(r.ds[i]<r.progress-40)continue;if(r.ds[i-1]>r.progress+450)break;
 const a=r.pts[i-1],b=r.pts[i],x=(a[1]-p[1])*scale,y=(a[0]-p[0])*110540,u=(b[1]-a[1])*scale,v=(b[0]-a[0])*110540;
 const t=Math.min(1,Math.max(0,-(x*u+y*v)/(u*u+v*v||1))),d=Math.hypot(x+t*u,y+t*v);
 if(d<best){best=d;pos=r.ds[i-1]+t*(r.ds[i]-r.ds[i-1])}
 }
 return {d:best,pos}
}
let twoWheels=!!NavHost.motorcycle?.();
const vehicleName=()=>twoWheels?"Xe máy":"Ô tô";
function vehicleLabel(){
 $("vehicle").textContent=vehicleName();
 $("vehicle").setAttribute("aria-label",vehicleName()+". Đổi sang "+(twoWheels?"ô tô":"xe máy"))
}
vehicleLabel();
$("vehicle").onclick=()=>{
 if(busy||route)return;
 cancelWait();twoWheels=!twoWheels;vehicleLabel();NavHost.setMotorcycle?.(twoWheels);
 if(!callback)statusText(vehicleName()+(target?" · Nhấn Đi để tính tuyến":" · Chọn điểm đến"))
};
function routePayload(start,end){
 const costing=twoWheels?"motor_scooter":"auto";
 const options=twoWheels?{use_primary:0.2,top_speed:50}:{width:1.9,use_living_streets:0.1,service_factor:3,service_penalty:100};
 return JSON.stringify({locations:[start,end].map(([lat,lon])=>({lat,lon})),costing,
  costing_options:{[costing]:{use_tracks:0,exclude_unpaved:true,...options}},
  format:"osrm",shape_format:"geojson",alternates:2})
}
function matchingRoute(data){
 if(!data||!Array.isArray(data.routes))throw Error("network");
 if(data.warnings?.some(w=>[208,401].includes(+w.code)))throw Error("access");
 const mode=twoWheels?"motor_scooter":"auto";
 const allowed=data.routes.filter(r=>{
  if(r.weight_name!==mode||!(r.duration>0)||!r.geometry?.coordinates?.length||r.legs?.length!==1||!(r.legs[0].steps?.length>=2))return false;
  const pts=r.geometry.coordinates;
  const gap=(point,p)=>metres([point[1],point[0]],p);
  if(gap(pts[0],originFix)>35||gap(pts[pts.length-1],target)>45)return false;
  return r.legs[0].steps.every(step=>{
   const tags=step.roadClasses||step.intersections?.flatMap(i=>i.classes||[])||[];
   return !tags.some(tag=>["restricted","unpaved"].includes(tag)||twoWheels&&tag==="motorway") &&
     !["walking","cycling"].includes(step.mode)
  })
 });
 if(!allowed.length)throw Error("access");
 return allowed.sort((a,b)=>a.duration-b.duration)[0]
}
let originFix;
function start(){
 if(busy||!target)return;
 if(waiting){cancelWait();statusText("Đã hủy chờ GPS");return}
 if(!fresh()){
  $("go").textContent="Hủy";statusText("Sẽ đi khi có GPS chính xác");
  waiting=setTimeout(()=>{cancelWait();statusText("Chưa có GPS chính xác. Bấm Đi để thử lại")},45000);return
 }
 if(metres(gps,target)<25){statusText("Bạn ở gần điểm đã chọn");return}
 sendCar('clear');NavHost.cancelCue();$("arrow").textContent="…";busy=true;lastTry=Date.now();$("go").hidden=$("search").hidden=true;$("guide").hidden=false;$("cue").textContent="Đang tính đường…";statusText("Tuấn Map · "+vehicleName());
 callback=result=>{
 busy=false;
 try{route=prepare(matchingRoute(result))}catch(e){route=null;if(line)line.remove();$("guide").hidden=true;$("go").hidden=$("search").hidden=false;statusText(e.message==="network"?"Chưa tải được tuyến. Kiểm tra mạng rồi bấm Đi.":"Chưa xác nhận được đường cho "+vehicleName().toLowerCase()+". Chọn điểm sát đường chính.");return}
 sendCar("route",route.pts);if(line)line.remove();line=L.layerGroup([L.polyline(route.pts,{color:"white",weight:11,opacity:.92}),L.polyline(route.pts,{color:"#075be2",weight:7})]).addTo(map);off=0;follow=true;manualZoomUntil=0;resumeAt=0;orient();
 if(fresh()){map.setView(gps,17,{animate:false});guide()}else $("cue").textContent="Chờ GPS"
 };
 originFix=gps.slice();
 const id=++sequence;
 setTimeout(()=>{if(id===sequence&&busy)window.reply(id,null)},24000);
 try{NavHost.route(id,routePayload(originFix,target))}catch(e){window.reply(id,null)}
}
$("go").onclick=start;
function guide(){
 if(!route||busy||!fresh())return;
 const r=route,{d,pos}=project(r,gps);
 if(d>35){sendCar("lost");track(gps,500);NavHost.cancelCue();$("arrow").textContent="…";$("cue").textContent="Đang kiểm tra lại vị trí…";if(++off>=3&&Date.now()-lastTry>15000)start();return}
 off=0;r.progress=Math.max(r.progress,pos);
 const head=trimRoute(r);
 const left=r.total-r.progress,step=r.steps.find(s=>s.at>=r.progress-6);
 if(left<25&&metres(gps,r.pts[r.pts.length-1])<30){
 const far=metres(gps,target)>45;stopTrip();const msg=far?"Đã tới cuối tuyến, hãy kiểm tra điểm đến":"Đã đến nơi";statusText(msg);say(msg);return
 }
 if(!step)return;
 if(step!==r.active){NavHost.cancelCue();r.active=step}
 $("arrow").textContent=step.arrow;
 const n=Math.max(0,step.at-r.progress);
 sendCar("step",r.segment,head,step.label,n,left,r.duration*left/r.total,step.at);
 if(d<=15&&here)here.setLatLng(head);
 track(d<=15?head:gps,n);
 $("cue").textContent=(n>15?distance(n)+" · ":"")+step.label;
 statusText("Còn "+distance(left)+" · khoảng "+Math.max(1,Math.round(r.duration*left/r.total/60))+" phút");
 if(!sound||step.said||n>150||step.at<r.progress)return;
 if(step.arrive){if(n>80||n<30)return;step.said=true;say("Còn khoảng "+Math.round(n/10)*10+" mét đến điểm đích");return}
 if(n<5)return;
 step.said=true;
 say((n>=20?"Sau "+Math.round(n/10)*10+" mét, ":"")+step.label.replace(" · ",", "))
}
let approx;
window.preview=(a,b,accuracy)=>{
 if(fresh()||route||target||!follow)return;
 if(here){here.remove();here=null}
 if(approx)approx.remove();
 steer(0);
 approx=carMarker([a,b],true);
 map.setView([a,b],accuracy>150?13:15,{animate:false});
 if(!listening&&!callback)statusText("Vị trí gần đúng · Chờ GPS")
};
let tolerance=0,activeLimit=null;
function speedColor(){
 $("speedBox").setAttribute("data-over",String(fresh()&&kmh!==null&&activeLimit!==null&&kmh>activeLimit+tolerance))
}
window.fix=(a,b,accuracy,age=0,speed=null,course=null,tol=0)=>{
 if(accuracy>25||age>5000)return;
 if(approx){approx.remove();approx=null}
 const first=!here;gps=[a,b];stamp=Date.now()-age;
 kmh=Number.isFinite(speed)?speed:null;tolerance=tol;speedColor();
 $("velocity").textContent=kmh===null?"—":String(Math.floor(kmh));
 if(!dragging&&resumeAt&&Date.now()>=resumeAt&&(route||!target)&&(kmh>=4||kmh===null)){
   follow=true;resumeAt=0;manualZoomUntil=0
 }
 updateHeading(gps,accuracy,course);
 if(!here)here=carMarker(gps);
 here.setLatLng(gps);orient();
 if(waiting){cancelWait();start();return}
 if(follow&&!route&&(kmh>=4||kmh===null&&headingKnown)){track(gps,500)}
 else if(follow&&!route){
   if(first)map.setView(gps,16,{animate:false});
   else if(map.getCenter().distanceTo(gps)>0.7)map.panTo(gps,{animate:false})
 }
 if(first&&!target&&!listening&&!callback)statusText("GPS sẵn sàng · Nhấn giữ để chọn đích");guide()
};
setInterval(()=>{if(!fresh()){$("velocity").textContent="—";speedColor()}if(route&&!busy&&!fresh()){NavHost.cancelCue();$("arrow").textContent="…";$("cue").textContent="Chờ GPS chính xác"}},2000);

// Vẽ đường dự phòng bên dưới ảnh nền. Tọa độ lấy từ cùng đồ thị với cảnh báo.
const floor=map.createPane("streetFloor");
floor.style.zIndex="150";floor.style.pointerEvents="none";
const sheet=L.DomUtil.create("canvas","",floor);
const namePane=map.createPane("streetNames");
namePane.style.zIndex="350";namePane.style.pointerEvents="none";
const namesCanvas=L.DomUtil.create("canvas","",namePane);
const pins=L.layerGroup().addTo(map);
let area=null,alerts=[],pendingPaint=false,failed=false,retries=0,refreshTimer;
function repaint(){
 if(pendingPaint)return;
 pendingPaint=true;
 requestAnimationFrame(()=>{pendingPaint=false;paint()})
}
function paint(){
 const {x:w,y:h}=map.getSize(); if(!w||!h)return;
 const screen=p=>map.latLngToContainerPoint(p),z=map.getZoom();
 const ratio=Math.min(window.devicePixelRatio||1,2);
 sheet.width=w*ratio;sheet.height=h*ratio;sheet.style.width=w+"px";sheet.style.height=h+"px";
 L.DomUtil.setPosition(sheet,map.containerPointToLayerPoint([0,0]));
 const c=sheet.getContext("2d");c.scale(ratio,ratio);c.fillStyle="#e3eae4";c.fillRect(0,0,w,h);
 c.lineCap="round";c.lineJoin="round";
 namesCanvas.width=sheet.width;namesCanvas.height=sheet.height;
 namesCanvas.style.width=w+"px";namesCanvas.style.height=h+"px";
 L.DomUtil.setPosition(namesCanvas,map.containerPointToLayerPoint([0,0]));
 const ink=namesCanvas.getContext("2d");ink.scale(ratio,ratio);
 const labels=[],names=new Set(),onScreen=(p,pad=0)=>p.x>=pad&&p.y>=pad&&p.x<=w-pad&&p.y<=h-pad;
 pins.clearLayers();
 if(!area)return;
 const scale=Math.max(.32,Math.min(2,Math.pow(2,z-17)));
 for(const [type,name,coords] of area.roads){
  const arterial=/^(motorway|trunk|primary|secondary|tertiary)/.test(type);
  if(z<14&&!arterial)continue;
  let longest=0,mid,angle,prev;
  c.beginPath();
  for(let j=0;j<coords.length;j+=2){
   const p=screen([coords[j],coords[j+1]]);
   if(!prev)c.moveTo(p.x,p.y);
   else{
    c.lineTo(p.x,p.y);
    const dx=p.x-prev.x,dy=p.y-prev.y,len=Math.hypot(dx,dy);
    const center={x:(prev.x+p.x)/2,y:(prev.y+p.y)/2};
    if(len>longest&&onScreen(center,18)){longest=len;mid=center;angle=Math.atan2(dy,dx)}
   }
   prev=p
  }
  c.lineWidth=(arterial?12:7)*scale+2;c.strokeStyle="#b6c6c8";c.stroke();
  c.lineWidth-=2;c.strokeStyle=arterial?"#ffd980":"#fff";c.stroke();
  if(mid&&name&&z>=14)labels.push({name,mid,angle,longest,arterial})
 }
 const brush=satellite?ink:c;
 brush.font="bold 12px sans-serif";brush.textAlign="center";brush.textBaseline="middle";brush.lineWidth=3;
 const used=[];
 for(const o of labels.sort((a,b)=>b.arterial-a.arterial||b.longest-a.longest)){
  const {name,mid,angle}=o;
  if(names.has(name)||used.some(p=>Math.hypot(mid.x-p.x,mid.y-p.y)<85))continue;
  names.add(name);used.push(mid);brush.save();brush.translate(mid.x,mid.y);
  brush.rotate(Math.cos(angle-rotation*Math.PI/180)<0?angle+Math.PI:angle);
  brush.strokeStyle=satellite?"#102530":"#fff";brush.strokeText(name,0,0);brush.fillStyle=satellite?"white":"#253c4f";brush.fillText(name,0,0);brush.restore()
 }
 if(z<14)return;
 const spots=[];
 for(const [a,b,k,title] of [...alerts,...area.pins].sort((a,b)=>Number(b[2]===5)-Number(a[2]===5))){
  const p=screen([a,b]);if(!onScreen(p,6))continue;
  const other=spots.find(o=>Math.hypot(p.x-o.x,p.y-o.y)<(z<16?38:27));
  if(other){if(!other.names.includes(title)){other.names.push(title);other.mark.getPopup().getContent().textContent=other.names.join(" · ")}continue}
  const symbol=k===12?(title.match(/\d+/)||["!"])[0]:({1:"🏘",2:"🏘",3:"🚆",4:"⚠",5:"📷",6:"🏫",7:"🚦",8:title.includes("trái")?"↰":title.includes("phải")?"↱":"!",9:"🚗",10:"!",11:"🏘"})[k]||"!";
  const style=k===12?" speedPin":(k===9||k===8&&title.startsWith("Cấm"))?" prohibited":"";
  const icon=L.divIcon({className:"pinSign"+style,html:symbol,iconSize:[26,26],iconAnchor:[13,13]});
  const label=document.createElement("span");label.textContent=title;
  const mark=L.marker([a,b],{icon,title,keyboard:false}).bindPopup(label,{autoPan:false}).addTo(pins);
  spots.push({...p,mark,names:[title]})
 }
}
function describeLayer(){
 panel.classList.toggle("satellite",satellite);
 $("base").textContent=satellite?"Đường":"Vệ tinh";
 $("base").setAttribute("aria-pressed",String(satellite));
 $("base").setAttribute("aria-label",satellite?"Chuyển sang bản đồ đường":"Chuyển sang ảnh vệ tinh");
 $("credit").textContent=(satellite?"Esri, Vantor, Earthstar Geographics, GIS User Community · ":"")+"© OpenStreetMap contributors · ODbL · Valhalla"
}
function setLayer(on,save){
 satellite=on;failed=false;retries=0;clearTimeout(refreshTimer);refreshTimer=null;
 if(save)NavHost.setSatellite(on);
 describeLayer();noteTiles();tiles.setUrl(on?imagery:streets);repaint()
}
describeLayer();
$("base").onclick=()=>setLayer(!satellite,true);
function noteTiles(){
 $("tileNote").hidden=!failed;
 $("tileNote").textContent=area&&area.roads.length?"Đang dùng nền dự phòng · Thử lại":"Lỗi tải nền · Thử lại"
}
function visibleTiles(){
 return Array.from(tiles.getContainer().querySelectorAll("img")).filter(i=>{
  if(!i.getBoundingClientRect)return true;
  const r=i.getBoundingClientRect();
  return r.bottom>0&&r.right>0&&r.top<innerHeight&&r.left<innerWidth
 })
}
function retryTiles(){
 clearTimeout(refreshTimer);refreshTimer=null;
 const missing=visibleTiles().filter(i=>i.complete&&!i.naturalWidth);
 for(const img of missing)img.src=img.src;
 if(!missing.length&&failed)tiles.redraw()
}
$("tileNote").onclick=()=>{if($("tileNote").textContent==="Thử lại vệ tinh")setLayer(true,true);else {retries=0;retryTiles()}};
function checkTiles(){
 refreshTimer=null;
 const imgs=visibleTiles();
 const loaded=imgs.filter(i=>i.naturalWidth>0).length;
 if(loaded){
  failed=false;noteTiles();
  if(loaded===imgs.length){retries=0;return}
 }else if(satellite){
  setLayer(false,false);
  $("tileNote").hidden=false;$("tileNote").textContent="Thử lại vệ tinh";
  setTimeout(()=>{if(!failed)$("tileNote").hidden=true},4500);return
 }else if(imgs.length&&imgs.every(i=>i.complete)){failed=true;noteTiles()}
 if(retries<3)refreshTimer=setTimeout(()=>{retries++;retryTiles()},1800*2**retries)
}
tiles.on("tileerror",e=>{
 if(e.tile && satellite!==e.tile.src.startsWith("https://services.arcgisonline.com/"))return;
 if(!refreshTimer)refreshTimer=setTimeout(checkTiles,satellite?4000:1200)
});
tiles.on("load",()=>{
 const imgs=visibleTiles();
 if(imgs.some(i=>i.naturalWidth>0)){failed=false;noteTiles()}
 if(imgs.length&&imgs.every(i=>i.naturalWidth>0)){retries=0;clearTimeout(refreshTimer);refreshTimer=null}
});
window.addEventListener("online",()=>{retries=0;retryTiles()});
map.on("moveend zoomend resize",repaint);
if(window.ResizeObserver)new ResizeObserver(()=>map.invalidateSize({animate:false})).observe($("map"));
window.layerData=(data,items,limit)=>{
 if(data!==undefined){area=data;noteTiles()}
 const changed=data!==undefined || JSON.stringify(items.map(i=>i.slice(0,4)))!==JSON.stringify(alerts.map(i=>i.slice(0,4)));
 alerts=items;
 activeLimit=limit??null;speedColor();
 $("speedSign").hidden=!limit;$("speedSign").textContent=limit||"";
 $("nextSign").hidden=!items.length;
 if(items.length){
  const next=items.find(i=>i[2]===5&&i[3]!=="Camera giao thông"&&i[4]<=items[0][4]+65)||items[0];
  $("nextSign").textContent=next[3]+" · "+next[4]+" m"
 }
 if(changed)repaint()
};
setInterval(()=>{if(!fresh()&&(!$("speedSign").hidden||alerts.length))layerData(undefined,[],null)},1500);
