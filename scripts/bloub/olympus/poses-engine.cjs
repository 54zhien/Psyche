/*! Bloub · meowsora 83cfdbc8
MIT License

Copyright (c) 2026 Jérémy Perret
Copyright (c) 2026 MeowSora

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/
'use strict'

module.exports = function makePoses(PsycheFlat, flatEyes) {
const Aeon=(()=>{
const cast=[
 ['helios','赫利俄斯','日轮','光芒缓缓旋转，沿着外圈依次伸缩。','#F69A23'],
 ['iris','伊里斯','雨珠','弹出一颗水珠，落下时轻轻接住。','#258FDC'],
 ['nyx','倪克斯','月蚀','月影掠过，弯月里亮起一颗小星。','#7363D7'],
 ['hestia','赫斯提亚','炉火','两侧火舌交替升起，在焰尖汇合。','#ED6646'],
 ["psyche","普绪克","灵蝶","上翼轻合，下翼跟着收拢，振翅后滑翔一小段。","#9561E8"],
 ["eros","厄洛斯","心跳","两瓣先后跳动，第二拍轻一点，停一会儿再跳。","#ED4770"],
 ["persephone","珀耳塞福涅","春花","花苞松开，五片花瓣依次舒展，再慢慢合拢。","#21B58C"],
 ["atlas","阿特拉斯","星环","星环随轨道倾斜，小星从身后绕到眼前。","#4366D8"],
 ["chronos","柯罗诺斯","时砂","上半部一点点流向下半部，蓄满后翻转。","#DA8932"],
 ["asteria","阿斯忒里亚","星芒","四个星角轮流伸展，余光在身旁闪一下。","#F3A21B"],
 ["thetis","忒提斯","游鱼","尾鳍轻摆着向前游，偶尔吐出两颗小气泡。","#159FC0"],
 ["callisto","卡利斯托","小熊","一只耳朵先竖起，另一只跟上，歪头听了一会儿。","#BB7753"],
 ["dionysus","狄俄尼索斯","葡萄","果粒从上到下依次回弹，叶子最后才停住。","#9056C7"],
 ["gaia","盖亚","新芽","种子轻轻鼓起，两片叶子一先一后向外舒展。","#69A738"],
 ["zeus","宙斯","雷光","两端向中心蓄力，沿斜线闪出，再弹回原位。","#EF7929"],
 ["ariadne","阿里阿德涅","线团","线头沿着外圈松开，停一会儿，再卷回身边。","#E25891"],
 ["orpheus","俄耳甫斯","音符","一轻一重地跳两下，符尾慢半拍才落下来。","#5370D9"]
];
const modes=[["idle","待机",12],["thinking","思考",4.2],["play","回复与朗读",2],["wide","看图与听音",1.8],["wink","朗读结束",1.6],["egg","加载会话",1.8],["hexagon","读写文件",1.6],["orbit","调用工具",3.4],["comet","委派任务",2.4],["swirl","整理记忆",1.3],["notify","等你回复",2.2],["sleep","定时等待",2.4],["alert","运行出错",2.4],["exclaim","任务中断",2],["burst","回复完成",2.6]];
const clocks=Object.fromEntries(modes.map(([key,,s])=>[key,s]));
const {sin,cos,max,min,abs,exp,PI,pow}=Math,T=2*PI,white='#fff';
const n=v=>Math.round(v*100)/100,pt=(x,y)=>n(x)+' '+n(y),mix=(x,y,k)=>x+(y-x)*k;
const mod=v=>v-Math.floor(v),lim=v=>min(1,max(0,v));
const ease=(v,a,b)=>{const x=lim((v-a)/(b-a));return x*x*x*(10+x*(-15+6*x))};
const hold=(v,a,b,c,d)=>ease(v,a,b)-ease(v,c,d);
const bell=(u,c,w)=>exp(-((u-c)**2)/(w*w));
const peak=(u,c,w)=>bell(u,c,w)+bell(u,c-1,w)+bell(u,c+1,w);
const group=(body,x=0,y=0,a=0,sx=1,sy=sx)=>'<g transform="translate('+pt(x,y)+') rotate('+n(a)+') scale('+pt(sx,sy)+')">'+body+'</g>';
const fade=(body,k)=>k<.001?'':k>.999?body:'<g opacity="'+n(k)+'">'+body+'</g>';
const line=(d,w,c)=>'<path fill="none" stroke="'+c+'" stroke-width="'+n(w)+'" stroke-linecap="round" stroke-linejoin="round" d="'+d+'"/>';
const dot=(x,y,r,c)=>r<.05?'':'<circle fill="'+c+'" cx="'+n(x)+'" cy="'+n(y)+'" r="'+n(r)+'"/>';
const blob=(d,c)=>'<path d="'+d+'Z" fill="'+c+'"/>';
const star=(x,y,r,c,a=0)=>r<.05?'':group(blob('M0 -20C4 -20 2 -4 17 -3C22 -2 22 2 17 3C3 5 4 20 0 20C-4 20 -2 5 -17 3C-22 2 -22 -2 -17 -3C-2 -5 -4 -20 0 -20',c),x,y,a,r/20);
const capsule=(w,h)=>'<rect fill="white" x="'+n(-w/2)+'" y="'+n(-h/2)+'" rx="'+n(min(w,h)/2)+'" width="'+n(w)+'" height="'+n(h)+'"/>';
const face=(x,y,a,w,h,dist=24,z=0)=>group(group(capsule(w,h),-dist,0,-z)+group(capsule(w,h),dist,0,z),x,y,a);
const curved=(dist,amp,w=10)=>[-dist,dist].map(x=>line('M'+pt(x-14.5,0)+'q'+pt(14.5,amp)+' 29 0',w,white)).join('');
// Close each eye in its native coordinate system before arching the lid.
// The capsule and the round-capped curve meet at the same width and height.
function smilingEye(w,h,k,bend){
 if(bend===0)return capsule(mix(w,38,k),mix(h,11,k));
 return line('M-13.5 0q'+pt(13.5,-21*bend)+' 27 0',11,white);
}
function idleEyes(i,blink=0,wink=0,fullness=0,joy){
 if(i===2){
   // The original circle's eye coordinates include its gaze. Scale the
   // complete face about the sphere centre, keeping both eye transforms.
   return flatEyes[0].map(({w,h,coefficients:b},j)=>{
      const side=j?1:-1,shut=lim(blink+(j?wink:0)),k=fullness;
      const a=-10*PI/180,oval=[cos(a),sin(a),-sin(a),cos(a)];
      const m=oval.map((v,z)=>mix(mix(v,b[z],k),[1,0,0,1][z],shut));
      m.push(mix(side*21.8,b[4]*.93,k),mix(side*.55,b[5]*.93,k));
      return '<g transform="matrix('+m.map(v=>Math.round(v*10000)/10000).join(' ')+')">'+capsule(mix(mix(21,.93*w,k),29,shut),mix(mix(40.5,.93*h,k),9,shut))+'</g>';
   }).join('');
 }
 if(i===1){
   return [-1,1].map(side=>{
      const progress=joy?.(side);
      const shut=joy?ease(progress,0,.55):lim(blink+(side>0?wink:0));
      if(joy)return group(smilingEye(22,43,shut,ease(progress,.55,1)),side*23,-side*1.6,-10*(1-shut));
      return group(capsule(mix(22,30,shut),mix(43,9,shut)),side*23,-side*1.6,-10*(1-shut));
   }).join('');
 }
 const e=flatEyes[i>=4?0:i],cx=(e[0].coefficients[4]+e[1].coefficients[4])/2,cy=(e[0].coefficients[5]+e[1].coefficients[5])/2;
 return e.map(({w,h,coefficients:b},j)=>{
  const progress=joy?.(j?1:-1);
  const k=joy?ease(progress,0,.55):lim(blink+(j===1?wink:0));
  const m=b.map((v,h)=>h<4?mix(v,[1,0,0,1][h],k):h===4?(v-cx):v-cy);
  const lid=joy?smilingEye(w,h,k,ease(progress,.55,1)):capsule(mix(w,29,k),mix(h,8,k));
  return '<g transform="matrix('+m.map(n).join(' ')+')">'+lid+'</g>';
 }).join('');
}
// Every silhouette has a matching sequence of arcs for the transition into dots.
function contour(P,col,round=0,rad=16.5,angles=null){
 const count=(P.length-2)/6;
 if(round>.99999)return dot(0,0,rad,col);
 if(round>0){
   const start=Math.atan2(P[1],P[0]);
   const arc=j=>angles?angles[j]:start+T*j/count;
   const ring=[cos(arc(0)),sin(arc(0))];
   for(let j=0;j<count;j++){
     const a=arc(j),b=arc(j+1),k=4/3*Math.tan((b-a)/4);
     ring.push(cos(a)-k*sin(a),sin(a)+k*cos(a),cos(b)+k*sin(b),sin(b)-k*cos(b),cos(b),sin(b));
   }
   P=P.map((v,i)=>mix(v,rad*ring[i],round));
 }
 return blob('M'+pt(P[0],P[1])+'C'+P.slice(2).map(n).join(' '),col);
}
// At the wrap the identical rim is subdivided at the opposite end.
// The position and the velocity of each point on the rim are continuous.
function splitCubic(b,t){
 const lerp=(x,y)=>x.map((a,j)=>a+(y[j]-a)*t);
 const [p0,p1,p2,p3]=[0,2,4,6].map(i=>b.slice(i,i+2));
 const a=lerp(p0,p1),m=lerp(p1,p2),z=lerp(p2,p3),c=lerp(a,m),d=lerp(m,z),e=lerp(c,d);
 return [[...p0,...a,...c,...e],[...e,...d,...z,...p3]];
}
function splitRim(row,end){
 const j=end?0:18,u=end?.37:.34,v=end?.68:.58;
 const [a,cd]=splitCubic(row.slice(j,j+8),u);
 const [b,c]=splitCubic(cd,(v-u)/(1-u));
 return row.slice(0,j).concat(a,b.slice(2),c.slice(2),row.slice(j+8));
}
const seam=[-15,-106, 3,-109,34,-79,34,-53,
  34,-41,27,-29,37,-28,
  48,-26.9,44,-59,56,-56,
  71,-52.25,86,-11,86,15];
const velocity=[0,0, 0,0,-4,-2,-4,-7,
  -4,-7,-4,-8,-5,-8,
  -6,-8,-7,-10,-7,-10,
  -6,-9,0,-6,0,0];
const startSpeed=splitRim(velocity,false),endSpeed=splitRim(velocity,true);
const flamePath=[
  seam,
  [-15,-106, 2,-108.8333,28,-86,28,-63,
   28,-53,24,-45,33,-44,
   45,-42.667,35,-69,48,-65,
   62,-60.69,61,-36,68,-30,
   71.5,-27,73,-27,76,-23,
   82,-15,86,2,86,15],
  [-15,-106, -2,-108.167,11,-94,17,-82,
   20,-76,24,-72,29,-70,
   34,-68,39,-64,42,-58,
   49,-44,48,-28,56,-27,
   62,-26.25,63,-34,70,-30,
   79,-24.86,86,0,86,15],
  [-15,-106, -5,-107.667,6,-97,13,-88,
   17.2,-82.6,20,-79,25,-74,
   30,-69,33,-65,35,-60,
   41,-45,32,-25,44,-24,
   54,-23.167,50,-50,62,-46,
   77,-41,86,-7,86,15],
  seam
];
function risingEdge(p,heat,climb,hip,roll,fire){
 const z=p*4,i=Math.floor(z),t=z-i;
 const path=flamePath.map((arr,k)=>{
   const rim=arr.map((n,j)=>{
     const y=arr[j|1],up=ease(-y,44,107),low=1-ease(-y,-8,38);
     const tongue=j>=16&&j<22?[1,.91,.57,.12,1][k]:(j>=28&&j<34?[0,.16,.59,.89,0][k]:0);
     const burn=tongue*fire;
     return n+(j%2===0?up*heat+low*hip-2.15*burn:-up*climb+low*roll-6.6*burn);
   });
   return k===0||k===4?splitRim(rim,k===4):rim;
 });
 const a=path[max(0,i-1)],b=path[i],c=path[i+1],d=path[min(4,i+2)];
 return b.map((x,j)=>{
   const u=i===0?startSpeed[j]:.49*(c[j]-a[j]),v=i===3?endSpeed[j]:.49*(d[j]-x);
   return x+t*(u+t*(3*(c[j]-x)-2*u-v+t*(u+v-2*(c[j]-x))));
 });
}
// The short, broad curl climbing the left side meets the long right
// flame at the same tip. Subdivide the same continuous rim at both ends
// of the stroke so the curl can disappear above and restart below.
function cutBack(curve,times){
 const out=curve.slice(0,2);
 let from=0,tail=curve;
 for(const at of times){
   const [part,rest]=splitCubic(tail,(at-from)/(1-from));
   out.push(...part.slice(2));tail=rest;from=at;
 }
 return out.concat(tail.slice(2));
}
const leftPoses=[
 [-86,16,-86,5,-85,0,-84,-6,
   -82,-18,-80,-31,-73,-32,
   -66,-33,-66,-21,-59,-22,
   -50,-23.286,-49,-41,-41,-54,
   -28,-75.125,-30,-103.5,-15,-106],
 [-86,16,-86,2,-85,-5,-83,-14,
   -80,-27.5,-75,-50,-66,-51,
   -56,-52.11,-62,-31,-52,-31,
   -40,-31,-42,-50,-34,-68,
   -26,-86,-29,-103.667,-15,-106],
 [-86,16,-86,-2,-82,-12,-78,-24,
   -72,-42,-66,-65,-55,-66,
   -45,-66.91,-54,-45,-44,-45,
   -34,-45,-35,-64,-30,-78,
   -25,-92,-27,-104,-15,-106],
 [-86,16,-86,-6,-77,-25,-69,-37,
   -59,-52,-59,-74,-49,-76,
   -40,-77.8,-45,-64,-37,-64,
   -30,-64,-30,-80,-27,-89,
   -24,-98,-23,-104.667,-15,-106]
];
function leftEdge(phase,lx,ly,tx,ty,stretch,heat){
 const corner=-46+stretch,high=-52+heat*1.55;
 const lower=[lx,ly,lx,ly-35,corner-22,high+18,corner,high];
 const upper=[corner,high,corner+22,high-18,tx-14,ty+14/6,tx,ty];
 const start=cutBack(lower,[.16,.35,.56]).concat(upper.slice(2));
 const end=lower.concat(cutBack(upper,[.245,.49,.76]).slice(2));
 const poses=[start,...leftPoses.map((pose,k)=>pose.map((x,j)=>{
   const y=pose[j|1],low=1-ease(-y,-6,36),high=ease(-y,52,106);
   const lobe=j>=10&&j<=15?[.52,1,.9,.46][k]:0;
   return j%2===0?x+low*(lx+86)+high*(tx+15)+1.7*lobe*heat:x+low*(ly-16)+high*(ty+106)-5*lobe*heat;
 })),end];
 const z=phase*5,i=Math.floor(z),t=z-i;
 const a=poses[max(0,i-1)],b=poses[i],c=poses[i+1],d=poses[min(5,i+2)];
 return b.map((v,j)=>{
   const u=i===0?0:.49*(c[j]-a[j]),w=i===4?0:.49*(d[j]-v);
   return v+t*(u+t*(3*(c[j]-v)-2*u-w+t*(u+w-2*(c[j]-v))));
 });
}
// Each side is drawn from the top seam to the bottom. Reverse the
// second cubic rail so the two cheeks are one continuous silhouette.
function paired(right,left=right){
 const p=right.slice();
 for(let k=left.length-4;k>=0;k-=2)p.push(-left[k],left[k+1]);
 return p;
}
function moveRound(body,c,round,r,spin=0){
 return group(contour(body,c,round,r),0,0,spin*(1-round));
}
function sphere(R,c,f,z){
 const k=.5522847498*R;
 return contour([0,-R, k,-R,R,-k,R,0, R,k,k,R,0,R, -k,R,-R,k,-R,0, -R,-k,-k,-R,0,-R],c,f,z);
}
function make(i,c,q,live,drive=0,pitch=0,round=0,r=16.5,mode='idle',motion){
 let dx=0,dy=0,turn=0,sx=1,sy=1,ex=7,ey=0,ea=0,es=1,P,angles,outline,extra='',blink=0,fullness=0;
 const time=12*q/T, L=live?1:0;
 switch(i){
 case 0:{
   // Angle and radial profile are independent. Sample the travelling wave in
   // world coordinates so the three-ray phase advance wraps seamlessly.
   const drift=live?T*time/32:0, base=-PI/2-PI/8,step=PI/4;
   const polar=(a,r)=>[r*cos(a),r*sin(a)];
   const wave=a=>2*(a+drift)-4*q+.52*sin(2*q-.4);
   const valley=a=>75-1.6*drive+L*(3.8*cos(wave(a)+.59)+1.75*sin(3*(a+drift)+3*q));
   P=polar(base,valley(base));
   for(let j=0;j<8;j++){
     const a=base+j*step,b=a+step,z=(a+b)/2,v=wave(z);
     const surge=.5+.5*cos(v);
     const crest=105+7.4*drive+(motion?.ray?.(j)??0)+L*(9.4*cos(v)+4.9*sin(3*(z+drift)+3*q+.5)+2.2*sin(5*q));
     const tip=z+L*(.033*sin(v+.62)+.014*cos(3*(z+drift)-2*q));
     const shoulder=.158+L*(.023-.042*surge);
     const curve=.143+L*.013*sin(v-.27);
     P.push(...polar(a+curve,valley(a)),...polar(tip-shoulder,crest),...polar(tip,crest),
            ...polar(tip+shoulder,crest),...polar(b-curve,valley(b)),...polar(b,valley(b)));
   }
   if(live)outline=group(contour(P,c,round,r),0,0,drift*180/PI);
   ex=7;ey=-1;ea=1;
   break;
 }
 case 1:{
   const f=mod((time+.25)/6),second=time>5.75&&time<11.75;
   const strength=second? .76:1;
   const jump=L*hold(f,.21,.281,.565,.666);
   const flight=L*lim((f-.258)/.347);
   const bounce=lim(4*flight*(1-flight));
   const pre=L*peak(f,.158,.048),pop=L*peak(f,.267,.061),impact=L*peak(f,.648,.045),echo=L*peak(f,.73,.061);
   const full=motion?.dome??L*hold(f,.235,.35,.545,.672);
   const slope=10*sin(3*q-.45)+3.6*sin(5*q);
   const tipX=live?slope*(1-full)+4.4*sin(8*q)*full:19*pitch+3*sin(q);
   const tipY=-95+27*full+14*pre-10*pop+14*impact-6*echo-5*drive+(motion?.tipDrop??0);
   const rad=12.3+23*full+6.2*(pre+impact);
   const width=79-4*pop+5*impact-1.7*echo+2.5*drive;
   const bottom=88-1.7*full;
   P=[tipX,tipY,
     tipX+rad,tipY, width,-33+8*full,width,11,
     width,56,47,bottom,0,bottom,
     -45,bottom,-width,58,-width,12,
     -width,-30+6*full,tipX-rad,tipY,tipX,tipY];
   if(jump>.001){
     const bx=mix(tipX,6*sin(T*flight),bounce);
     const by=mix(tipY+18,-117-9*strength,lim(1-(1-bounce)**1.6));
     extra=dot(bx,by,(13.2+1.6*strength)*jump,c);
   }
   ex=5;ey=17-5*full+1.8*impact;ea=1;es=1;
   turn=2.9*sin(3*q-.7);
   sx=1+.05*pre+.057*impact-.027*pop-.025*echo;
   sy=1-.057*pre-.066*impact+.038*pop+.031*echo;
   dy=1+88*(1-sy)+2.1*cos(3*q);
   break;
 }
 case 2:{
   const wave=.5+.5*cos(2*q-.23*sin(2*q)-.18);
   const e=live?ease(wave,.003,.72):motion?.eclipse??lim(.75+.21*pitch-.29*drive);
   // Local moon coordinates, with the bite facing straight up. Its two
   // endpoints always share a diameter, even during the phase transition.
   const R=93,span=.744*e,edge=R*sin(span),h=-R*cos(span),lip=12*e,gap=edge-lip;
   const side=10.5*e,mi=h+lip,k=.552284749831,inside=mi+gap;
   const a=[-edge,h],b=[-edge+cos(span)*side,h-sin(span)*side, -gap,h-lip*.28, -gap,mi];
   const d=[gap,h-lip*.28,edge-side*cos(span),h-side*sin(span),edge,h];
   if(round===0){
     const arc='A'+pt(gap,gap)+' 0 0 0 '+pt(gap,mi);
     const disc='A'+pt(R,R)+' 0 1 1 '+pt(...a);
     outline=gap<.07?dot(0,0,R,c):group(blob('M'+pt(...a)+'C'+b.map(n).join(' ')+arc+'C'+d.map(n).join(' ')+disc,c),0,0,45);
   }else{
     const local=[...a,...b,-gap,mi+k*gap,-k*gap,inside,0,inside,k*gap,inside,gap,mi+k*gap,gap,mi,...d];
     const start=-PI/2+span;
     for(let j=0;j<5;j++){
       const step=(T-2*span)/5,a=start+step*j,b=a+step,k=4/3*Math.tan(step/4);
       local.push(R*(cos(a)-k*sin(a)),R*(sin(a)+k*cos(a)),R*(cos(b)+k*sin(b)),R*(sin(b)-k*cos(b)),R*cos(b),R*sin(b));
     }
     P=[];
     for(let j=0;j<local.length;j+=2)P.push((local[j]-local[j+1])*Math.SQRT1_2,(local[j]+local[j+1])*Math.SQRT1_2);
   }
   fullness=live||motion?1-ease(e,.012,.84):0;
   ex=4*(1-fullness)-28*e;ey=2*(1-fullness)+28*e;ea=1-fullness;es=1;
   const light=ease(e,.365,.94);
   const radius=(18+4*sin(q*5+.63)+4*drive)*light;
   extra=star(51+3*sin(2*q),-43+4*cos(4*q),radius,c,13*sin(q*3));
   turn=(-4.5*cos(q*2)-1.8*sin(4*q))*(1-fullness);
   dx=3*e;dy=2+2.4*sin(q*2-.6);

   break;
 }
 case 3:{
   const laps=live?11:mode==='sleep'?1:Math.max(1,Math.round(clocks[mode]/1.13));
   const beat=live?11*q+.71+.59*sin(3*q+.2)+.35*sin(4*q-.8)+.24*sin(7*q+.57):laps*q+.22*sin(q)-1.55;
   const p=mode==='egg'?.035+.775*ease(q/T,.105,.9):mod(beat/T+.109);
   const up=live?sin(beat-2.36)+.39*sin(6*q-.64)+.2*sin(17*q-.52):.78*drive;
   const roll=live?.79*sin(beat-.4)+.21*sin(7*q-.43):.48*pitch;
   const hip=2.12*roll,breath=L*(.84*sin(5*q)+.28*cos(beat));
   const bx=.8+.85*roll,by=91+.69*cos(beat-.6)*L-1.52*drive;
   const rx=86+hip+breath,ry=15+1.1*roll,lx=-86+hip-breath,ly=16-1.6*roll;
   const heat=live?4+3.3*sin(beat-3.9)+1.8*sin(7*q-.92):3*pitch;
   const climb=live?5.45*up:4.2*drive;
   const wave=live?4.05*sin(beat-2.1)+1.3*sin(7*q-1.6):1.6*pitch;
   const glow=live?.68*sin(4*q+.53)+.32*sin(7*q+2.53):.3*drive;
   P=risingEdge(p,heat,climb,hip+breath,1.1*roll,glow);
   const tx=P[0],ty=P[1];
   const leftPhase=live?mod(p+.065+.057*sin(3*q-.8)+.036*sin(5*q+.46)):mod(p+.065+.043*sin(q-.15));
   const strength=live?.66*sin(5*q-1.1)+.31*cos(3*q+1.24):0;
   const back=leftEdge(leftPhase,lx,ly,tx,ty,wave*.65,strength);
   P.push(rx,ry+.565*(by-ry),bx+.566*(rx-bx),by,bx,by,
     bx-.57*(bx-lx),by,lx,ly+.568*(by-ly),lx,ly,...back.slice(2));
   angles=[-PI/2,-1.24,-1.02,-.813,-.565,-.35,.17,PI/2,2.94,3.38,3.75,4,4.34,PI*1.5];
   ex=1+.56*roll;ey=22+.49*roll;ea=-3+.43*roll;es=.98;
   blink=peak(q/T,.453,.009);
   break;
 }
 case 4:{
   // A wing stroke folds in depth. The lighter hindwings follow the
   // forewings, and the body gains height on the downstroke.
   const beat=live?10*q+.62*sin(3*q)+.34*sin(6*q-.9):q;
   const breeze=.5+.5*cos(3*q-.32);
   const bank=live?.69*sin(2*q-.6)+.31*sin(5*q):pitch;
   const fold=(lag,side)=>live?
     (.55+.42*breeze)*(.5-.5*cos(beat-lag+.26*side*bank))**1.65:
     motion?.fold?.(lag,side)??(.12+.13*sin(q-lag)+.12*drive);
   const span=(side)=>{
     const a=fold(0,side),b=fold(.84,side);
     const x=111-43*a+side*7*bank,y=-77-21*a-5*side*bank;
     const low=85-27*b+side*4*bank,base=80+8*b+2*side*bank;
     const cut=74-16*b-7*a+side*5*bank,s=11-9*a;
     return [0,-41-10*fold(.07,0),
        21,-41-10*fold(.07,0),x-48+13*a,y-13+3.13*a,x-19,y-6,
        x+4,y-.45,x+8,y+41,x-3,y+60,
        x-12,y+75.55,cut,s-10,cut,s,
        cut,s+9,low,19-4*b,low,41+6*b,
        low,base+1,45-12*b,base+14,23,base-1,
        12,base-8.5,10,60+3*fold(.72,0),0,60+3*fold(.72,0)];
   };
   P=paired(span(1),span(-1));
   dx=9*sin(2*q)+4*sin(3*q+.48);dy=7*cos(3*q)+4.8*sin(beat-.6)-3;
   turn=-6.5*bank-3.4*cos(3*q-.31);
   ex=2.5+3.6*bank;ey=5-3*fold(0,0);ea=-3+3.7*bank;es=.98;
   blink=peak(q/T,.405,.009)+peak(q/T,.902,.007);
   break;
 }
 case 5:{
   const u=live?mod(5*q/T+.009*sin(2*q)-.055):mod(q/T);
   const strength=.86+.14*cos(2*q);
   const beat=lag=>live?strength*(peak(u,.145+lag,.056)+.68*peak(u,.31+lag,.051)
      -.35*peak(u,.068+lag,.045)-.22*peak(u,.229+lag,.05)-.16*peak(u,.397+lag,.058)):motion?.beat?.(lag)??drive;
   const pulse=beat(0),response=beat(.049);
   const cleft=-58-3*pulse+1.6*cos(3*q),end=85+8*response;
   const half=sign=>{
     const hop=beat(.019*sign),x=96+9*hop,y=-84-11*hop;
     const mid=48+5*hop+2*sign*sin(3*q),bottom=-34-6*hop;
     return [0,cleft,
       11,cleft,17,y,mid,y,
       mid+28,y,x,bottom-28,x,bottom,
       x,bottom+37,45+4*response,end-22,13,end-4,
       8,end-1.19,5,end,0,end];
   };
   P=paired(half(1),half(-1));
   turn=-6+2.7*sin(q*2)+2*(pulse-response);
   dx=2*sin(2*q);dy=3.4*sin(q*3)-4*pulse;
   ex=6+3.1*sin(q*2);ey=-8-2.4*response;ea=-2;es=.98+.033*pulse;
   blink=peak(q/T,.552,.008);
   break;
 }
 case 6:{
   // Five rounded petals unfold around the calyx in sequence.
   const f=mod(2*q/T+.126),dir=sin(q+.43);
   const blossom=k=>live?1-hold(f,.305+.034*k,.555+.03*k,.589+.028*k,.816+.033*k):motion?.bloom?.(k)??lim(.91+.09*drive-.04*cos(q+.75*k));
   const angle=-PI/2+.094*sin(3*q),stride=T/5;
   const polar=(a,d)=>[d*cos(a),d*sin(a)];
   // In orbit the flower advances one petal per lap. Sample the accents
   // in world space so the next petal takes over without a visible jump.
   const offset=mode==='orbit'?q/T:0;
   const trough=j=>61+10*(2-blossom(j)-blossom((j+4)%5))+.85*cos(q*5+(j-offset)*stride);
   P=polar(angle-stride*.5,trough(0));
   for(let j=0;j<5;j++){
     const k=blossom(j),a=angle+j*stride,b=a-stride/2,z=a+stride/2,far=trough((j+1)%5);
     const y=83+(22+3*sin(4*q+stride*(j-offset)))*k;
     const start=trough(j);
     const p=(t,r,h)=>[r*cos(t)-h*sin(t),r*sin(t)+h*cos(t)];
     const arc=d=>p(a,mix(78,77,k),d*mix(25.4,37.8,k));
     const root=d=>p(a,mix(75.3,63,k),d*mix(33.7,41.9,k));
     const tip=d=>p(a,mix(80.6,94,k),d*mix(17.18,32.82,k));
     const neck=8.45-1.9*k;
     P.push(...p(b,start,neck),...root(-1),...arc(-1),...tip(-1),
       ...p(a,y,-9-12*k),...polar(a,y),...p(a,y,9+12*k),...tip(1),...arc(1),...root(1),...p(z,far,-neck),...polar(z,far));
   }
   const open=blossom(2+offset);
   const spin=live?11*dir+12*sin(2*q-1.7)+11*(1-open):4*pitch;
   outline=group(contour(P,c,round,r),0,0,spin*(1-round));
   ex=3+5*sin(q*2-.14);ey=-2+3*(1-open);ea=-1-3*dir;es=.956;
   dx=2*dir;dy=3*sin(4*q)-2*open;
   blink=peak(f,.554,.019);
   break;
 }
 case 7:{
   const orbit=motion?.satellite??(live?3*q-.63:q-.63);
   const view=live?sin(2*q-.54):pitch;
   const angle=motion?.inclination??(-17+6.9*view),tilt=angle*PI/180;
   const R=81,rx=119,ry=motion?.depth??(47+6*cos(2*q-.37));
   const z=sin(orbit),x=rx*cos(orbit),y=ry*z;
   const size=12.7+2.4*z;
   const track='M'+pt(-rx,0)+'A'+pt(rx,ry)+' 0 0 ';
   const far=line(track+'1 '+pt(rx,0),12.6,c),near=track+'0 '+pt(rx,0);
   // Cut only what is behind each object, then paint its solid face.
   const satellite=dot(x,y,size+4,'transparent')+dot(x,y,size,c);
   const arc=.68;
   const edge=rx*cos(arc),rise=ry*sin(arc);
   const space='M'+pt(-edge,rise)+'A'+pt(rx,ry)+' 0 0 0 '+pt(edge,rise);
   const rear=z<0&&abs(x)<100;
   const back=group(far+(rear?satellite:''),0,0,angle);
   const front=group(line(space,25,'transparent')+line(near,12.6,c)+(rear?'':satellite),0,0,angle);
   const vanish=1-ease(round,0,.45);
   outline=fade(back,vanish)+sphere(R,c,round,r)+fade(front,vanish);
   ex=live?1+7*cos(orbit+tilt-.24):-2;ey=live?-13+2.5*z:-16;
   ea=-2.7+2.3*view;es=.91;
   dy=4*sin(q*2-.5);dx=1.7*cos(orbit);
   blink=peak(q/T,.503,.007)+peak(q/T,.814,.007);
   break;
 }
 case 8:{
   // The pinch travels with the contents. As the two halves exchange
   // volume the waist opens to let the entire face pass through.
   const u=mod(3*q/T+.074),flow=motion?.flow??(live?ease(u,.031,.749):.913+.057*drive);
   const spin=motion?.flip??(live?ease(u,.778,.986):0);
   const head=flow*2-1,neckY=-27*head;
   const neck=28+23.5*(live||motion?bell(head,0,.612):0);
   const half=sign=>{
     const x=75+10*head*sign,base=94,cheek=base-28,shoulder=x-31;
     return [0,sign*base,shoulder*.79,sign*base,shoulder,sign*base, x-19,sign*(base-4),
       x-4,sign*(base-9),x,sign*(cheek+10),x,sign*cheek,
       x,sign*(cheek-23),neck,neckY+sign*(19+6*head*sign),neck,neckY];
   };
   const top=half(-1),bot=half(1),rail=top.slice();
   for(let j=bot.length-4;j>=0;j-=2)rail.push(bot[j],bot[j+1]);
   P=paired(rail);
   const angle=180*spin,theta=angle*PI/180;
   const h=40.5*head;
   const xoff=2+2.6*cos(T*u)*L;
   ex=-h*sin(theta)+xoff;ey=h*cos(theta);
   if(!live&&!motion){ex=2;ey=41}
   ea=-3+3*sin(T*spin);es=.911;
   outline=moveRound(P,c,round,r,angle);
   dy=-9*sin(PI*spin);turn=2.1*sin(T*u);
   blink=peak(u,.879,.025);
   break;
 }
 case 9:{
   const u=mod(2*q/T+.04),v=live?4*q-.3+.54*sin(3*q):q;
   const breathe=live?peak(u,.365,.088)+.68*peak(u,.748,.064):drive;
   const charge=live?sin(v):pitch;
   const tilt=live? -7+7.2*sin(2*q-.48)+2.5*sin(5*q):3*pitch;
   const spoke=j=>-PI/2+j*PI*.5;
   const polar=(a,d,s=0)=>[d*cos(a)-s*sin(a),d*sin(a)+s*cos(a)];
   const valley=j=>62.8+1.5*cos(v+spoke(j))+2.6*breathe;
   P=polar(spoke(0)-PI/4,valley(0));
   for(let j=0;j<4;j++){
     const a=spoke(j),L=valley(j),R=valley(j+1),side=a-PI*.25;
     const ray=101+7.5*charge*cos(j*PI)+4.9*sin(v-a+.7)+breathe*(9+3*cos(a))+(motion?.reach?.(j)??0);
     const tip=21-3.5*charge*cos(j*PI)-3*breathe;
     P.push(...polar(side,L,24),...polar(a,ray,-tip),...polar(a,ray),
       ...polar(a,ray,tip),...polar(a+PI/4,R,-24),...polar(a+PI/4,R));
   }
   outline=group(contour(P,c,round,r),0,0,tilt*(1-round));
   const twinkle=(x,y,p,sz)=>{
     const w=hold(u,p,p+.055,p+.082,p+.168);
     const progress=ease(u,p,p+.171);
     return star(x*(.86+.2*progress),y-13*progress,w*sz,c,62*progress-17);
   };
   if(live)extra=twinkle(77,-65,.325,16.5)+twinkle(-78,71,.694,14);
   ex=3.3+4.9*cos(2*q-.92);ey=-1+4.5*sin(2*q-.5);ea=-3+2.3*sin(2*q);es=.954;
   dy=4.8*cos(3*q-.26)-3*breathe;blink=peak(q/T,.46,.008)+peak(q/T,.81,.007);
   break;
 }
 case 10:{
   const f=mod(2*q/T+.31),sprint=live?hold(f,.04,.222,.392,.645):drive;
   const a=motion?.tail??(live?8*q-.47+.72*sin(4*q)+.33*sin(6*q):2*q);
   const lash=sin(a+.62),wave=sin(a);
   const spread=live?.55+.45*cos(a):.5+.24*drive;
   const root=44+2.7*wave,tail=86+18*spread-4*sprint;
   const lift=13*lash+4*sin(a*2+.1);
   const pivot=tail-8-6*spread;
   const upper=lift-51-7*spread,lower=lift+52+6*spread;
   const deep=4.6*wave,thick=72+1.4*cos(2*a)-4.1*sprint;
   P=[-25,-thick,
    12,-thick,root-12,-29+deep,root,-29+deep,
    root+10,-29+deep,tail-15,upper,tail,upper,
    tail+23,upper, pivot,lift-19,pivot,lift,
    pivot,lift+19,tail+23,lower,tail,lower,
    tail-15,lower,root+10,29+deep,root,29+deep,
    root-12,29+deep,12,thick,-25,thick,
    -70,thick,-106,39,-106,0,
    -106,-39,-70,-thick,-25,-thick];
   if(live)for(const [start,x,y,size] of [[.573,-103,-22,11.8],[.669,-101,-18,8.3]]){
      const z=lim((f-start)/.286),p=1-(1-z)**1.66;
      const radius=size*hold(z,0,.18,.73,1);
      extra+=dot(x-8-5*sin(PI*2.1*z)+17*p,y-83*p,radius,c);
   }
   dx=6*sin(2*q-.1)-9*sprint;dy=7.7*sin(4*q-.68)+1.7*cos(a);
   turn=4.8*cos(4*q-.57)+1.85*wave-1;
   ex=-36-4.2*sprint;ey=-2.4+1.4*wave;ea=-3;es=.958;
   blink=peak(f,.445,.014);
   break;
 }
 case 11:{
   const f=mod(2*q/T+.129),listen=live?hold(f,.096,.237,.38,.592):drive;
   const look=live?hold(f,.63,.758,.82,.993):pitch;
   const ear=sign=>{
     const k=sign===1?.08:0;
     const twitch=live?peak(f,.14+k,.048)-.44*peak(f,.207+k,.041)+.82*peak(f,.672+.065-k,.046):motion?.ear?.(sign)??pitch*sign*.55;
     const rise=12*twitch+3.3*listen;
     const top=-90-rise,edge=99-4.4*twitch-3.2*listen;
     const mid=66-8*twitch-3*listen,base=-61-2*look;
     return [0,-65-2*look,
       14,-65-2*look,21,base,29,base,
       37,base,mid-24,top,mid,top,
       mid+20,top,edge,-80-rise*.6,edge,-58-2*twitch,
       edge,-41,83,-37,83,-28,
       83,-18,94,-4,94,22,
       94,70,58,90,0,90];
   };
   P=paired(ear(1),ear(-1));
   turn=-4+13.6*listen-6*look+1.7*sin(4*q);
   dx=4*listen-3*look;dy=2.5*sin(4*q-.98)-3*listen;
   ex=3.8+8*listen-14*look;ey=10-6*listen-3.4*look;ea=-2.3+look*3;
   es=1.03;blink=peak(f,.516,.016)+.95*peak(f,.85,.014);
   break;
 }
 case 12:{
   const u=mod(4*q/T+.152);
   const hop=lag=>live?peak(u,.282+.061*lag,.088)-.445*peak(u,.418+.064*lag,.076)+.29*peak(u,.572+.055*lag,.08):motion?.grape?.(lag)??.43*drive;
   const rock=live?5*sin(3*q-.41)+2.2*sin(5*q):4*pitch;
   const a=hop(0),b=hop(1),d=hop(2);
   const rim=sign=>{
     const side=hop(.65*sign);
     const s=91+2.7*side,h=-64-8*a-3*side;
     const g=74+3.7*b,m=32-9*b-2*side;
     return [0,-50-8*a,
       10,-50-8*a,18,h,44,h,
       72,h,s,h+19,s,-23-8*side,
       s,1-8*side,g-12,m-28,g-12,m-20,
       g-12,m-14,g,m-11,g,m,
       g,m+22,53,64-6*d,41,64-6*d,
       34,64-6*d,35,70-9*d,32,76-9*d,
       26,88-9*d,15,97-12*d,0,97-12*d];
   };
   P=paired(rim(1),rim(-1));
   const leaf=blob('M0 0C-4 -10 0 -30 19 -40C32 -47 56 -47 58 -41C61 -33 51 -12 37 -5C22 3 4 8 0 0',c);
   extra=group(leaf,-11,-77-8*a,1+4*cos(3*q)+8*hop(-.79),.78);
   dy=2.4*sin(3*q)-3.6*a;turn=rock;
   ex=2-2.1*sin(3*q);ey=-10-4*a-4*b;ea=-1.7;es=.947;
   blink=peak(q/T,.215,.008)+peak(q/T,.816,.007);
   break;
 }
 case 13:{
   const u=mod(2*q/T+.303);
   const sprout=lag=>live?hold(u,.072+lag,.293+lag,.628+lag,.945+lag):motion?.sprout?.(lag)??.82+.12*drive;
   const up=sprout(0),bright=sprout(.047);
   const shake=live?peak(u,.294,.061)-.62*peak(u,.367,.048)+.27*peak(u,.435,.054):.3*pitch;
   const bend=live?sin(q*3-.18)+.32*sin(5*q):pitch;
   const rX=91+4.2*(1-up)-3*shake,top=-43+10*(1-up)-4.6*shake;
   const base=86,side=30+3*cos(4*q);
   P=[0,top,
      58,top,rX,side-43,rX,side,
      rX,70,51,base,0,base,
      -49,base,-rX,71,-rX,side,
      -rX,side-40,-59,top,0,top];
   const leaf=blob('M0 0C-5 -18 -1 -40 19 -51C33 -59 52 -61 58 -56C64 -51 61 -31 51 -18C38 -1 18 4 0 0',c);
   const shoot=(sign,open)=>{
     const size=(sign===1?1.07:.85)*(.49+.51*open);
     const slant=sign*(-32+37*open+7*shake)+7*bend+(sign<0?-14:1);
     const x=sign*1.5+1.8*bend;
     return group(leaf,x,top+4,slant,sign*size,size);
   };
   extra=dot(bend,top+2,7,c)+shoot(-1,up)+shoot(1,bright);
   ex=5+4.7*bend;ey=24+3*(1-up)-3.9*shake;es=.953;ea=-1.8+2*bend;
   turn=-2+2*sin(2*q);dy=1+3.3*(1-up)-1.6*shake;
   blink=peak(u,.1,.018);
   break;
 }
 case 14:{
   const u=mod(3*q/T+.03);
   const windup=live?hold(u,.148,.307,.324,.379):0;
   const snap=live?peak(u,.392,.047)-.39*peak(u,.47,.046)+.19*peak(u,.544,.045):drive;
   const load=motion?.charge??(live?windup-.69*snap:-.31*drive);
   const tip=104-23*load,corner=41-11*load,side=94+2*load;
   const slant=live?2.2*sin(3*q-.36):3*pitch;
   const half=(sign)=>{
     const t=tip+sign*slant,x=corner+sign*2.1*sin(3*q);
     return [x,-t, x+25,-t,29,-61+12*load,38,-47+9*load,
       44,-37.67+7*load,side,-54,side,-29,
       side,1, -corner+29+sign*2.1*sin(3*q),tip-sign*slant,-corner+sign*2.1*sin(3*q),tip-sign*slant];
   };
   const right=half(1);
   P=right.concat(half(-1).slice(2).map(x=>-x));
   if(motion?.check){
     // Six matching arcs let the two lightning tips become the ends of
     // a soft checkmark without detaching the face from the bend.
     const tick=[102,-93,
       133,-79,102,-30,74,10,
       60,30,40,61,19,78,
       4,90,-18,100,-37,88,
       -63,72,-124,-4,-104,-31,
       -82,-61,-54,-40,-29,-19,
       -10,-3,60,-112,102,-93];
     P=P.map((x,j)=>mix(x,tick[j],motion.check));
   }
   const k=live?hold(u,.31,.379,.422,.534):0;
   if(k>.005){
     const dist=6+21*ease(u,.31,.534);
     for(const sign of [-1,1]){
       const x=sign*(69+.8*dist),y=sign*(49+1.2*dist);
       extra+=line('M'+pt(x-7*k,y+10*k)+'l'+pt(14*k,-20*k),8*k,c);
     }
   }
   dx=8.3*snap-5.3*windup+2*sin(3*q);dy=9*windup-12*snap+2.8*cos(3*q);
   turn=3.5*sin(3*q+.23)-5.3*windup+4*snap;
   ex=1.7+2*snap;ey=0;ea=-2+1.5*sin(q*3);es=.9;blink=.89*peak(u,.29,.032);
   break;
 }
 case 15:{
   const u=mod(2*q/T+.024);
   const loose=motion?.loose??(live?hold(u,.103,.389,.5,.877):.47+.32*drive);
   const tug=motion?.tug??(live?peak(u,.407,.082)-.42*peak(u,.508,.046):pitch);
   const phase=live?-1.08+.245*sin(2*q-.4)+.12*cos(3*q):-.74+.21*pitch;
   const start=phase+.14*loose;
   const span=7.36-2.76*loose-.15*tug;
   const point=v=>{
     const rad=49+37*ease(v,.002,.516)+8.2*v*v+(12.5*loose+5.6*tug)*ease(v,.727,1);
     const a=start+span*v;
     return [rad*cos(a),rad*sin(a)];
   };
   const tangent=t=>{const lo=point(t-.0001);return point(t+.0001).map((a,j)=>(a-lo[j])/.0002)};
   let coil='M'+pt(...point(0));
   for(let j=0;j<20;j++){
     const a=j/20,b=(j+1)/20,A=point(a),B=point(b),ta=tangent(a),tb=tangent(b);
     coil+='C'+pt(A[0]+ta[0]/60,A[1]+ta[1]/60)+' '+pt(B[0]-tb[0]/60,B[1]-tb[1]/60)+' '+pt(...B);
   }
   const k=1-ease(round,.02,.64);
   const strand=group(line(coil,28.5,c),0,0,0,.48+.52*k);
   outline=sphere(63.5,c,round,r)+fade(strand,k);
   const [x,y]=point(1);
   if(motion?.thread)outline+=motion.thread(x,y,start+span);
   ex=2+x*.073;ey=y*.055;es=.909;ea=-2+4*sin(q*2+.28);
   dy=2.8*sin(4*q)-4;dx=3.6*loose;turn=3*sin(3*q);
   blink=peak(u,.87,.018);
   break;
 }
 case 16:{
   const u=mod(4*q/T+.071);
   const tap=lag=>live?.54*peak(u,.18+lag,.069)+peak(u,.455+lag,.096):drive;
   const squash=lag=>live?.68*peak(u,.087+lag,.036)+.53*peak(u,.286+lag,.046)+.88*peak(u,.596+lag,.045):.24*drive;
   const jump=tap(0),press=squash(0);
   const follow=live?tap(.086)-tap(-.026)-.44*squash(.06):motion?.flag??pitch;
   const stem=20+5*follow,high=-97+9*press+3*follow;
   const end=94-4.6*follow,fy=-60-22*follow+5.8*sin(4*q);
   const rx=47+3.8*press-1.7*jump;
   const top=-33+6*press-2*jump;
   P=[stem,high,
      stem+23,high,end-34,fy-2,end,fy,
      end+16,fy+.94,end+2,-5-8*follow,54,-27-8*follow,
      42,-32.5-8*follow,rx,3,rx,26,
      rx,69,10,94,-34,94,
      -73,94,-99,72,-99,40,
      -99,0,-67,top,-18,top,
      0,top,stem-18,top-4,stem-18,top-15,
      stem-18,-71,stem-22,high,stem,high];
   dx=3.5*sin(4*q+.26)+6*jump;dy=5+6*press-26*jump;
   sx=1+.075*press-.027*jump;sy=1-.088*press+.028*jump;
   turn=-5+5*sin(4*q)-5*jump+1.8*press;
   ex=-24+3*follow;ey=34+1.7*press;es=.926;ea=-2+3*follow;
   blink=peak(q/T,.381,.0073)+peak(q/T,.88,.0067);
   break;
 }
 }
 if(i===12||i===13){outline=contour(P,c,round,r,angles)+fade(group(extra,0,0,0,1-round),1-ease(round,0,.54));extra=""}
 return {body:outline||contour(P,c,round,r,angles),extra:fade(extra,1-round),ex,ey,ea,es,
    dx:dx*L,dy:dy*L,turn:turn*L,sx:mix(1,sx,L),sy:mix(1,sy,L),blink:blink*L,fullness};
}
function idle(i,c,t){
 const f=make(i,c,T*mod(t/12),true);
 if(i===1)return group(group(f.body+f.extra,0,0,0,f.sx,f.sy)+group(idleEyes(i),f.ex,f.ey*f.sy,f.ea),f.dx,f.dy,f.turn);
 return group(f.body+f.extra+group(idleEyes(i,f.blink,0,f.fullness),f.ex,f.ey,f.ea,f.es),f.dx,f.dy,f.turn,f.sx,f.sy);
}
function think(i,c,t){
 if(t<.54)return idle(i,c,t);
 const v=max(0,t-.78),attach=1-(1-lim(v/.42))**4;
 const size=j=>{const w=mod((v-.5*j)/1.5);return w<.5? .5-.5*cos(2*w*T):0};
 const r=j=>16.5+4.125*size(j),apart=1-.67*(1-lim(v/.33))**3;
 const side=(j,x)=>fade(dot(x*apart,0,r(j),c),attach*(.55+.45*size(j)));
 const flanks=side(0,-55.7)+side(2,53.2);
 if(t>=1.2)return flanks+dot(0,0,r(1),c);
 const f=make(i,c,T*min(t,.82)/12,true,0,0,attach,r(1)),k=1-attach;
 const body=group(f.body+fade(f.extra,1-ease(t,.55,.82))+fade(group(idleEyes(i,ease(t,.659,.798),0,f.fullness),f.ex*k,f.ey*k,f.ea,f.es*k),1-ease(t,.766,.861)),
          f.dx*k,f.dy*k+3*peak(t,.722,.062)*k,f.turn*k,mix(1,f.sx,k),mix(1,f.sy,k));
 return flanks+body;
}
function flicker(i,c,x,y,r,rot){
 if(r<.14)return '';
 if(i===2||i===7||i===9)return star(x,y,r,c,rot);
 if(i===10||i===12||i===15)return dot(x,y,.9*r,c);
 if(i>=4)return group(make(i,c,0,false,0,0,0,16.5,'comet').body,x,y,rot,r/95);
 if(i===1)return dot(x,y,.85*r,c);
 if(i===3)return group(blob('M0 -22C0 -25 14 -7 14 3C14 12 7 18 -1 18C-12 18 -16 9 -15 2C-13 -7 -5 -15 0 -22',c),x,y,rot,r/20);
 return group(make(0,c,0,false).body,x,y,rot,r/99);
}
const signature=require('./signature.cjs')({
  make,clocks,group,fade,line,dot,star,blob,pt,face,idleEyes,ease,hold,peak,lim,mod
});
function wink(i,c,t){
 const d=clocks.wink;
 if(t>=d)return idle(i,c,t-d);
 const u=t/d,active=hold(u,0,.12,.81,1);
 const f=make(i,c,(i>=3||i===0)?T*mod((t-d)/12):0,true);
 const nod=active*(peak(u,.386,.154)-.32*peak(u,.67,.107)),z=hold(u,.154,.305,.488,.676);
 const mask=idleEyes(i,0,z,f.fullness);
 return group(f.body+f.extra+group(mask,f.ex,f.ey,f.ea,f.es),f.dx+2*nod,f.dy+6*nod,f.turn+11*nod,f.sx+.038*nod,f.sy-.054*nod);
}
function work(i,c,id,t){
 const u=mod(t/clocks[id]),a=T*u;
 let x=0,y=1,r=0,sx=1,sy=1,pitch=0,power=0,round=0,rad=45;
 let eyeX=0,eyeY=0,angle=-8,w=21,h=40,gap=24,skew=0,look='',back='',front='';
 let extra=1;
 switch(id){
 case 'play':{
   const voice=z=>peak(z,.11,.061)+.47*peak(z,.245,.056)+.84*peak(z,.47,.079)+.35*peak(z,.58,.055)+.9*peak(z,.79,.085);
   power=voice(u);pitch=.81*voice(u-.072)-.27;
   x=-4;y=-4*power;r=-3+2*sin(a);sx=1-.041*power;sy=1+.051*power;
   h=34+10*power;eyeX=5;
   for(let z=0;z<2;z++){
     const f=mod(3*u-.222*z),k=sin(PI*f),p=104+29*f,b=11+21*f;
     front+=fade(line('M'+pt(p,-b)+'q'+pt(19+6*f,b)+' '+pt(0,2*b),7,c),k);
   }
   break;
 }
 case 'wide':{
   const open=hold(u,.026,.22,.8,.967),scan=hold(u,.249,.526,.68,.89);
   pitch=(2*scan-1)*open;power=.51*open;
   x=4*pitch;y=-3.5*open;r=6.8*pitch;
   sx=1+.025*open;sy=1+.028*open;
   eyeX=12*pitch;eyeY=-3*open;angle=-8+8*open;
   w+=9*open;h=(40+21*open)*(1-.65*peak(u,.918,.03));gap+=3.2*open;
   break;
 }
 case 'egg':{
   const reveal=hold(u,.074,.456,.707,.987);
   power=peak(u,.466,.089);pitch=.41*sin(a);
   round=1-reveal;rad=42+2*cos(a);
   y=7-10*reveal-4*power;r=5*sin(a);
   sx=1+.042*power;sy=1-.028*power;extra=ease(reveal,.53,.95);
   angle=-9*reveal;w=12+9*reveal;h=7+34*reveal;gap=13+11*reveal;
   const e=hold(u,.08,.2,.259,.43),radius=lim(1-reveal);
   for(const sign of [-1,1]){
     const z=mod(u*.92+(sign<0? .5:0)),ax=86*radius*cos(T*z),ay=73*radius*sin(T*z);
     back+=flicker(i,c,ax,ay,e*13,z*84);
   }
   break;
 }
 case 'hexagon':{
   const step=mod(u*2),s=hold(step,.008,.696,.765,.985),row=hold(u,.4,.521,.9,.991),blink=peak(step,.863,.064);
   power=.35*blink;pitch=(s-.5)*.65;
   r=3.4*(s-.5);y=-10;eyeX=(s-.5)*41;eyeY=-9+15*row;angle=-2;
   w=20;h=33-19*blink;gap=22;
   const edge=-49+97*s;
   front+=fade(line('M-51 105H51',7,c),.22)+line('M-51 105H'+n(edge),7,c)+dot(edge,105,6,c);
   break;
 }
 case 'comet':{
   const load=peak(u,.198,.089),send=peak(u,.336,.081),follow=hold(u,.196,.426,.682,.9),fly=ease(u,.232,.86);
   extra=1-follow;pitch=load-send;power=.23*load;
   x=-4*load+3*send-12*follow;y=4*load-3*send+7*follow;
   r=5*load-8*send-5*follow;sx=1+.04*load-.092*follow;sy=1-.054*load-.069*follow;
   eyeX=16*follow;eyeY=-10*follow;angle=-9-4*follow;
   const dx=50+68*fly,dy=-63-31*fly-21*sin(PI*fly),k=hold(u,.24,.46,.69,.916);
   back+=fade(line('M'+pt(dx-13,dy+15)+'q-28 12 -39 45',4.75,c),hold(u,.423,.541,.681,.8));
   front+=flicker(i,white,dx,dy,32*k,fly*34)+flicker(i,c,dx,dy,26*k,fly*34);
   break;
 }
 case 'swirl':{
   power=peak(u,.674,.153);pitch=.74*sin(a);
   r=7.8*sin(a);y=5*power;sx=1-.166*power;sy=1-.1*power;
   angle=-5;h=38-14*power;gap=24-6*power;eyeY=9*power;
   for(const sign of [-1,1]){
     const points=[];
     let px=0,py=0;
     for(let j=0;j<=20;j++){
       const v=lim((u-.0125*j)/.667),b=-.883+2.035*v,rad=139-82*ease(v,.21,.96);
       const ax=sign*rad*cos(b),ay=sign*.82*rad*sin(b);
       if(!j){px=ax;py=ay}
       points.push(pt(ax,ay));
     }
     back+=fade(line('M'+points.join('L'),6,c)+dot(px,py,7.6,c),hold(u,.04,.18,.64,.906));
   }
   break;
 }
 case 'notify':{
   const k=peak(u,.195,.079)+.47*peak(u,.418,.061);
   pitch=.51*k;power=.19*k;extra=0;
   r=2-4*k;y=2-4*k;eyeX=11+4*k;eyeY=-7-4*k;
   angle=-13;h=40+5*k;
   const bx=[83,64,57,77,91,81,76,75,74,68,82,94,75,77,77,80,85][i],by=[-64,-58,-49,-60,-72,-69,-65,-67,-74,-65,-60,-75,-51,-42,-52,-69,-67][i]-11*k,rad=19+3.5*k;
   front+=dot(bx,by,rad+5,white)+dot(bx,by,rad,c);
   break;
 }
 case 'sleep':{
   const breath=.5-.5*cos(a);
   power=-.49*breath;pitch=-.56+.2*sin(a);
   r=4.5+1.6*sin(a-.82);y=8+6.6*breath;sx=1.02+.036*breath;sy=.942-.058*breath;
   eyeY=9;angle=1;look=curved(24,14,10);
   break;
 }
 case 'exclaim':{
   const stop=peak(u,.228,.047)-.37*peak(u,.31,.059),brake=hold(u,.145,.233,.776,.985);
   power=.2*stop;pitch=-.79*stop;
   x=5*brake+13*stop-11*peak(u,.105,.046);y=2*stop;r=5.1*stop;
   sx=1-.12*stop;sy=1+.072*stop;
   h=40+12*brake;w=20;gap=23-4*brake;eyeX=-3*brake;angle=-9+9*brake;
   const k=hold(u,.09,.143,.255,.398);
   back+=fade(line('M-139 2h30',7,c)+line('M-134 22h22',6,c),k);
   break;
 }
 }
 const f=make(i,c,a,false,power,pitch,round,rad,id);
 const g=i>=9?[.55,.56,.96,.66,.71,.46,.52,.59][i-9]:i===2? .64:i===3? .48:i===7?.49:i===8?.58:i===4?.68:1,scale=f.es*(1-(id==='wide'&&(i===2||i===3||i===7||i===8||i===14||i===15||i===16)? .082:0)),v=1-round;
 const eye=look||face(0,0,0,w,h,gap,skew);
 const bite=i===2?lim((f.ey-2)/28)*v:0;
 const pose=group(eye,f.ex*v+eyeX*g,f.ey*v+eyeY*g+(i===3&&id==='wide'?3:0)+bite*max(0,eyeX-eyeY)*.20,angle+9*bite,scale*(1-.046*bite));
 return back+group(f.body+fade(f.extra,extra)+pose,x,y,r,sx,sy)+front;
}
function render(id,mode,t,mono=false){
 const i=cast.findIndex(f=>f[0]===id),c=mono?'#7566D9':cast[i][4];
 if(mode==='idle')return idle(i,c,t);
 if(mode==='thinking')return think(i,c,t);
 if(mode==='wink')return wink(i,c,t);
 if(mode==='alert'||mode==='burst'||mode==='orbit')return signature(id,i,c,mode,t);
 return work(i,c,mode,t);
}
return {cast,modes,render};
})();

const Legacy=(()=>{
 const cloud=(()=>{

const thinkingSince=.8;
const thinkingOriginal=(()=>{
  const idle=PsycheFlat.create('cloud','curious','idle');
  const think=PsycheFlat.create('cloud','curious','idle');
  think(thinkingSince,'cloud','curious','thinking');
  return seconds=>{
    const sample=seconds<thinkingSince?idle(seconds,'cloud','curious','idle'):think(seconds,'cloud','curious','thinking');
    const frame=JSON.parse(sample);
    const outline='<path d="M'+frame.body.slice(0,2).join(' ')+'C'+frame.body.slice(2).join(' ')+'Z" opacity="'+frame.bodyAlpha+'"/>';
    const dots=frame.dots.map(({x,y,r,opacity})=>'<circle cx="'+x+'" cy="'+y+'" r="'+r+'" opacity="'+opacity+'"/>').join('');
    const face=frame.eyes.map(({coefficients:c,w,h,alpha})=>'<rect transform="matrix('+c.join(' ')+')" x="'+(-w/2)+'" y="'+(-h/2)+'" rx="'+Math.min(w,h)/2+'" width="'+w+'" height="'+h+'" opacity="'+alpha+'" fill="white"/>').join('');
    return '<g fill="#7566D9">'+(frame.dotsBehind?dots+outline:outline+dots)+face+'</g>';
  };
})();

const f = JSON.parse(PsycheFlat.create('cloud','curious','idle')(-1,'cloud','curious','idle'));
const eyes='<g transform="translate(0 0)" fill="#FFFFFF">'+f.eyes.map(({w,h,alpha,coefficients:c})=>'<rect transform="matrix('+c.join(' ')+')" x="'+(-w/2)+'" y="'+(-h/2)+'" rx="'+(Math.min(w,h)/2)+'" width="'+w+'" height="'+h+'" opacity="'+alpha+'"/>').join('')+'</g>';
const {cos,sin,PI,exp,sqrt,pow}=Math, tau=2*PI;
const num=x=>Math.round(x*1000)/1000;
const smooth=x=>x<0?0:x>1?1:x*x*(3-2*x);
// One closed outline. Only the lower 24 of the original 64 segments are resampled.
const period=14.4;
const events=[
 // crest time, direction, duration, launch, finish, width radius, height radius, lowest y, crest phase
 [ 0.00,-1, 2.86,  72, 10, 34, 38, 91, .42],
 [ 1.34, 1, 2.30,  68,  3, 23, 27, 91, .55],
 [ 1.72, 1, 1.89,  72, 18, 20, 22, 82, .42],
 [ 3.07,-1, 2.84,  73,  6, 34, 38, 91, .43],
 [ 3.34, 1, 2.42,  66, 16, 26, 24, 87, .45],
 [ 4.96, 1, 3.21,  69,  8, 36, 29, 90, .46],
 [ 6.03,-1, 2.1,  70,  1, 23, 23, 90, .55],
 [ 6.49,-1, 2.34,  73, 12, 26, 30, 85, .40],
 [ 7.82, 1, 2.69,  72, 10, 31, 35, 90, .37],
 [ 8.78,-1, 2.16,  70, 15, 30, 25, 86, .46],
 [ 9.66, 1, 2.40,  74, 25, 24, 27, 82, .44],
 [10.08,-1, 3.34,  70,  6, 37, 34, 91, .44],
 [11.89, 1, 2.42,  72,  6, 27, 34, 91, .51],
 [12.75, 1, 2.27,  74, 14, 25, 24, 83, .39],
 [13.07,-1, 2.02,  66, 20, 21, 24, 82, .46]
];
const lerp=(a,b,t)=>a+(b-a)*t;
const bump=(x,w)=>exp(-(x*x)/(w*w));
const mixRidge=(a,b,k)=>Math.max(a,b)+Math.max(k-Math.abs(a-b),0)**2/(4*k);
const rest=[];
for(let seg=4;seg<28;seg++){
 const i=seg*6;
 for(let j=0;j<9;j++){
  const a=j/9,b=1-a;
  rest.push([0,1].map(m=>b*b*b*f.body[i+m]+3*b*b*a*f.body[i+2+m]+3*b*a*a*f.body[i+4+m]+a*a*a*f.body[i+6+m]));
 }
}
rest.push(f.body.slice(28*6,28*6+2));
function sample(time) {
 const phase=time*tau/period;
 let dx=2.3*sin(phase*3)+.8*cos(phase*5), dy=1.1*sin(4*phase+.2);
 const puffs=[];
 for (const [on,side,duration,start,end,rx,ry,low,peak] of events){
  const u=((time-on+peak*duration+period)%period)/duration;
  if(u>=1)continue;
  const z=u<peak ? .5*u/peak : .5+.5*(u-peak)/(1-peak);
  // Move the crest along the underside rather than stretching it downward.
  const volume=1-(1-sin(z*PI))**1.34;
  const travel=lerp(u,smooth(u),.52);
  const breadth=rx+(rx<25?4:0);
  const width=lerp(17,breadth,volume);
  const height=width*Math.min(1,Math.max(.90,ry/rx));
  const pos=-mixRidge(-lerp(start,end,travel),width-93,7);
  const contour=94.1-.0037*pos*pos+(low-86)*.39;
  const h=lerp(41+18*travel,contour,volume);
  const power=(rx/34)**.71;
  const reach=bump(z-.52,.19),recover=bump(z-.78,.144);
  const fader=smooth(u/.1)*smooth((1-u)/.14);
  dx+=side*(7.4*reach-5.5*recover)*power*fader;
  dy+=(-6.8*reach+2.9*recover)*power*fader;
  puffs.push({x:side*pos,y:h-height,width,height});
 }
 dx=12*Math.tanh(dx/12);
 dy=9*Math.tanh(dy/9);
 return {dx,dy,puffs};
}
function cloud(time,raw=false) {
 const {dx,dy,puffs}=sample(time);
 const lower=rest.map(([x0,y0],j)=>{
   const ax=Math.abs(x0);
   const x=x0+dx*(1-smooth((ax-12)/70));
   const y=y0+dy*(1-smooth((ax-17)/64));
   const r=Math.hypot(x,y), ux=x/r,uy=y/r;
   let radius=r;
   // Intersect from inside the cloud to preserve a true round arc even on the sloping sides.
   for(const p of puffs) {
     const nx=ux/p.width,ny=uy/p.height,cx=p.x/p.width,cy=p.y/p.height;
     const a=nx*nx+ny*ny,b=nx*cx+ny*cy,d=b*b-a*(cx*cx+cy*cy-1);
     if(d<=0||b<=0)continue;
     const edge=(b+sqrt(d))/a;
     radius=mixRidge(radius,edge,5.8);
   }
   const blend=smooth(j/21)*smooth((rest.length-1-j)/21);
   const offset=(radius-r)*blend;
   return [x+offset*ux,y+offset*uy];
 });
 const bottom=lower.map(([x,y],j)=>{
   if(j<8||j>lower.length-9) return [x,y];
   let sx=0,sy=0;
   for(let k=-8;k<=8;k++){
    const w=9-Math.abs(k);sx+=w*lower[j+k][0];sy+=w*lower[j+k][1];
   }
   const smoothEdge=smooth((j-8)/6)*smooth((lower.length-j-9)/6);
   return [lerp(x,sx/81,smoothEdge),lerp(y,sy/81,smoothEdge)];
 });
 const b=f.body,dpts=b.slice(2,26);
 for(let j=0;j<bottom.length-1;j+=2){
   const a=bottom[j],b=bottom[j+2],p=bottom[Math.max(0,j-2)],n=bottom[Math.min(bottom.length-1,j+4)];
   const c=j===0?1/3:1/6, e=j+4>=bottom.length?1/3:1/6;
   dpts.push(a[0]+(b[0]-p[0])*c,a[1]+(b[1]-p[1])*c,b[0]-(n[0]-a[0])*e,b[1]-(n[1]-a[1])*e,...b)
 }
 dpts.push(...b.slice(28*6+2)); if(raw) return [b[0],b[1],...dpts];
 return '<path fill="#7566D9" d="M'+b.slice(0,2).join(' ')+'C'+dpts.map(num).join(' ')+'Z"/>'+eyes;
}

// The approved 14.4 s idle loop is unchanged. The other poses draw the same cloud with independent eyes.
const CloudStudio=(()=>{
 const ink='#7566D9',white='#FFFFFF',point=(x,y)=>num(x)+' '+num(y);
 const mix=lerp, clamp=v=>Math.min(1,Math.max(0,v));
 const slide=(t,a,b)=>smooth((t-a)/(b-a));
 const hold=(t,a,b,c,d)=>slide(t,a,b)*(1-slide(t,c,d));
 const bell=(x,a,w)=>exp(-((x-a)**2)/(w*w));
 const beat=(u,c,w)=>bell(u,c,w)+bell(u,c-1,w)+bell(u,c+1,w);
 const fold=v=>v-Math.floor(v),TAU=2*PI;
 const group=(props,body)=>'<g '+props+'>'+body+'</g>';
 const transform=(tr,body)=>group('transform="'+tr+'"',body);
 const at=(x,y,r=0,sx=1,sy=sx)=>'translate('+point(x,y)+') rotate('+num(r)+') scale('+point(sx,sy)+')';
 const geom=(d,col=ink)=>'<path d="'+d+'" fill="'+col+'"/>';
 const line=(d,w,col=ink)=>'<path d="'+d+'" fill="none" stroke="'+col+'" stroke-width="'+num(w)+'" stroke-linecap="round" stroke-linejoin="round"/>';
 const dot=(x,y,r,c=ink)=> r<.05?'':'<circle cx="'+num(x)+'" cy="'+num(y)+'" r="'+num(r)+'" fill="'+c+'"/>';
 const puff=(side,r)=>dot(0,0,r)+dot(-side*r*.96,-r*.4,r*.75)+dot(side*r*.94,-r*.25,r*.74);
 const cap=(x,y,w,h,a=0,col=white)=>'<rect transform="'+at(x,y,a)+'" x="'+num(-w*.5)+'" y="'+num(-h*.5)+'" height="'+num(h)+'" width="'+num(w)+'" rx="'+num(Math.min(w,h)*.5)+'" fill="'+col+'"/>';
 const fade=(alpha,html)=>alpha<.003?'':group('opacity="'+num(clamp(alpha))+'"',html);
 const face=(x,y,angle,w,h,gap=26,skew=0)=>transform(at(x,y,angle),cap(-gap,0,w,h,-skew)+cap(gap,0,w,h,skew));
 const eyelids=(x,y,angle,gap=24,bend=13,w=10)=>transform(at(x,y,angle),[-gap,gap].map(x=>line('M'+point(x-14,0)+'q14 '+num(bend)+' 28 0',w,white)).join(''));
 const roundedLoop=(P,col=ink)=>{
   const L=P.length;
   let d='M'+point(...P[0])+'C';
   for(let i=0;i<L;i++){
     const prev=P[(i+L-1)%L],a=P[i],b=P[(i+1)%L],next=P[(i+2)%L];
     d+=point(a[0]+(b[0]-prev[0])/6,a[1]+(b[1]-prev[1])/6)+' '+point(b[0]-(next[0]-a[0])/6,b[1]-(next[1]-a[1])/6)+' '+point(...b)+' ';
   }
   return geom(d+'Z',col);
 };
 const poses=[
  ['idle','待机','空闲时，只有云底的几团云交替翻涌。',14.4],
  ['thinking','思考','云朵收成三个圆点，随后三个点依次起伏。',4.2],
  ['play','回复与朗读','输出文字或朗读时，云团随话音轻轻起伏。',2],
  ['wide','看图与听音','睁大眼睛，目光从一侧移到另一侧。',1.8],
  ['wink','朗读结束','侧过脸，单眼眨一下。',1.6],
  ['egg','加载会话','一小团云舒展开来，露出眼睛。',1.8],
  ['hexagon','读写文件','视线沿着文字移动，读完一行再换行。',1.6],
  ['orbit','调用工具','两侧的小云团交替向云底卷入。',3.4],
  ['comet','委派任务','一小团云从身旁分出，带着任务飞走。',2.4],
  ['swirl','整理记忆','压缩上下文或调用记忆时，云气从两边向内收拢。',1.3],
  ['notify','等你回复','需要回答或批准时，抬眼看向提示点。',2.2],
  ['sleep','定时等待','闭上眼睛，随着呼吸缓缓起伏。',2.4],
  ['alert','运行出错','云团低头，落下三颗小雨滴。',2.4],
  ['exclaim','任务中断','动作突然刹住，双眼短暂停成平行竖线。',2],
  ['burst','回复完成','云团上跃，两侧涌出小云团。',2.6]
 ];
 const byId=Object.fromEntries(poses.map(s=>[s[0],s]));
 let last=-1,base='';
 function body(t){
   const key=Math.round(fold(t/period)*720)%720;
   if(last!==key){last=key;base=cloud(key/50).slice(0,-eyes.length)}
   return base;
 }

 function render(id,t,clock=t){
   const u=fold(t/byId[id][3]),a=TAU*u;
   if(id==='thinking')return thinkingOriginal(t);
   if(id==='idle')return body(clock)+eyes;
   // A short work loop must not cut from a partial 14.4 s idle curl
   // straight back to its start. Ease the cloud base back into phase.
   const curl=id==='wink'?clock:byId[id][3]*(1-cos(a))/PI;
   let shape=body(curl),gaze=eyes,front='',back='';
   let tx=0,ty=0,tilt=0,sx=1,sy=1;
   const pose=(x,y,angle=0,scale=1)=>transform(at(x,y,angle,scale),eyes);
   switch(id){
    case 'play':{
      const wave=beat(u,.135,.07)+.47*beat(u,.307,.043)+.78*beat(u,.445,.064)+.9*beat(u,.684,.077)+.42*beat(u,.795,.049);
      sy=1+.068*wave-.016;sx=1.012-.043*wave;
      ty=-3.7*wave;tilt=2.4*sin(a)-3;
      gaze=face(17,-1-2*wave,-12,21,36+11*wave,24.5);
      for(let k=0;k<2;k++){
        const phase=fold(2*u-k*.178),strength=sin(PI*phase)**1.25;
        const x=100+phase*34,h=11+phase*22;
        front+=fade(strength,line('M'+point(x,-5-h)+'q'+point(11+phase*10,h)+' '+point(0,2*h),7));
      }
      break;
    }
    case 'wide':{
      const open=hold(u,.04,.235,.76,.948);
      const scan=slide(u,.28,.57)-slide(u,.67,.86);
      const s=1+.043*open;
      tx=(scan*2-1)*4*open;ty=-4*open;sx=s;sy=s;
      tilt=(-5+11*scan)*open;
      gaze=face(17-32*open+34*scan,3-8*open,-12+10*open,22+9*open,41+24*open,24+5*open);
      break;
    }
    case 'wink':{
      const wink=hold(u,.19,.325,.525,.69);
      const nod=beat(u,.39,.15)-.32*beat(u,.638,.095);
      tilt=11*nod;ty=5*nod;sy=1-.043*nod;sx=1+.023*nod;
      const m=hold(u,.04,.26,.68,.93);
      gaze=warpEyes([[2,15,24,46,-19],[49,3,19+15*wink,39-30*wink,-23+29*wink]],m);
      break;
    }
    case 'egg':{
      const open=hold(u,.063,.47,.69,.985);
      const spring=beat(u,.45,.074)-.33*beat(u,.58,.066);
      const size=.71+.285*open+.06*spring;
      sy=size*(1.04-.04*open);sx=size*(.91+.09*open);
      ty=7-13*open-4*spring;tilt=5*sin(a);
      gaze=face(4,5,0,20,8+32*open,21+4*open);
      for(const side of [-1,1]){
        const amount=1-open;
        back+=dot(side*(48+43*amount),12-14*sin(a)+side*4,16+14*open);
      }
      break;
    }
    case 'hexagon':{
      const pass=fold(2*u);
      const travel=slide(pass,.04,.74)-slide(pass,.78,.99);
      const row=hold(u,.455,.525,.924,.995);
      const close=1-.66*beat(u,.976,.026);
      tx=(travel-.5)*4;tilt=-1+4*row;
      gaze=face(-24+47*travel,-13+18*row,0,20,32*close,23);
      const edge=-39+78*travel;
      ty=-6;
      front+=fade(.23,line('M-44 102H44',7,ink))+line('M-43 102H'+num(edge*1.1),7,ink);
      front+=dot(edge*1.1,102,6);
      break;
    }
    case 'orbit':{
      const focus=cos(a-.36),pull=.5-.5*cos(2*a);
      shape=body(1.65*(1-cos(a)));
      tx=6*focus;ty=-3-8*pull;tilt=-3+5*focus;
      sx=1+.035*pull;sy=1-.065*pull;
      gaze=face(12*focus,3+6*pull,-8+5*focus,22,39,25,8*focus);
      // Alternate sides and disappear into the moving underside.
      for(const side of [-1,1]){
        const phase=fold(2*u-(side>0?.5:0));
        const progress=slide(phase,0,.92);
        const shown=hold(phase,.01,.21,.66,.92);
        const x=side*(134-93*progress),y=57+14*sin(PI*phase)-36*progress;
        back+=transform(at(x,y,side*17*(1-progress),shown),puff(side,12));
      }
      break;
    }
    case 'comet':{
      const send=slide(u,.13,.85), push=beat(u,.345,.104);
      const after=beat(u,.68,.09);
      tx=-11*push+3*after-6*sin(PI*u)**2;tilt=-6*push+2*after;
      sy=1+.047*push;sx=1-.06*push;
      const flight=hold(u,.11,.38,.73,.91);
      gaze=pose(-6+11*flight,-3-13*flight,0,.95);
      for(let j=0;j<2;j++){
        const t=clamp((send-.19*j)/.96);
        back+=dot(54+t*55,-28-54*t,(10-3*j)*sin(t*PI));
      }
      const sz=(.315+.018*sin(3*a))*flight;
      if(sz>.001)back+=transform(at(29+send*86,-21-send*81-6*sin(PI*send),-9-7*sin(PI*send),sz),shape+face(13,0,0,25,49,27));
      break;
    }
    case 'swirl':{
      const draw=sin(a*.5)**2;
      const contraction=beat(u,.716,.165);
      sx=1-.134*contraction;sy=1-.07*contraction;
      tilt=5*sin(a);ty=3*contraction;
      gaze=face(6,5+8*draw,-6,23,38-13*draw,25-6*contraction);
      for(const side of [-1,1]){
        const pts=[];
        for(let j=0;j<=14;j++){
          const p=clamp((u-.015*j)*1.35),b=-.51+1.24*p,r=145-79*p;
          pts.push(point(side*r*cos(b),side*r*.72*sin(b)));
        }
        back+=fade(hold(u,.02,.14,.72,.89),line('M'+pts.join('L'),6.5));
      }
      break;
    }
    case 'notify':{
      const attention=beat(u,.244,.085)+.51*beat(u,.467,.064);
      const size=18+6*attention;
      ty=-5*attention;tilt=3-5*attention;
      gaze=face(14,-7-6*attention,-13,25,42+5*attention,24);
      front+=dot(80,-63,size+6,white)+dot(80,-63,size);
      break;
    }
    case 'sleep':{
      const breath=.5-.5*cos(a);
      sx=1.014+.053*breath;sy=.955-.071*breath;
      ty=6+6*breath;tilt=-4-2.5*breath;
      gaze=eyelids(4,10+5*breath,2,26,14,10);
      break;
    }
    case 'alert':{
      const caught=beat(u,.16,.095),recoil=beat(u,.39,.12),settle=hold(u,.43,.58,.78,.94);
      const upset=clamp(caught+.48*recoil);
      shape=body(1.05*(1-cos(a)));
      tx=-6*upset+3*recoil;ty=5*caught+2*settle;tilt=7*caught-5*recoil;
      sx=1-.052*upset;sy=1+.044*upset;
      gaze=eyelids(2,9+3*settle,tilt*.35,25,22,10.5);
      for(const [x,delay] of [[-51,.12],[12,.27],[57,.43]]){
        const f=clamp((u-delay)/.396);
        back+=transform(at(x-17*f,56+75*f*f,12,.83*sin(PI*f),1.48*sin(PI*f)),dot(0,0,8.3));
      }
      break;
    }
    case 'exclaim':{
      const enter=hold(u,.05,.23,.77,.99);
      const stop=beat(u,.214,.046)-.45*beat(u,.314,.048);
      tx=5*enter+9*stop;ty=-6*enter+4*stop;
      tilt=4.5*stop;sy=1+.067*stop;sx=1-.046*stop;
      gaze=warpEyes([[-18,0,20,57,0],[19,0,20,57,0]],enter);
      for(const x of [-112,-129])front+=fade(hold(u,.08,.19,.24,.44),line('M'+point(x-6,5)+'h13',7));
      break;
    }
    case 'burst':{
      const gather=bell(u,.14,.083)+.55*bell(u,.72,.096),lift=bell(u,.405,.151);
      const pleased=hold(u,.174,.32,.586,.732);
      shape=body(1.24*(1-cos(a)));
      sx=1+.085*gather-.04*lift;sy=1-.103*gather+.049*lift;
      ty=8*gather-22*lift;tilt=4*gather-8*lift;
      gaze=pleased>.94?eyelids(6,4+5*lift,-3,25,-19,10):face(6,7,-3,22+5*pleased,40-30*pleased,25);
      for(const [side,delay] of [[-1,.155],[1,.242],[-1,.384]]){
        const v=clamp((u-delay)/.505);
        const x=side*(69+63*sin(PI*.69*v)),y=19-103*v;
        back+=transform(at(x,y,side*(11-33*v),sin(PI*v)),puff(side,delay>.34?8:11));
      }
      break;
    }
   }
   return back+transform(at(tx,ty,tilt,sx,sy),shape+gaze)+front;
 }
 function warpEyes(target,w){
   return f.eyes.map(({coefficients:m,w:ew,h:eh},i)=>{
     const [x,y,wide,tall,angle]=target[i],c=cos(angle*PI/180),s=sin(angle*PI/180);
     const d=[c,s,-s,c,x,y],tr=m.map((n,j)=>num(mix(n,d[j],w)));
     return transform('matrix('+tr.join(' ')+')',cap(0,0,mix(ew,wide,w),mix(eh,tall,w)));
   }).join('');
 }
 return {render,body,poses,byId};
})();

return CloudStudio;})();
 const sea=(()=>{
const bloubEyes=[{"coefficients":[0.9369974165684369,-0.3470367445984517,0.3480555338757947,0.9176168986558987,2.7770667173806447,17.604988365488317],"w":24,"h":46,"alpha":1},{"coefficients":[0.7649025606925304,-0.41704115883230486,0.32386917918300706,0.907778419846621,52.550064508785105,4.49287059598165],"w":20,"h":38,"alpha":1}],original=[106.081,7.435,105.403,10.657,104.456,13.902,103.327,17.053,102.198,20.203,100.843,23.335,99.308,26.336,97.772,29.336,96.007,32.264,94.113,35.057,92.219,37.851,90.145,40.551,87.946,43.096,85.747,45.641,83.368,48.059,80.92,50.326,78.472,52.593,75.901,54.73,73.259,56.698,70.616,58.667,67.856,60.48,65.066,62.137,62.275,63.794,59.401,65.295,56.516,66.642,53.63,67.99,50.689,69.184,47.752,70.22,44.815,71.255,41.819,72.074,38.894,72.856,35.968,73.637,33.06,74.285,30.198,74.909,27.335,75.533,24.524,76.104,21.721,76.601,18.918,77.098,16.148,77.538,13.38,77.893,10.612,78.248,7.86,78.531,5.113,78.73,2.366,78.929,-0.371,79.051,-3.102,79.087,-5.832,79.124,-8.554,79.08,-11.268,78.947,-13.982,78.815,-16.683,78.594,-19.385,78.295,-22.087,77.996,-24.785,77.615,-27.482,77.154,-30.179,76.694,-32.865,76.148,-35.565,75.533,-38.264,74.918,-40.959,74.226,-43.681,73.465,-46.402,72.705,-49.124,71.869,-51.893,70.969,-54.663,70.07,-57.483,69.142,-60.299,68.069,-63.115,66.996,-66.009,65.874,-68.789,64.531,-71.57,63.187,-74.328,61.679,-76.984,60.008,-79.641,58.338,-82.251,56.504,-84.727,54.508,-87.204,52.511,-89.612,50.347,-91.844,48.029,-94.075,45.712,-96.191,43.22,-98.117,40.602,-100.043,37.984,-101.844,35.207,-103.402,32.322,-104.959,29.437,-106.327,26.397,-107.462,23.293,-108.596,20.189,-109.542,16.957,-110.208,13.698,-110.873,10.44,-111.295,7.073,-111.454,3.742,-111.614,0.411,-111.532,-2.982,-111.166,-6.287,-110.799,-9.593,-110.151,-12.886,-109.257,-16.092,-108.363,-19.299,-107.205,-22.472,-105.802,-25.528,-104.398,-28.583,-102.708,-31.572,-100.835,-34.426,-92.218,-47.55,-57.807,-77.128,-26.807,-77.128,-1.285,-77.128,12.662,-63.598,11.862,-52.598,11.283,-44.629,-0.695,-41.973,-6.491,-46.802,-13.445,-52.598,-21.752,-48.928,-20.4,-40.717,-18.951,-32.024,-10.741,-26.421,-0.115,-27.001,27.885,-28.501,22.528,-64.613,48.528,-64.613,75.086,-64.613,94.234,-45.036,97.709,-39.5,99.482,-36.675,101.066,-33.732,102.374,-30.733,103.682,-27.734,104.743,-24.629,105.557,-21.503,106.371,-18.377,106.954,-15.179,107.26,-11.976,107.565,-8.772,107.589,-5.517,107.392,-2.282,107.196,0.953,106.758,4.212,106.081,7.435],rounded=[106.081,7.435,105.403,10.657,104.456,13.902,103.327,17.053,102.198,20.203,100.843,23.335,99.308,26.336,97.772,29.336,96.007,32.264,94.113,35.057,92.219,37.851,90.145,40.551,87.946,43.096,85.747,45.641,83.368,48.059,80.92,50.326,78.472,52.593,75.901,54.73,73.259,56.698,70.616,58.667,67.856,60.48,65.066,62.137,62.275,63.794,59.401,65.295,56.516,66.642,53.63,67.99,50.689,69.184,47.752,70.22,44.815,71.255,41.819,72.074,38.894,72.856,35.968,73.637,33.06,74.285,30.198,74.909,27.335,75.533,24.524,76.104,21.721,76.601,18.918,77.098,16.148,77.538,13.38,77.893,10.612,78.248,7.86,78.531,5.113,78.73,2.366,78.929,-0.371,79.051,-3.102,79.087,-5.832,79.124,-8.554,79.08,-11.268,78.947,-13.982,78.815,-16.683,78.594,-19.385,78.295,-22.087,77.996,-24.785,77.615,-27.482,77.154,-30.179,76.694,-32.865,76.148,-35.565,75.533,-38.264,74.918,-40.959,74.226,-43.681,73.465,-46.402,72.705,-49.124,71.869,-51.893,70.969,-54.663,70.07,-57.483,69.142,-60.299,68.069,-63.115,66.996,-66.009,65.874,-68.789,64.531,-71.57,63.187,-74.328,61.679,-76.984,60.008,-79.641,58.338,-82.251,56.504,-84.727,54.508,-87.204,52.511,-89.612,50.347,-91.844,48.029,-94.075,45.712,-96.191,43.22,-98.117,40.602,-100.043,37.984,-101.844,35.207,-103.402,32.322,-104.959,29.437,-106.327,26.397,-107.462,23.293,-108.596,20.189,-109.542,16.957,-110.208,13.698,-110.873,10.44,-111.295,7.073,-111.454,3.742,-111.72649999999999,-1.9882499999999999,-111.37378125,-7.549531250000001,-110.45220117187499,-12.89455078125,-109.53062109374999,-18.2395703125,-108.0401796875,-23.368328125,-106.037234375,-28.233531250000002,-104.0342890625,-33.098734375,-101.51883984375,-37.7003828125,-98.547244140625,-41.99118359375,-95.57564843749999,-46.281984375,-92.14790625,-50.26193750000001,-88.320375,-53.883750000000006,-84.49284374999999,-57.5055625,-80.2655234375,-60.769234375,-75.694771484375,-63.627472656250006,-71.12401953125,-66.4857109375,-66.2098359375,-68.938515625,-61.008578125,-70.93859375,-55.807320312499996,-72.938671875,-50.31898828124999,-74.48602343750001,-44.599939453124996,-75.53335546875,-38.880890625,-76.5806875,-32.931125,-77.128,-26.807000000000002,-77.128,-1.285,-77.128,12.662,-63.598,11.862,-52.598,11.283,-44.629,-0.695,-41.973,-6.491,-46.802,-13.445,-52.598,-21.752,-48.928,-20.4,-40.717,-18.951,-32.024,-10.741,-26.421,-0.115,-27.001,27.885,-28.501,22.528,-64.613,48.528,-64.613,75.086,-64.613,94.234,-45.036,97.709,-39.5,99.482,-36.675,101.066,-33.732,102.374,-30.733,103.682,-27.734,104.743,-24.629,105.557,-21.503,106.371,-18.377,106.954,-15.179,107.26,-11.976,107.565,-8.772,107.589,-5.517,107.392,-2.282,107.196,0.953,106.758,4.212,106.081,7.435];
const Poseidon=(()=>{
 const {cos,sin,exp,PI,atan,max,min}=Math,TAU=2*PI,duration=36;
 const events=[{start:3.7,stretch:1,look:1},{start:19.92,stretch:1.06,look:-1}];
 const crests=[
   [1.12,1,.56],[2.57,.45,.43],[4.51,.89,.54],
   [7.86,.90,.47],[9.46,.42,.42],[11.63,.78,.69],[14.34,1.03,.57],
   [15.94,.38,.47],[16.87,.19,.38],[18.55,.51,.55],[20.779,.96,.58],
   [24.34,.94,.50],[25.85,.41,.44],[27.94,.75,.66],[29.98,.33,.41],
   [31.58,1.02,.62],[33.37,.57,.50],[34.58,.29,.41]
 ];
 const p=(x,y)=>Math.round(1000*x)/1000+' '+Math.round(1000*y)/1000;
 const g=(m,s)=>'<g transform="'+m+'">'+s+'</g>';
 const at=(x,y,a=0,s=1,h=s)=>'translate('+p(x,y)+') rotate('+Math.round(a*1000)/1000+') scale('+p(s,h)+')';
 const clamp=x=>min(1,max(0,x));
 const sm=x=>{let u=clamp(x);return u*u*u*(10+u*(-15+6*u))};
 const peak=(x,c,w)=>exp(-((x-c)**2)/(w*w));
 const span=(x,a,b,c,d)=>sm((x-a)/(b-a))-sm((x-c)/(d-c));
 const mix=(a,b,k)=>a+(b-a)*k;
 const normal=t=>((t%duration)+duration)%duration;
 const delta=(t,at)=>normal(t-at+duration/2)-duration/2;
 const raw=(points,warp)=>{
   let out='M'+p(...warp(points[0],points[1]))+'C';
   for(let i=2;i<points.length;i+=2)out+=p(...warp(points[i],points[i+1]))+' ';
   return '<path fill="#7566D9" d="'+out+'Z"/>';
 };
 function face(lid){
   const ink=bloubEyes.map(({w,h,coefficients:c})=>{
     const H=8+(h-8)*lid,W=w+8*(1-lid);
     return g('matrix('+c.join(' ')+')','<rect x="'+(-W/2)+'" y="'+(-H/2)+'" width="'+W+'" height="'+H+'" rx="'+min(W,H)/2+'"/>');
   }).join('');
   return '<g fill="white">'+ink+'</g>';
 }
 const open=face(1);
 function sample(time,previous=false,contourOnly=false){
   const t=normal(time),a=TAU*t/12;
   const dive=events.find(e=>t>=e.start+.63*e.stretch&&t<e.start+4.30*e.stretch);
   const u=dive?(t-dive.start)/dive.stretch:0;
   const active=[];
   let xMove=0,lead=0,load=0;
   for(const [time,w,h] of crests){
     const phase=delta(t,time)/h;
     if(phase < -6||phase > 6)continue;
     active.push([phase,w]);
     xMove+=w*(15*peak(phase,.70,.98)-11*peak(phase,-1.02,.87));
     lead+=w*(5.6*peak(phase,-.5,.80)-2.1*peak(phase,1.30,.85));
     load+=w*(peak(phase,1.5,.64)-.66*peak(phase,-.14,1));
   }
   const level=x=>{
     let h=6+1.1*sin(3*a+.34);
     for(const [phase,w] of active){
       const v=phase+x*.0069;
       h+=w*(-28*peak(v,0,1.08)+6.8*peak(v,1.6,.83));
     }
     return h;
   };
   const slope=(level(67)-level(-67))/134,offset=xMove+1.7*sin(2*a),mid=level(0);
   function surf(x,y){
     const d=.26+.46*clamp((y+52)/135);
     return [x*(1+.044*load)-y*slope*.74+offset,y*(1-.052*load)+mix(mid+slope*x,level(x),d)];
   }
   // Keep wave momentum through entry and emerge on the next rising crest.
   const blend=span(u,.82,1.57,3.53,4.20);
   const wet=span(u,.78,1.39,3.67,4.04);
   const dip=span(u,.87,1.69,1.95,2.73)*(dive&&dive.look===-1 ? .95 : 1);
   const study=sm((u-2.01)/.85);
   const peek=(dive?dive.look:1)*span(u,2.60,2.97,3.21,3.58);
   const down=peak(u,1.19,.285),up=peak(u,2.35,.31);
   const b=TAU*(u+(dive&&dive.look<0 ? .68 : 0))/12;
   const tx=2*sin(2*b)+11*down+7*dip-8*up-4*study;
   const ty=2.6*sin(4*b+.12)+73*dip+22*study;
   const rot=10.3*down+1.1*dip-7*up+3*peek;
   const sx=1-.04*down+.016*study;
   const c=cos(PI*rot/180),s=sin(PI*rot/180);
   const z=115-43*wet+3.9*sin(b*5);
   function carried(X,Y){
     const [ax,ay]=surf(X,Y);
     if(!blend)return [ax,ay];
     return [mix(ax,X*c*sx-Y*s/sx+tx,blend),mix(ay,X*s*sx+Y*c/sx+ty,blend)];
   }
   function surface(X,Y){
     const [px,py]=carried(X,Y);
     if(!wet)return [px,py];
     const line=z+wet*(5.6*sin(.032*px+b*6.3)+1.7*cos(.048*px-b*9));
     const depth=max(0,py-line+23),pull=depth/(80+depth);
     return [px-(px-tx)*.39*pull*pull,py-depth+23*Math.tanh(depth/23)];
   }
   if(contourOnly)return surface;
   const body=raw(previous?original:rounded,surface);
   const shut=span(u,.981,1.20,2.412,2.70);
   const lid=(1-shut)*(1-.99*peak(u,3.72,.084));
   const under=span(u,1.147,1.248,2.36,2.506);
   if(under>.999)return body;
   const [fx,fy]=carried(23,16);
   const angle=mix(atan(slope)*180/PI,rot,blend);
   const dX=lead*(1-blend)+(3.3*down+10*peek)*blend;
   const dY=-lead*.63*(1-blend)+(4*down-10*study)*blend;
   const scale=mix(1,sx,blend);
   const look=g(at(fx+dX,fy+dY,angle,scale,1/scale),g(at(-28,-10,1-.32*rot*blend),lid>.99999?open:face(lid)));
   return body+(under===0?look:'<g opacity="'+(1-under)+'">'+look+'</g>');
 }
 return {sample,duration,events};
})();

const SeaStates=(()=>{
 const {sin,cos,atan,atan2,exp,PI,hypot,max,min,abs,sqrt}=Math,tau=2*PI;
 const modes=[
   ['idle','待机','顺着浪头滑行，偶尔潜下去，再探头看看。',36,.026],
   ['thinking','思考','浪卷收成三个圆点，随后只有圆点依次起伏。',4.2,.405],
   ['play','回复与朗读','话音一响，波纹从浪卷传到另一侧。',2,.185],
   ['wide','看图与听音','抬起浪头，睁大眼睛，循着动静看过去。',1.8,.415],
   ['wink','朗读结束','顺势点一下头，眨眼示意。',1.6,.374],
   ['egg','加载会话','水珠浮出水面，舒展成一朵浪花。',1.8,.215],
   ['hexagon','读写文件','目光跟着水线扫过一行，回到左边读下一行。',1.6,.304],
   ['orbit','调用工具','水珠从右侧浮起，沿着浪卷滑入漩涡。',3.4,.203],
   ['comet','委派任务','送出一朵小浪花，目送它离开。',2.4,.642],
   ['swirl','整理记忆','两道水流往里收，浪卷跟着收紧再松开。',1.3,.513],
   ['notify','等你回复','右上角浮起一颗气泡，波塞冬抬眼看它。',2.2,.287],
   ['sleep','定时等待','闭眼半浮在水面，随水缓缓起伏。',2.4,.53],
   ['alert','运行出错','浪头急促地左右摇动，双眼向内皱起。',2.4,.276],
   ['exclaim','任务中断','向前一冲，忽然刹住，两只眼睛竖成暂停符号。',2,.27],
   ['burst','回复完成','浪头向右翻卷，甩出两颗水珠，轻轻落回。',2.6,.36]
 ];
 const byId=Object.fromEntries(modes.map(m=>[m[0],m]));
 const ink='#7566D9',white='#FFFFFF';
 const num=n=>Math.round(n*1000)/1000,pt=(x,y)=>num(x)+' '+num(y);
 const mix=(a,b,v)=>a+(b-a)*v,fold=x=>x-Math.floor(x);
 const limit=x=>max(0,min(1,x)),ease=x=>{const u=limit(x);return u*u*(3-2*u)};
 const step=(t,start,end)=>ease((t-start)/(end-start)),span=(t,a,b,c,d)=>step(t,a,b)*(1-step(t,c,d));
 const bell=(u,c,s)=>exp(-((u-c)**2)/(s*s));
 const pulse=(u,c,s)=>bell(u,c,s)+bell(u,c-1,s)+bell(u,c+1,s);
 const g=(tr,art)=>'<g transform="'+tr+'">'+art+'</g>';
 const at=(x,y,a=0,s=1,h=s)=>'translate('+pt(x,y)+') rotate('+num(a)+') scale('+pt(s,h)+')';
 const fade=(v,art)=>v<.001?'':v>.999?art:'<g opacity="'+num(v)+'">'+art+'</g>';
 const path=(d,c=ink)=>'<path fill="'+c+'" d="'+d+'"/>';
 const line=(d,w=6,c=ink)=>'<path d="'+d+'" fill="none" stroke="'+c+'" stroke-width="'+num(w)+'" stroke-linecap="round" stroke-linejoin="round"/>';
 const bead=(x,y,r,c=ink)=>r<=.01?'':'<circle cx="'+num(x)+'" cy="'+num(y)+'" r="'+num(r)+'" fill="'+c+'"/>';
 const drop=(x,y,a,w,h=w)=>w<.01?'':g(at(x,y,a,w,h),path('M0 -1.4C.12 -1.4 1 -.55 1 .08C1 1.31 -1 1.31 -1 .08C-1 -.55 -.12 -1.4 0 -1.4Z'));
 function body(points=rounded,warp=null){
   let d='M';
   for(let j=0;j<points.length;j+=2){
     let x=points[j],y=points[j+1];
     d+=(warp?pt(...warp(x,y,j)):pt(x,y))+(j?' ':'C');
   }
   return path(d+'Z');
 }
 const still=body(),idle0=Poseidon.sample(0);
 const first=idle0.slice(0,idle0.indexOf('/>')+2);
 const firstFace=idle0.slice(first.length);
 const eyeSpace=firstFace.slice(0,firstFace.indexOf('<g fill='));
 function eye(x,y,w,h,angle=0){
   return g(at(x,y,angle),'<rect x="'+num(-w*.5)+'" y="'+num(-h*.5)+'" width="'+num(w)+'" height="'+num(h)+'" rx="'+num(min(w,h)/2)+'" fill="white"/>');
 }
 const pair=(x,y,r,w,h,separation=24,skew=0)=>g(at(x,y,r),eye(-separation,0,w,h,-skew)+eye(separation,0,w,h,skew));
 const lids=(x,y,r,bend,gap=25,w=10)=>g(at(x,y,r),[-gap,gap].map(a=>line('M'+pt(a-15,0)+'q15 '+num(bend)+' 30 0',w,white)).join(''));
 function changeEyes(progress,targets){
   return bloubEyes.map(({w,h,coefficients:m},i)=>{
     const [x,y,width,height,rotation]=targets[i],r=rotation*PI/180;
     const a=[cos(r),sin(r),-sin(r),cos(r),x,y];
     return g('matrix('+m.map((n,j)=>num(mix(n,a[j],progress))).join(' ')+')',eye(0,0,mix(w,width,progress),mix(h,height,progress)));
   }).join('');
 }
 const normal=changeEyes(0,[[0,0,0,0,0],[0,0,0,0,0]]);
 const look=(x=-5,y=6,a=1,s=1)=>g(at(x,y,a,s),normal);
 function ellipseArc(rx,ry,start,end,n=36){
   let d='';
   for(let i=0;i<=n;i++){
     const a=mix(start,end,i/n);
     d+=(i?'L':'M')+pt(rx*cos(a),ry*sin(a));
   }return d;
 }
 // The sea crest unwinds into the centre dot. Each cubic gets a matching arc on the circle.
 const plain=rounded.slice();
 // Smooth the inside of the curl before the outline contracts into a small bead.
 for(let j=0;j<=15;j++){
   const i=6*39+2*j,z=j/15;
   plain[i]=mix(rounded[6*39],rounded[6*44],z);
   plain[i+1]=mix(rounded[6*39+1],rounded[6*44+1],ease(z));
 }
 const morph=(x,y,i,k,rx,ry,dx)=>{
   const detail=step(k,.40,.964);
   return [mix(dx+rx*circle[i],mix(plain[i],x,detail),k),mix(ry*circle[i+1],mix(plain[i+1],y,detail),k)];
 };
 const circle=(()=>{
   const dest=[],lengths=[0];
   for(let j=6;j<rounded.length;j+=6)lengths.push(lengths[lengths.length-1]+hypot(plain[j]-plain[j-6],plain[j+1]-plain[j-5]));
   const angles=lengths.map(d=>d/lengths[lengths.length-1]*tau+.068);
   dest.push(cos(angles[0]),sin(angles[0]));
   for(let j=1;j<angles.length;j++){
     const a=angles[j-1],b=angles[j],k=4*Math.tan((b-a)/4)/3;
     dest.push(cos(a)-k*sin(a),sin(a)+k*cos(a),cos(b)+k*sin(b),sin(b)-k*cos(b),cos(b),sin(b));
   }
   return dest;
 })();
 function think(t){
   const local=max(0,t-.8);
   const s=1-(1-limit(local/.4))**4;
   const pulseAt=i=>{const p=fold((local-.5*i)/1.5);return p<.5?.5-.5*cos(p*2*tau):0};
   const radius=i=>16.5*(1+.25*pulseAt(i)),mid=radius(1);
   const emergence=1-.7*(1-limit(local/.3))**3;
   const side=(i,x)=>fade(s*(.55+.45*pulseAt(i)),bead(x*emergence,0,radius(i)));
   const center=s>.9999?bead(-1.3,0,mid):body(rounded,(x,y,i)=>morph(x,y,i,1-s,mid,mid,-1.3));
   const foldEyes=step(t,.716,.866);
   return center+side(0,-55.7)+side(2,53.2)+fade(1-step(t,.79,.886),g(at(-5*(1-s),6*(1-s),1,1-.8*s),changeEyes(foldEyes,[[1,14,33,9,-11],[51,7,28,8,-12]])));
 }
 // Use the resting wave's original anchor layout. The back of the wave
 // rises first, then the lip travels forward and rolls back under itself.
 const restSurface=Poseidon.sample(0,false,true);
 function breakingWave(t){
   const u=t/byId.burst[3];
   const load=span(u,0,.127,.133,.275);
   const rise=span(u,.122,.34,.388,.633);
   const roll=span(u,.262,.497,.509,.707);
   const active=span(u,0,.09,.855,1);
   const land=active*bell(u,.621,.064),echo=active*bell(u,.749,.073);
   const crest=limit(rise+.63*roll);
   const surge=step(u,.27,.51);
   const lipX=-33+40*surge,lipY=-118+27*surge;
   const tipX=31+28*surge,tipY=-78+22*surge;
   // Match the outgoing tangent of segment 31 with a single broad arc
   // across the wave's back. Keep the rounded inner curl open as it falls.
   const back=(x,y,i)=>{
     // Subdivide the cubic at its old anchors, preserving the tangents.
     const anchor=Math.round(i/6),v=(anchor-31)/8,w=1-v,h=(i-6*anchor)/16;
     const arc=(a,b,c,d)=>w*w*w*a+3*w*w*v*b+3*w*v*v*c+v*v*v*d+
       h*(w*w*(b-a)+2*w*v*(c-b)+v*v*(d-c));
     return [arc(x,-115,lipX-62,lipX),arc(y,-65,lipY,lipY)];
   };
   const curl=[
     lipX,lipY, lipX+39,lipY, tipX,tipY-21, tipX,tipY,
     tipX,tipY+16, tipX-15,tipY+21, tipX-25,tipY+14,
     tipX-44,tipY+1, -29+23*surge,-61+24*surge, -24+23*surge,-43+19*surge,
     -20+23*surge,-28+15*surge, -9+24*surge,-23+12*surge, 5+25*surge,-23+12*surge,
     34+19*surge,-23+12*surge, 34+20*surge,-58+28*surge, 56+10*surge,-58+28*surge,
     75+3*surge,-58+28*surge, 89,-47+22*surge, 96,-36+20*surge
   ];
   const [bx,by]=restSurface(rounded[31*6],rounded[31*6+1]);
   const hull=body(rounded,(px,py,i)=>{
     const [x,y]=restSurface(px,py);
     const j=i/6;
     let tx=x,ty=y;
     if(j>=31&&j<39){
       [tx,ty]=back(bx,by,i);
     }else if(j>=39&&j<=45){
       tx=curl[i-39*6];ty=curl[i-39*6+1];
     }else if(j>45&&j<50){
       const k=1-step(j,45,50);
       tx=mix(tx+2.32*k,96+3.8*(j-45)-.48*(j-45)**2,surge);
       ty=mix(ty+1.5*k,-16+5*(j-45),surge);
     }
     const trough=step(y,8,86);
     return [mix(x,tx,crest)-7*rise*trough,
             mix(y,ty,crest)+trough*(6*rise-9*roll)*sin(.022*x+.4)];
   });
   const dx=-11*load-8*rise+12*roll-3*echo, dy=10*load-11*rise+7*land-4*echo;
   const pitch=-5*load+4*rise+6*roll-4*land+1.5*echo;
   const sx=1+.08*load-.044*rise+.092*land-.024*echo;
   const sy=1-.13*load+.012*rise-.106*land+.041*echo;
   // Flatten the original eyes into round-capped strokes before bending
   // them, so the eye position and thickness remain continuous.
   const shut=span(u,.165,.298,.581,.734);
   const smile=span(u,.298,.367,.517,.581);
   const gaze=smile>0 ? lids(26,13,-8,-21*smile,25,10)
       : changeEyes(shut,[[1.24,16.48,40,10,-8],[50.76,9.52,40,10,-8]]);
   const face=eyeSpace+g(at(-6*rise+4*roll,2*rise+8*roll,0),gaze)+'</g></g>';
   // Two launch times give the spray a short, staggered ballistic arc.
   let spray='';
   for(const [start,end,x0,y0,x1,y1,h,r] of [
      [.303,.593,17,-94,97,-11,68,10.6],
      [.357,.641,20,-81,65,-22,48,7.2]
   ]){
     const v=limit((u-start)/(end-start));
     const radius=r*span(v,0,.145,.813,1);
     spray+=fade(step(radius,0,5),bead(mix(x0,x1,v),mix(y0,y1,v)-4*h*v*(1-v),radius));
   }
   return spray+g(at(dx,dy,pitch,sx,sy),hull+face);
 }
 function single(id,t){
   const d=byId[id][3];
   if(t>=d)return Poseidon.sample(t-d);
   if(id==='burst')return breakingWave(t);
   const u=t/d, active=span(u,0,.10,.9,1);
   const tilt=bell(u,.37,.14)-.30*bell(u,.635,.105);
   const close=span(u,.18,.303,.482,.677),nod=tilt*active;
   const gaze=eyeSpace+changeEyes(close,[[1,16,24,46,-23],[51,6,33,9,-9]])+'</g></g>';
   return g(at(4.5*nod,6.6*nod,11*nod,1+.048*nod,1-.065*nod),first+gaze);
 }
 function render(id,t){
   if(id==='idle')return Poseidon.sample(t);
   if(id==='thinking')return think(t);
   if(id==='wink'||id==='burst')return single(id,t);
   const u=fold(t/byId[id][3]),a=u*tau;
   let shell=still,gaze=look(),front='',back='',tx=0,ty=0,angle=0,sx=1,sy=1;
   switch(id){
    case 'play':{
      const accent=q=>pulse(q,.117,.06)+.48*pulse(q,.265,.045)+.92*pulse(q,.432,.07)+.55*pulse(q,.532,.047)+.84*pulse(q,.767,.076);
      const w=accent(u),reply=accent(fold(u-.076));
      shell=body(rounded,(x,y)=>[x*(1-.035*w),y-(4-8.2*y/82)*accent(fold(u-.064*x/111))]);
      tx=3*sin(a);angle=2.5*sin(a-.36);ty=2.3-2*reply;
      gaze=pair(21,13-4*w,-11,21,35+13*reply,24);
      for(let i=0;i<2;i++){
        const v=fold(3*u-.205*i),power=sin(PI*v)**.96;
        const x=104+v*38,j=11+19*v;
        front+=fade(power*(.82+.18*reply),line('M'+pt(x,-6-j)+'q'+pt(14+v*10,j)+' '+pt(0,j*2),7.3));
      }
      break;
    }
    case 'wide':{
      const open=span(u,.026,.181,.807,.974),turn=step(u,.27,.547)-step(u,.68,.883);
      const aim=(turn*2-1)*open;
      tx=aim*6;ty=-5*open;angle=aim*6.6;sy=1+.054*open;sx=1+.014*open;
      const blink=1-.47*pulse(u,.924,.031);
      gaze=pair(14*(1-open)+aim*19,14+3*open,-11+10*open,21+10*open,(38+24*open)*blink,24+5*open);
      break;
    }
    case 'egg':{
      const spread=span(u,.12,.418,.723,.981),k=pulse(u,.422,.068)-.4*pulse(u,.57,.094);
      const open=span(u,.231,.45,.745,.893);
      const r=31+4.5*sin(a-.7);
      shell=body(rounded,(x,y,j)=>morph(x,y,j,spread,r,1.10*r,0));
      sx=1+.07*k;sy=1-.085*k;
      ty=28-31*spread-8*k+4*cos(a);angle=4.5*sin(a);
      gaze=fade(step(spread,.04,.27),pair(9*open,6+5*open,-6*open,9+12*open,10+30*open,11+13*open));
      const ripple=fold(u+.146);
      back+=fade(.75*sin(PI*ripple)**.8,line(ellipseArc(31+92*ripple,3+15*ripple,0,tau),5.6-3*ripple).replace('<path ','<path transform="translate(0 63)" '));
      break;
    }
    case 'hexagon':{
      const pass=fold(2*u),run=step(pass,.025,.69)-step(pass,.75,.987);
      const row=span(u,.397,.51,.899,.997);
      const read=1-.64*pulse(u,.956,.023);
      tx=(run-.5)*5;ty=-6+2*row;angle=-1.2+2.4*row;
      gaze=pair(-26+51*run,3+18*row,-4,20,32*read,22);
      const x=-55+110*run;
      front+=fade(.23,line('M-55 99H55',6))+line('M-55 99H'+num(x),6)+bead(x,99,6.1);
      break;
    }
    case 'orbit':{
      // The shoulder feeds a bead into the hollow. The return current
      // travels under the face while the next shoulder starts to rise.
      const v=fold(2*u), phase=2*a, swell=.5-.5*cos(phase-.52);
      const draw=span(v,.06,.35,.62,.94), catchUp=span(v,.49,.71,.751,.978);
      const scoop=[
       -47,-104, -16,-104, 4,-86, 4,-71,
       4,-59,-8,-55,-18,-60,
       -38,-70,-56,-61,-54,-42,
       -52,-23,-36,-13,-15,-13,
       23,-13,31,-59,63,-59, 79,-59,91,-49,98,-37
      ];
      shell=body(rounded,(x,y,i)=>{
        const j=i/6, w=step(j,31,39), base=step(y,-4,81);
        const pull=draw-.26*catchUp;
        if(j>=39&&j<=45){
          x=mix(x,scoop[i-39*6],pull);y=mix(y,scoop[i-39*6+1],pull);
        }else if(j>31&&j<39){
          x-=20*w*pull; y-=27*w*pull;
        }
        const roll=sin(.028*x+phase-.4);
        return [x+8*base*sin(phase),y+10*roll*base-10*step(j,43,44)*(1-step(j,44,50))*cos(phase-.7)];
      });
      tx=5*cos(phase);ty=3*sin(a)-4*swell;angle=6*cos(phase-.6)+2*sin(a);
      const flight=step(v,.008,.812), arc=sin(PI*flight);
      // Keep the pearl in the negative space under the returning lip.
      const x=65-41*step(v,.016,.395)-54*step(v,.386,.727);
      const y=-44-66*step(v,.018,.263)+75*step(v,.263,.511);
      const radius=(11+1.5*sin(a))*span(v,.015,.11,.617,.765);
      shell+=fade(step(radius,0,6),bead(x,y,radius));
      gaze=pair(17-33*flight+33*step(v,.74,1),15-8*arc+4*catchUp,-7+4*cos(phase),
        22,40-19*pulse(u,.899,.023),24);
      break;
    }
    case 'comet':{
      const toss=step(u,.146,.785);
      const recoil=pulse(u,.332,.09)-.52*pulse(u,.56,.09);
      const travel=span(u,.147,.354,.709,.924);
      tx=-7.6*recoil-9*travel;ty=3.1*recoil;angle=-7*recoil;
      sx=1-.06*travel;sy=1+.054*recoil;
      gaze=pair(20+9*travel,12-8*travel,-12,21,39-3*travel,23);
      const x=55+54*toss,y=-16-69*toss-23*sin(toss*PI);
      for(let j=0;j<2;j++){
        const f=limit((toss-.12*j)/.94);back+=bead(57+53*f,-28-50*f,8*(1-.33*j)*sin(f*PI)*travel);
      }
      if(travel>.001)back+=g(at(x,y,-14+16*toss,.324*travel),still+fade(step(u,.383,.48),pair(16,14,-10,23,47,26)));
      break;
    }
    case 'swirl':{
      const squeeze=sin(u*PI)**2;
      const curl=pulse(u,.697,.142);
      sx=1-.224*curl;sy=1-.128*curl;angle=5.3*sin(a);ty=5*curl;
      gaze=pair(9*squeeze,10+6*squeeze,-10+9*squeeze,22,40-16*curl,24-6*curl);
      for(const side of [-1,1]){
        for(let j=0;j<3;j++){
          const v=limit((u-.086*j-(side===1 ? .074 : 0))/.726);
          const m=ease(v),theta=-.48+m*2.45;
          const radius=133-82*step(v,.38,1);
          const x=side*radius*cos(theta),y=-side*(radius*.80)*sin(theta);
          const k=span(v,0,.195,.73,.992)*(1-.257*j);
          back+=bead(x,y,11.8*k);
        }
      }
      break;
    }
    case 'notify':{
      const lift=pulse(u,.232,.082)+.46*pulse(u,.486,.064);
      const r=17.5+4.3*lift;
      const x=85+1.9*sin(a),y=-60-8*lift;
      front+=bead(x,y,r+5.7,white)+bead(x,y,r);
      angle=-3.6*lift+1.8*sin(a);ty=-5.5*lift;
      gaze=pair(30+6*lift,8-6*lift,-15-3*lift,23,43+6*lift,22);
      break;
    }
    case 'sleep':{
      const deep=.5-.5*cos(a);
      shell=body(rounded,(x,y)=>{
        const line=59+5.4*sin(.036*x-a),d=max(0,y-line+24);
        return [x*(1+.03*deep),y-d+23*Math.tanh(d/23)+4*deep];
      });
      ty=12+5*deep;angle=-3+2*sin(a-.32);sy=.96-.063*deep;
      gaze=lids(5,14+4*deep,-3,15,25,10);
      break;
    }
    case 'alert':{
      const shake=span(u,.035,.11,.36,.55)*sin(5*a);
      const clang=pulse(u,.154,.059)+.6*pulse(u,.349,.058);
      tx=10.6*shake;angle=6*shake;ty=3*clang;sx=1+.049*clang;sy=1-.084*clang;
      gaze=pair(6,13,0,22,41*(1-.72*pulse(u,.578,.036)),24,22);
      const dip=pulse(u,.57,.12);
      shell=body(rounded,(px,py)=>{
        const lean=bell(px,-52,57)*step(py,4,52)*(1-step(py,87,111));
        return [px,py+12*dip*lean];
      });
      break;
    }
    case 'exclaim':{
      const rush=pulse(u,.152,.066),impact=pulse(u,.248,.038)-.405*pulse(u,.355,.05);
      const braked=span(u,.121,.247,.792,.987);
      tx=-11*rush+11*impact+4*braked;ty=-5*rush+3*impact;
      angle=-6*rush+7*impact;
      sx=1-.097*impact;sy=1+.081*impact;
      const stare=changeEyes(braked,[[-18,16,20,52,0],[18,16,20,52,0]]);
      gaze=g(at(-5*(1-braked),6*(1-braked),1-braked),stare);
      for(let j=0;j<2;j++){
        const k=limit((u-.178-j*.048)/.305);
        back+=drop(-89-k*40,16+j*23-37*sin(PI*k),-57,8*sin(PI*k),11*sin(PI*k));
      }
      break;
    }
   }
   return back+g(at(tx,ty,angle,sx,sy),shell+gaze)+front;
 }
return {modes,byId,render};
})();

return SeaStates;})();
 const wind=(()=>{
const Wind=(()=>{
const bloubEyes=[{"coefficients":[0.9369974165684369,-0.3470367445984517,0.3480555338757947,0.9176168986558987,2.7770667173806447,17.604988365488317],"w":24,"h":46,"alpha":1},{"coefficients":[0.7649025606925304,-0.41704115883230486,0.32386917918300706,0.907778419846621,52.550064508785105,4.49287059598165],"w":20,"h":38,"alpha":1}];
const {cos,sin,exp,PI,atan,hypot,min,max,abs}=Math,TAU=2*PI,duration=12;
 const p=(x,y)=>Math.round(1000*x)/1000+' '+Math.round(1000*y)/1000;
 const g=(m,s)=>'<g transform="'+m+'">'+s+'</g>';
 const at=(x,y,a=0,s=1,h=s)=>'translate('+p(x,y)+') rotate('+Math.round(a*1000)/1000+') scale('+p(s,h)+')';
 const shape=d=>'<path fill="#7566D9" d="'+d+'Z"/>';
 const clamp=x=>min(1,max(0,x));
 const sm=x=>{let u=clamp(x);return u*u*u*(10+u*(-15+6*u))};
 const peak=(x,c,w)=>exp(-((x-c)**2)/(w*w));
 const span=(x,a,b,c,d)=>sm((x-a)/(b-a))-sm((x-c)/(d-c));
 function face(x,y,angle,lid=1,scale=1){
   const ink=bloubEyes.map(({w,h,coefficients:c})=>{
     let H=8+(h-8)*lid,W=w+8*(1-lid);
     const open='<rect x="'+(-W/2)+'" y="'+(-H/2)+'" width="'+W+'" height="'+H+'" rx="'+min(W,H)/2+'"/>';
     return g('matrix('+c.join(' ')+')',open);
   }).join('');
   return g(at(x,y,angle,scale),'<g fill="white">'+ink+'</g>');
 }

const modes=[
 ['idle','待机','先收翼借力，再向前掠过，三枚翼尖顺势向后舒展。',12,.052],
 ['thinking','思考','收拢翼尖，化成三个依次起伏的圆点。',4.2,.38],
 ['play','回复与朗读','翼尖跟着话音轻拍，声波一圈圈向外传开。',2,.176],
 ['wide','看图与听音','竖起翼尖侧耳听，睁大眼睛循声望去。',1.8,.414],
 ['wink','朗读结束','轻轻侧身，抬一下翼尖，眨眼收尾。',1.6,.36],
 ['egg','加载会话','从一小团风里伸出翼尖，展开身体，睁开眼睛。',1.8,.21],
 ['hexagon','读写文件','目光沿着笔画移动，掠过行尾再换到下一行。',1.6,.317],
 ['orbit','调用工具','两道气流绕过轮廓，三枚翼尖顺着风向起伏。',3.4,.217],
 ['comet','委派任务','先收翼蓄力，再送出一架纸飞机。',2.4,.538],
 ['swirl','整理记忆','风从两侧向内回卷，翼尖短暂收拢。',1.3,.418],
 ['notify','等你回复','提示点弹起时抬眼望过去，翼尖也跟着动两下。',2.2,.235],
 ['sleep','定时等待','收起翼尖，闭上眼睛缓缓浮动。',2.4,.51],
 ['alert','运行出错','翼尖竖起，双眼皱紧，急促地摇两下头。',2.4,.267],
 ['exclaim','任务中断','向前滑出一小段，突然刹住，双眼竖成暂停符号。',2,.288],
 ['burst','回复完成','收翼向前掠过，三枚翼尖依次舒展，笑着收住。',2.6,.398]
];
const byId=Object.fromEntries(modes.map(m=>[m[0],m]));
const num=x=>Math.round(x*1000)/1000,ink='#7566D9',paper='#FFFFFF';
const mix=(a,b,t)=>a+(b-a)*t,fold=v=>v-Math.floor(v);
const step=(u,x,y)=>sm((u-x)/(y-x));
const pulse=(t,c,w)=>peak(t,c,w)+peak(t+1,c,w)+peak(t-1,c,w);
const fade=(v,html)=>v<.002?'':v>.999?html:'<g opacity="'+num(v)+'">'+html+'</g>';
const line=(d,w=6,c=ink)=>'<path fill="none" stroke="'+c+'" stroke-linecap="round" stroke-linejoin="round" stroke-width="'+num(w)+'" d="'+d+'"/>';
const dot=(x,y,r,c=ink)=>r<.05?'':'<circle fill="'+c+'" cx="'+num(x)+'" cy="'+num(y)+'" r="'+num(r)+'"/>';
function capsule(x,y,w,h,r=0){
 return g(at(x,y,r),'<rect fill="white" x="'+num(-w*.5)+'" y="'+num(-h*.5)+'" rx="'+num(min(w,h)/2)+'" width="'+num(w)+'" height="'+num(h)+'"/>');
}
const pair=(x,y,r,w,h,dist=23,skew=0)=>g(at(x,y,r),capsule(-dist,0,w,h,-skew)+capsule(dist,0,w,h,skew));
const lids=(x,y,r,depth,dist=24,w=10)=>g(at(x,y,r),[-dist,dist].map(i=>line('M'+p(i-14.5,0)+'q14.5 '+num(depth)+' 29 0',w,paper)).join(''));
function warpEyes(amount,targets){
 return bloubEyes.map(({w,h,coefficients:m},i)=>{
   const [x,y,width,height,deg]=targets[i],a=PI*deg/180;
   const z=[cos(a),sin(a),-sin(a),cos(a),x,y];
   return g('matrix('+m.map((v,j)=>num(mix(v,z[j],amount))).join(' ')+')',capsule(0,0,mix(w,width,amount),mix(h,height,amount)));
 }).join('');
}
// The wing grows out of the same closed contour as the face. Both rest poses
// use the same cubics so the feather roots stay smooth throughout the stroke.
const raised=[
   25,-75,
   69,-86,108,-54,108,-9,
   108,41,71,79,22,79,
   -14,79,-39,61,-50,43,
   -55,35,-58,34,-67,31,
   -89,24,-99,14,-95,4,
   -91,-6,-77,1,-65,1,
   -57,1,-56,-5,-64,-7,
   -93,-14,-121,-30,-114,-45,
   -108,-58,-92,-43,-74,-42,
   -65,-41,-65,-46,-72,-49,
   -104,-62,-132,-84,-123,-99,
   -113,-116,-87,-78,-46,-71,
   -17,-66,5,-70,25,-75
];
const streaming=[
   32,-72,
   79,-83,114,-55,112,-12,
   109,40,69,73,21,75,
   -14,77,-39,61,-53,44,
   -59,37,-63,38,-72,37,
   -99,34,-109,28,-108,17,
   -107,6,-83,12,-67,7,
   -58,4,-59,0,-67,0,
   -98,-1,-130,-4,-128,-22,
   -126,-37,-96,-25,-73,-31,
   -66,-33,-64,-37,-74,-37,
   -112,-37,-149,-47,-145,-66,
   -141,-83,-110,-63,-55,-63,
   -21,-63,2,-65,32,-72
];
// Cubic arc correspondence for wing retraction and the three-dot transition.
const ring=(()=>{
 const a=[-1.51,-.13,1.55,2.53,2.7,2.96,3.065,3.176,3.418,3.546,3.665,3.94,4.224,TAU-1.51];
 const v=[cos(a[0]),sin(a[0])];
 for(let j=1;j<a.length;j++){
    const x=a[j-1],y=a[j],k=4*Math.tan((y-x)/4)/3;
    v.push(cos(x)-k*sin(x),sin(x)+k*cos(x),cos(y)+k*sin(y),sin(y)-k*cos(y),cos(y),sin(y));
 }
 return v;
})();
function shell(sweep=0,back=0,lag=0,spread=1,round=0,radius=17,cx=0,wake=0){
 let d='M';
 for(let j=0;j<raised.length;j+=2){
   const f=j/2;
   const upper=step(f,26,33),lower=1-step(f,15,21);
   const fan=.355+.295*Math.tanh(sweep/15)+.298*wake+.018*lag*(upper-lower)*step(f,8,13)*(1-step(f,34,38));
   const blend=clamp(fan);
   let x=mix(raised[j],streaming[j],blend), y=mix(raised[j+1],streaming[j+1],blend);
   const distal=step(-raised[j],45,115);
   const force=distal*(.705+.295*upper-.21*lower);
   x+=force*(.68*back+1.04*lag*(lower-upper));
   y+=force*(.67*sweep+lag*(lower-upper)*1.15);
   if(spread<1){
     x=mix(17+88*ring[j],x,spread);
     y=mix(78*ring[j+1],y,spread);
   }
   if(round>0){
     x=mix(x,cx+ring[j]*radius,round);
     y=mix(y,ring[j+1]*radius,round);
   }
   d+=p(x,y)+(j?' ':'C');
 }
 return shape(d);
}
function flight(t){
 const a=TAU*t/duration;
 let thrust=0,brace=0,lift=0,down=0,echo=0,tail=0,wake=0;
 for(const [s,k,w] of [[.95,1,1],[3.79,.64,.84],[6.14,.93,1.05],[9.65,.79,.94]]){
    const u=((t-s+duration*1.5)%duration-duration*.5)/w;
    thrust+=k*(step(u,-.24,.54)-step(u,.54,2.12));
    brace+=k*peak(u,-.23,.26);
    lift+=k*peak(u,.48,.57);
    down+=k*peak(u,.014,.205);
    echo+=k*(peak(u,.45,.238)-.57*peak(u,.86,.235));
    tail+=k*(peak(u,.18,.19)-.75*peak(u,.513,.196)+.22*peak(u,.91,.30));
    wake+=k*(step(u,-.2,.4)-step(u,.5,1.56));
 }
 const angle=-4.4*down-3.1*lift+2.65*brace+1.56*sin(3*a-.87);
 const sweep=-17*brace+14.4*down+4.7*wake-6.8*echo+3.2*sin(5*a-.7);
 const back=7.6*brace-1.1*down+1.2*echo+1.7*cos(4*a);
 const lag=6.1*tail+1.4*sin(5*a-1.7);
 return {sweep,back,lag,wake,x:4.4+15.3*thrust-9.7*brace+2.8*sin(3*a),y:4-13.6*lift+5.1*brace+2.7*cos(4*a+.23),
         angle,sx:1+.018*thrust-.037*brace,sy:1-.041*wake+.021*brace,
         fx:10.2+1.3*wake,fy:-7.6-2.5*down};
}
function glide(t){
 const f=flight(t%duration);
 return g(at(f.x,f.y,f.angle,f.sx,f.sy),shell(f.sweep,f.back,f.lag,1,0,17,0,f.wake)+face(f.fx,f.fy,1.5));
}

function think(t){
 if(t<.6)return glide(t);
 const start=flight(min(.8,t)),v=max(0,t-.8),z=1-(1-clamp(v/.4))**4;
 const w=step(t,.606,.961),lid=step(t,.71,.852);
 const amp=j=>{const f=fold((v-.5*j)/1.5);return f<.5?.5-.5*cos(2*f*TAU):0};
 const radius=j=>16.5*(1+.25*amp(j)),slide=1-.7*(1-clamp(v/.30))**3;
 const side=(j,x)=>fade(z*(.55+.45*amp(j)),dot(x*slide,0,radius(j)));
 if(z>=.99999)return side(0,-55.7)+dot(-1.3,0,radius(1))+side(2,53.2);
 const body=shell(start.sweep+24*w,start.back+7*w,start.lag-2*w,1-w,z,radius(1),-1.3,start.wake);
 const inner=fade(1-step(t,.78,.879),g(at(start.fx*(1-z),start.fy*(1-z),1.5,1-.84*z),warpEyes(lid,[[1,15,31,8,-10],[52,7,28,8,-10]])));
 const tr=at(start.x*(1-z),start.y*(1-z),start.angle*(1-z),mix(start.sx,1,z),mix(start.sy,1,z));
 return side(0,-55.7)+side(2,53.2)+g(tr,body+inner);
}
function wink(t){
 const length=byId.wink[3];
 if(t>=length)return glide(t-length);
 const u=t/length,engage=span(u,0,.11,.79,1);
 const f=flight(0);
 const bow=(peak(u,.39,.154)-.36*peak(u,.628,.10))*engage;
 const flap=(peak(u,.192,.088)-.78*peak(u,.344,.093)+.25*peak(u,.53,.09))*engage;
 const close=span(u,.15,.308,.484,.664);
 const pose=at(f.x+4*bow,f.y+6*bow,f.angle+11*bow,f.sx+.032*bow,f.sy-.048*bow);
 const wing=shell(f.sweep-20*flap,f.back+4*flap,f.lag+4*flap,1,0,17,0,f.wake);
 const eyes=warpEyes(close,[[1,16,24,46,-20],[52,8,33,9,-9]]);
 return g(pose,wing+g(at(f.fx,f.fy,1.5),eyes));
}
function celebration(t){
 const length=byId.burst[3];
 if(t>=length)return glide(t-length);
 const u=t/length,f=flight(0);
 // Three smooth steps send the outer feathers into the same forward gust.
 const gather=span(u,.025,.125,.205,.30);
 const first=span(u,.205,.335,.625,.755);
 const second=span(u,.285,.415,.705,.835);
 const third=span(u,.365,.495,.785,.915);
 const settle=span(u,.635,.79,.87,.985);
 const fan=first+second+third;
 const flutter=sin(TAU*(u-.31)*1.05)*span(u,.255,.37,.68,.79);
 const lag=-19*first+1.5*second+19*third+8*flutter-4*settle;
 const sweep=f.sweep-22*gather+10*fan-12*settle;
 const back=f.back+7*gather-3*fan+5*flutter-4*settle;
 const drive=span(u,.195,.345,.66,.83);
 const wake=drive*(.72+.28*sin(PI*clamp((u-.195)/.635)));
 const x=f.x-5*gather+14*drive-9*settle;
 const y=f.y+6*gather-16*drive+3*settle;
 const angle=f.angle+4*gather-6*drive+3*settle;
 const sx=f.sx+.045*gather-.036*drive+.018*settle;
 const sy=f.sy-.075*gather+.036*drive-.014*settle;
 const close=span(u,.277,.383,.707,.844);
 const smile=span(u,.383,.453,.638,.707);
 const gaze=smile>0?lids(26,12,-9,-19*smile,24,10)
   :warpEyes(close,[[2.30,15.75,39,10,-9],[49.70,8.25,39,10,-9]]);
 const trail=Array.from({length:2},(_,j)=>{
   const k=span(u,.255+j*.065,.345+j*.065,.64+j*.045,.76+j*.04);
   const yy=49+j*18;
   return fade(.7*k,line('M'+p(-128,yy)+'Q'+p(-101,yy+20)+' '+p(-73,yy+7),6.2-j*.7));
 }).join('');
 return trail+g(at(x,y,angle,sx,sy),shell(sweep,back,lag,1,0,17,0,f.wake+wake)+g(at(f.fx,f.fy,1.5),gaze));
}
function invoke(t){
 const d=byId.orbit[3],u=fold(t/d),a=TAU*u,f=flight(0);
 // A pair of short airflow strokes circle the outline while the wing flex
 // travels through its upper and lower feathers. Both settle exactly to phase.
 const gust=sin(a),echo=sin(a-1.15);
 const wave=sin(a-.55)+.28*sin(2*a-.7);
 const sweep=f.sweep+21*gust+3.5*sin(2*a);
 const back=f.back+8.5*echo+2*sin(2*a);
 const lag=f.lag+20*wave;
 const x=9.5*cos(a-.35)+1.5*sin(2*a);
 const y=-2+7.2*sin(a-.2);
 const angle=9*sin(a-.4);
 const sx=1+.065*cos(a-.25),sy=1-.09*cos(a-.18);
 const gaze=face(f.fx+4*cos(a-.1),f.fy+3*sin(a-.2),1.5+4.5*sin(a-.35));
 let stream='';
 for(let j=0;j<2;j++){
   const phase=a+j*PI;
   const px=125*cos(phase),py=106*sin(phase);
   const tangent=Math.atan2(106*cos(phase),-125*sin(phase))*180/PI;
   const strength=.63+.2*cos(phase-.4);
   stream+=fade(strength,g(at(px,py,tangent,1),line('M-21 4Q-3 -7 17 3',8.2)));
 }
 return stream+g(at(x,y,angle,sx,sy),shell(sweep,back,lag,1,0,17,0,f.wake)+gaze);
}
function plane(x,y,r,k){
 if(k<.001)return '';
 const cut='M-32 -14 Q-37 -18 -29 -18 L33 -10 Q39 -9 33 -4 L-12 23 Q-18 26 -16 17 L-14 5 L-32 -14Z';
 const stamp=line(cut,9.5,paper)+shape(cut)
    +line('M-15 5 L20 -6',3.8,paper);
 return g(at(x,y,r,k),stamp);
}
function render(id,time){
 const t=max(0,time);
 if(id==='idle')return glide(t%duration);
 if(id==='thinking')return think(t);
 if(id==='wink')return wink(t);
 if(id==='burst')return celebration(t);
 const u=fold(t/byId[id][3]),a=TAU*u;
 let x=0,y=0,r=0,sx=1,sy=1,sweep=0,back=0,lag=0,spread=1,round=0,rad=18;
 let gaze=face(-6,-4,1.5),behind='',front='';
 switch(id){
 case 'play':{
   const voice=f=>pulse(f,.116,.067)+.49*pulse(f,.266,.049)+.87*pulse(f,.458,.074)+.37*pulse(f,.575,.046)+.85*pulse(f,.773,.082);
   const k=voice(u),tail=voice(fold(u-.071));
   sweep=12.6*tail-10.4*k+3.7*sin(2*a);
   lag=4.3*k-3.2*tail;
   back=-4.3*k;
   y=1-5.2*tail;x=-2.4+2.6*k;
   r=-1.5+2.5*sin(a);sx=1.015-.044*k;sy=.99+.048*k;
   gaze=pair(20,6-4*k,-12,21,35+12*k,23.8);
   for(let j=0;j<2;j++){
     const h=fold(3*u-.213*j),b=11+19*h;
     const strength=sin(h*PI)**1.08*(.81+.19*k);
     front+=fade(strength,line('M'+p(111+h*27,-7-b)+'q'+p(15+10*h,b)+' '+p(0,2*b),7.3));
   }
   break;
 }
 case 'wide':{
   const open=span(u,.028,.201,.789,.983),seek=step(u,.265,.546)-step(u,.68,.884),aim=(2*seek-1)*open;
   const flick=pulse(u,.21,.046)+.73*pulse(u,.593,.044);
   x=5.4*aim;y=-4*open;r=7*aim;
   sweep=-15*open-6*flick;back=8*open;lag=5*flick;
   sx=1+.021*open;sy=1+.041*open;
   gaze=pair(15+15*aim,6-open,-8+7*open,20+11*open,(39+24*open)*(1-.36*pulse(u,.928,.026)),24+4*open);
   break;
 }
 case 'egg':{
   const open=span(u,.077,.472,.698,.983);
   const flick=pulse(u,.359,.061)-.92*pulse(u,.454,.054)+.53*pulse(u,.548,.051);
   const launch=pulse(u,.474,.105),stir=pulse(u,.249,.099);
   spread=span(u,.181,.393,.707,.905);
   round=1-open;rad=42+2.6*cos(a);
   x=-9*stir+9.5*launch;y=9-8*open-6.8*launch;
   sx=1+.043*stir-.062*launch;sy=1-.022*stir+.045*launch;
   r=-6.4*stir+2.9*launch;
   sweep=7-22*flick;back=5*stir;lag=2.6*flick;
   const blink=span(u,.225,.391,.761,.902);
   gaze=pair(3+14*open,5,-10*open,12+9*open,7+34*blink,14+9*open);
   const trail=span(u,.099,.182,.253,.358);
   for(let i=0;i<2;i++){
     const k=step(u,.12,.498);
     behind+=fade(trail,line('M'+p(-140+18*k,5+21*i+42*step(u,.217,.364))+'q'+p(23-6*i,-3)+' '+p(38-7*i,-4),7-1.5*i));
   }
   break;
 }
 case 'hexagon':{
   const pass=fold(2*u);
   const read=(.39*step(pass,.015,.206)+.26*step(pass,.26,.41)+.35*step(pass,.452,.689))*(1-step(pass,.76,.981));
   const next=span(u,.383,.505,.896,.996);
   const turn=pulse(pass,.84,.083);
   x=5.7*(read-.5);y=-8+2*next;r=2.9*(read-.5);
   sweep=4+9*turn+3.2*sin(2*a);back=3*sin(2*a-.5);lag=2.7*turn;
   gaze=pair(-18+49*read,1+17*next,-3,20,34*(1-.56*turn),22.6);
   const endX=-49+96*read;
   front+=fade(.23,line('M-54 98H54',6.1))+line('M-54 98H'+num(endX),6.1);
   front+=g(at(endX,97,0),line('M0 0l11 -12',7));
   break;
 }
 case 'orbit':return invoke(t);
 case 'comet':{
   const compress=pulse(u,.212,.104),flick=pulse(u,.339,.068),flight=span(u,.207,.411,.697,.899);
   const f=step(u,.231,.848);
   const follow=pulse(u,.577,.146);
   x=-3*compress-6*follow+6*flick;y=6*compress-4*flick+5*follow;
   r=-8*flick+5.6*compress-6*follow;
   sweep=17*compress-23*flick+9*pulse(u,.432,.054);back=6*compress-4*flick;
   sx=1+.045*compress-.081*flight;sy=1-.071*compress+.036*flick-.039*flight;
   gaze=pair(17+16*flight,6-18*flight,-13+6*flight,22,41-2*flight,23.5);
   const px=59+59*f,py=-84-10*f-17*sin(PI*f);
   const k=1.02*flight;
   const tr=-58+52*f;
   const trace=span(u,.341,.438,.687,.80);
   const curl='M'+p(px-18,py+18)+'q-25 12 -45 45';
   behind+=fade(trace,line(curl,4.5));
   front+=plane(px,py,tr,k);
   break;
 }
 case 'swirl':{
   const wake=span(u,.043,.227,.589,.94),squeeze=pulse(u,.692,.163);
   sx=1-.179*squeeze;sy=1-.119*squeeze;spread=1-.64*squeeze-.225*pulse(u,.38,.138);
   sweep=14*step(u,0,.64)-14*step(u,.74,1);
   r=6*sin(a);y=4*squeeze;
   gaze=pair(11-9*wake,5+10*wake,-8+6*wake,22,37-14*squeeze,24-7*squeeze);
   for(const side of [-1,1]){
     const points=[];
     for(let n=0;n<=22;n++){
       const v=clamp((u-.0125*n-(side===1 ? .02:0))/.67);
       const R=142-94*step(v,.286,.979),theta=-.95+2.32*v;
       points.push([side*R*cos(theta),side*R*.834*sin(theta)]);
     }
     const d='M'+points.map(m=>p(...m)).join('L');
     behind+=fade(span(u,.03,.132,.77,.922),line(d,6.8)+dot(points[0][0],points[0][1],8));
   }
   break;
 }
 case 'notify':{
   const pop=pulse(u,.217,.082)+.48*pulse(u,.427,.073);
   const twitch=pulse(u,.161,.062)-.78*pulse(u,.261,.06)+.57*pulse(u,.374,.059)-.30*pulse(u,.473,.057);
   y=2-6*pop;r=-3.4*pop+1.6*sin(a);
   sweep=-20*twitch;back=3*pop;lag=3.7*twitch;
   gaze=pair(30+6*pop,-6.2-5.7*pop,-14-2*pop,23,41+5.1*pop,22.5);
   const bx=89+2*sin(a),by=-63-10*pop,br=18.5+4*pop;
   front+=dot(bx,by,br+5.7,paper)+dot(bx,by,br);
   break;
 }
 case 'sleep':{
   const breath=.5-.5*cos(a);
   x=1.8*sin(a+.45);y=9.4+6.4*breath;
   r=5.4+1.7*sin(a-.84);
   sweep=19+7*breath;lag=1.3;back=5;
   spread=.725-.105*breath;
   sx=1.017+.038*breath;sy=.934-.075*breath;
   gaze=lids(13,15+3*breath,-2,14,25,10);
   break;
 }
 case 'alert':{
   const caught=pulse(u,.16,.095),recoil=pulse(u,.39,.12),settle=span(u,.43,.58,.78,.94);
   const buckle=clamp(caught+.5*recoil),stumble=span(u,.02,.11,.36,.54)*sin(5*a);
   x=-9*buckle+5*recoil+6*stumble;y=8*caught+4*settle;r=8*caught-6*recoil+5*stumble;
   sweep=18*buckle-7*recoil;back=8*caught;lag=10*stumble;
   sx=1-.085*buckle;sy=1+.052*buckle;spread=1-.17*buckle;
   gaze=face(8,5+4*settle,10*stumble,.23);
   behind+=fade(settle,line('M-134 74Q-103 63 -79 78',7.5));
   behind+=fade(buckle,line('M-136 -6q-7 -12 6 -26',8));
   break;
 }
 case 'exclaim':{
   const pull=pulse(u,.115,.055),stop=pulse(u,.243,.045)-.39*pulse(u,.326,.043),still=span(u,.129,.244,.794,.985);
   x=-4*pull+13*stop+5*still;y=-4.2*pull+3*stop;
   r=-4*pull+6*stop;sx=1+.01*pull-.131*stop;sy=1-.046*pull+.076*stop;
   sweep=12*pull-14*stop-5*still;back=5*pull+11*stop;lag=4*stop;
   const eyes=warpEyes(still,[[-13,5,19,53,0],[24,5,19,53,0]]);
   gaze=g(at(-6*(1-still),-4*(1-still),1.5*(1-still)),eyes);
   const v=step(u,.07,.393),lines=span(u,.048,.15,.291,.428);
   behind+=fade(lines,line('M'+p(-142+20*v,49)+'l'+p(42-12*v,-2),7.3)+line('M'+p(-131+20*v,67)+'l'+p(36-12*v,-2),5.7));
   break;
 }
 }
 return behind+g(at(x,y,r,sx,sy),shell(sweep,back,lag,spread,round,rad)+g(at(13*(1-round),-2*(1-round)),gaze))+front;
}
return {modes,byId,render};

})();
return Wind;})();
 const cast=[
  ['nephele','涅斐勒','云朵','云底的圆润云团交替翻涌。','#7566D9'],
  ['poseidon','波塞冬','海浪','顺着浪头滑行，偶尔潜下去再探头。','#7566D9'],
  ['hermes','赫尔墨斯','掠风','先收翼借力，再向前掠过，翼尖随风舒展。','#7566D9']
 ];
 const engines={nephele:cloud,poseidon:sea,hermes:wind};
 const modes=sea.modes;
 function render(id,mode,t,mono=false){
  const engine=engines[id];
  if(!engine)return '';
  const item=engine.byId&&engine.byId[mode];
  if(!item)return '';
  let svg;
  svg=engine.render(mode,t);
  const color=mono?'#7566D9':cast.find(c=>c[0]===id)[4];
  return svg.replace(/#7566D9/gi,color);
 }
 function duration(id,mode){
  const engine=engines[id],row=engine&&engine.byId&&engine.byId[mode];
  return row&&Number.isFinite(row[3])?row[3]:12;
 }
 return {cast,modes,render,duration};
})();

const Olympus=(()=>{
 const index=Object.fromEntries([...Legacy.cast,...Aeon.cast].map(rec=>[rec[0],rec]));
 const order=['asteria','thetis','callisto','dionysus','gaia','zeus','ariadne','orpheus','psyche','eros','persephone','atlas','chronos','nephele','helios','iris','poseidon','nyx','hestia','hermes'];
 const cast=order.map(key=>index[key]),modes=Aeon.modes;
 const classic=new Set(Legacy.cast.map(c=>c[0]));
 const clock=Object.fromEntries(modes.map(([mode,,d])=>[mode,d]));
 const duration=(id,mode)=>classic.has(id)?Legacy.duration(id,mode):clock[mode];
 function render(id,mode,t,mono=false){
   const engine=classic.has(id)?Legacy:Aeon;
   if((mode==='wink'||mode==='burst')&&t>=duration(id,mode))
     return engine.render(id,'idle',t-duration(id,mode),mono);
   return engine.render(id,mode,t,mono);
 }
 return {cast,modes,duration,render};
})();
return Olympus;
}
