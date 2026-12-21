(() => {
  "use strict";
  const $=id=>document.getElementById(id);
  $("jscheck").textContent="External local script: working";
  let best=0, score=0;
  try { best=Number(localStorage.getItem("orbitBest")||0); localStorage.setItem("orbitTest","ok"); $("storagecheck").textContent="Storage: read/write working; reopen to test best score"; }
  catch(e){ $("storagecheck").textContent="Storage unavailable: "+e.name; }
  $("best").textContent=best;
  const glCanvas=document.createElement("canvas");
  try { $("webglcheck").textContent="WebGL: "+((glCanvas.getContext("webgl2")||glCanvas.getContext("webgl"))?"available":"unavailable"); }
  catch(e){ $("webglcheck").textContent="WebGL unavailable"; }
  fetch("level.json").then(r=>r.json()).then(v=>{$("fetchcheck").textContent="Local JSON fetch: "+v.message}).catch(e=>{$("fetchcheck").textContent="Local JSON fetch unavailable: "+e.name});
  const audio=new Audio("tone.wav");
  $("sound").onclick=()=>audio.play().then(()=>{$("audioresult").textContent="Local audio started."}).catch(e=>{$("audioresult").textContent="Local audio unavailable: "+e.name;});
  const c=$("arena"),ctx=c.getContext("2d"), orb={x:360,y:210,vx:180,vy:140}, r=28;
  let last;
  function frame(t){
    const dt=last?Math.min((t-last)/1000,.05):0;last=t;
    orb.x+=orb.vx*dt;orb.y+=orb.vy*dt;
    if(orb.x<r||orb.x>c.width-r){orb.vx*=-1;orb.x=Math.max(r,Math.min(c.width-r,orb.x))}
    if(orb.y<r||orb.y>c.height-r){orb.vy*=-1;orb.y=Math.max(r,Math.min(c.height-r,orb.y))}
    ctx.fillStyle="#101f2d";ctx.fillRect(0,0,c.width,c.height);
    ctx.strokeStyle="#1c3446";for(let x=0;x<c.width;x+=48){ctx.beginPath();ctx.moveTo(x,0);ctx.lineTo(x,c.height);ctx.stroke()}
    for(let y=0;y<c.height;y+=48){ctx.beginPath();ctx.moveTo(0,y);ctx.lineTo(c.width,y);ctx.stroke()}
    ctx.shadowColor="#78f1cf";ctx.shadowBlur=20;ctx.fillStyle="#78f1cf";ctx.beginPath();ctx.arc(orb.x,orb.y,r,0,Math.PI*2);ctx.fill();ctx.shadowBlur=0;
    requestAnimationFrame(frame);
  }
  c.addEventListener("pointerdown",e=>{
    const b=c.getBoundingClientRect(), x=(e.clientX-b.left)*c.width/b.width,y=(e.clientY-b.top)*c.height/b.height;
    if(Math.hypot(x-orb.x,y-orb.y)<r+20){
      score++;orb.vx*=-1;orb.vy*=-1;$("score").textContent=score;
      if(score>best){best=score;$("best").textContent=best;try{localStorage.setItem("orbitBest",String(best))}catch(_){}}
    }
  });
  requestAnimationFrame(frame);
  console.log("GameBox local demo started");
})();
