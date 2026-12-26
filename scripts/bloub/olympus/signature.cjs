'use strict'

// Work poses drive the same Bézier control points as each avatar's idle
// silhouette. Angles in the pose are in degrees, oscillator phases in radians.
module.exports = function signatureRenderer({
  make, clocks, group, fade, line, dot, star, blob, pt, face, idleEyes,
  ease, hold, peak, lim, mod
}) {
  const { sin, cos, abs, PI } = Math
  const T = 2 * PI
  const white = '#fff'

  function action(name, i, c, mode, seconds) {
    const u = mod(seconds / clocks[mode]), a = T * u
    const error = mode === 'alert', done = mode === 'burst'
    const s = { q:a, x:0, y:0, r:0, sx:1, sy:1, body:0, drive:0, pitch:0,
      eyeX:0, eyeY:0, gaze:-5, eyeScale:1, extra:true, front:'', back:'' }
    const p = (center, width) => peak(u, center, width)
    const window = (start, rise, end, fall) => hold(u, start, rise, end, fall)
    const press = p(.157, .068), lift = p(.378, .137), settle = p(.611, .073)
    const pinch = window(.073, .227, .46, .775)
    const pulse = v => .5 - .5 * cos(v)
    const sides = [-1, 1]
    const scale = (x, y = x) => { s.sx = x; s.sy = y }
    const aim = (x, y) => { s.eyeX = x; s.eyeY = y }
    const stroke = (x, y, dx, dy, width = 8) =>
      line('M' + pt(x,y) + 'l' + pt(dx,dy), width, c)
    const ring = (x,y,r,w=6) => r < .2 ? '' :
      line('M' + pt(x-r,y) + 'a' + pt(r,r) + ' 0 1 0 ' + pt(2*r,0) +
        'a' + pt(r,r) + ' 0 1 0 ' + pt(-2*r,0) + 'Z',w,c)
    const pop = (shape,x,y,angle,k) => k <= .01 ? '' : group(shape,x,y,angle,k)
    const drop = blob('M0 -20C5 -20 16 -5 16 4C16 23 -16 23 -16 4C-16 -5 -5 -20 0 -20',c)
    const leaf = blob('M-13 9C-16 -9 5 -22 13 -16C20 -3 7 18 -9 15Q-13 14 -13 9',c)
    const heart = blob('M0 -10C15 -29 32 -6 12 10Q0 22 -5 16C-37 -6 -15 -28 0 -10',c)
    const note = blob('M5 -20Q5 -25 14 -21L22 -16Q25 -8 12 -10L12 7C13 23 -16 26 -17 12Q-18 0 5 0Z',c)

    switch (name) {
    case 'helios': {
      // The face stays level while an individual ray or the whole crown acts.
      if (error) {
        const jam = p(.29,.045) - .68*p(.39,.058) + .31*p(.51,.053)
        s.ray = j => -pinch*(j===1 ? 31 : j===0||j===2 ? 18 : 4) + 6*jam
        s.body = 19*pinch - 12*jam
        s.y = 7*pinch
        for (const k of [-1,1]) s.front += fade(stroke(77+k*12,-89+k*11,13,-16),pinch)
      } else if (done) {
        s.ray = j => -16*press + 17*p(.35+.018*(j%2),.094) - 5*settle
        s.body = 45*ease(u,.135,.698)
        for(let j=0;j<8;j++){
          const v=lim((u-.271-.017*(j%2))/.353), b=j*PI/4+.52+.49*v
          const radius=114+20*v
          s.front+=fade(stroke(radius*cos(b),radius*sin(b),14*cos(b),14*sin(b),9),sin(PI*v))
        }
      } else {
        const tooth=mod(8*u)
        s.body = 360*u-4*sin(8*a)
        s.ray = j => 16*(.5+.5*cos(j*T/8+a))**6-5
        s.front = group(stroke(0,-135,0,13,8)+dot(0,-135,6+3*pulse(tooth*T),c),0,0,5)
        aim(0,-6)
      }
      break
    }
    case 'iris': {
      if (error) {
        s.pitch = -2*pinch + 1.2*p(.58,.064)
        s.tipDrop = 38*pinch-11*p(.68,.072)
        scale(1+.12*pinch,1-.09*pinch)
        const v=ease(u,.17,.73)
        s.front=pop(drop,-55-54*sin(PI*v*.71),-66+135*v,12-24*v,window(.12,.27,.6,.78)*.73)
        aim(-9*pinch,5*pinch)
      } else if (done) {
        // A single bead pinches off. The shoulders round into a basin,
        // then the point grows back through the rebounding surface.
        const push=p(.115,.062), release=p(.224,.055)
        const catchDrop=p(.59,.062), rebound=p(.706,.069)
        const v=lim((u-.214)/.36), airborne=4*v*(1-v)
        s.dome=window(.206,.328,.58,.767)
        s.tipDrop=25*push-19*release+17*s.dome+19*catchDrop-14*rebound
        s.pitch=-.42*push+.62*release-.52*rebound
        const k=.14*push-.045*release+.16*catchDrop-.058*rebound
        scale(1+k,1-k)
        s.y=85*k
        const radius=19*window(.195,.282,.545,.626)
        s.back=fade(dot(13-21*v+11*sin(T*v),-94+55*v-47*airborne,radius,c),ease(radius,0,8))
        s.levelEyes=true
        s.joy=j=>window(.462+.02*j,.57+.022*j,.707,.862)
        aim(5*sin(T*v),-13*airborne+4*catchDrop)
      } else {
        const f=mod(u*2), fall=ease(f,.12,.56), ripple=ease(f,.48,.99)
        const tap=peak(f,.08,.09)+.5*peak(f,.603,.06)
        s.y=-20+9*tap; s.tipDrop=19*tap; s.pitch=.55*sin(a)
        scale(.9+.04*tap,.87-.03*tap)
        s.back=pop(drop,0,40+74*fall,0,.77*hold(f,.003,.28,.5,.644))
        for(let j=0;j<2;j++){
          const v=lim(ripple*1.33-.31*j)
          s.back+=fade(group(ring(0,0,15+75*v,10),0,114,0,1,.28),sin(PI*v))
        }
        aim(0,9)
      }
      break
    }
    case 'nyx': {
      s.extra=false
      if(error) {
        const f=ease(u,.165,.67)
        s.eclipse=.92-.5*pinch
        s.r=13*pinch-7*p(.62,.069)
        s.front=star(53+64*sin(PI*f),-47+142*f-18*sin(PI*f),18*(1-ease(u,.55,.71)),c,115*f)
          +star(53,-47,18*ease(u,.779,.958),c,0)
        aim(7*pinch,5*pinch)
      } else if(done) {
        s.eclipse=.94-.52*press+.05*lift
        s.y=6*press-8*lift
        s.front=star(52+24*lift,-46-56*lift,18+13*lift-12*press,c,90*ease(u,.17,.7))
        s.front+=star(112,-50,10*p(.5,.09),c,16)
      } else {
        // A small star traverses the bite, then hides behind the full moon.
        const h=pulse(a)
        s.eclipse=.98-.89*h
        s.back=star(57+66*sin(a),-47-63*sin(a)+33*h,18+3*cos(2*a),c,180*u)
        s.gaze=0; aim(3*sin(a),0)
      }
      break
    }
    case 'hestia': {
      if(error){
        s.drive=-1.45*pinch+.67*p(.72,.067); s.pitch=-1.72*pinch
        s.y=19*pinch; scale(1+.1*pinch,1-.235*pinch)
        s.front=fade(line('M-122 -78q27 -22 55 -1t51 -2',8,c)+line('M-136 -59q22 -13 38 -6',7,c),pinch)
      } else if(done){
        s.drive=1.29*lift-.73*press; s.pitch=sin(3*a)*lift
        scale(1+.09*press-.045*lift,1-.105*press+.13*lift); s.y=-6*lift
        for(const j of sides){
          const f=lim((u-.19-.058*j)/.508)
          s.back+=pop(drop,j*(58+21*sin(PI*f)), -44-88*f,22*j,.83*sin(PI*f))
        }
      } else {
        s.drive=.84*sin(3*a); s.pitch=sin(2*a+.3)
        scale(.93+.033*cos(3*a),.93+.051*sin(3*a))
        for (const j of sides){
          const f=mod(2*u+(j<0?.5:0))
          s.back+=pop(drop,j*(69+37*sin(PI*f)),-144*f+30,32*j*cos(f*PI),.77*sin(PI*f))
        }
        aim(4*s.pitch,-3*s.drive)
      }
      break
    }
    case 'psyche': {
      if (error) {
        s.fold=(lag,side)=>lim(.07+(side<0?.91:.27)*window(.09,.227+lag*.08,.56,.83))
        s.r=-22*pinch+7*p(.708,.07); s.x=-13*pinch; s.y=19*pinch
        s.pitch=-.5*pinch
      } else if (done) {
        const tuck=window(.05,.145,.22,.30)
        const flight=window(.23,.32,.59,.69)
        const launch=window(.07,.18,.29,.39)
        const phase=T*ease(u,.255,.714)
        s.fold=(lag,side)=>{
          const beat=.5+.5*sin(phase-1.05*lag+.58*side)
          return lim(.12+.78*tuck+flight*(-.093+.39*beat))
        }
        s.x=19*flight*sin(phase)
        s.y=-16*launch+11*flight*cos(phase+.35)+7*settle
        s.r=10*flight*sin(phase+.52)+4*launch-4*settle
        s.joy=j=>window(.09,.20+(j>0?.025:0),.70,.82)
      } else {
        // Pollination. The wing on the inside of the turn folds first.
        s.pitch=sin(a); s.fold=(lag,side)=>.08+.74*pulse(4*a-lag+.7*side*sin(a))
        s.x=29*sin(a); s.y=14*sin(2*a); s.r=12*cos(a); scale(.86)
        for(const j of sides){
          const b=2*a+j
          s.back+=dot(j*119,44+12*cos(b),7+4*sin(b),c)+dot(j*100,66,5,c)
        }
        aim(8*cos(a),2)
      }
      break
    }
    case 'eros': {
      if(error) {
        s.beat=lag=>-1.2*window(.09,.175+lag,.443+lag,.69)+1.24*p(.29+lag*2,.042)
        s.r=-12*pinch+9*p(.366,.039)
        s.y=11*pinch
        s.front=fade(line('M-26 -96l10 -21 14 9 15 -20',8,c),pinch)
      } else if(done) {
        s.beat=lag=>1.65*p(.308+lag,.084)+1.13*p(.522+lag,.089)-.62*press
        s.y=-10*lift
        for (const j of sides) {
          const f=lim((u-.216-.097*j)/.51)
          s.back+=pop(heart,j*(91+43*f),-63-65*f,16*j,1.1*sin(PI*f))
        }
      } else {
        // A live pulse travels across the bottom, with a second, smaller beat.
        const v=mod(2*u), b=peak(v,.422,.045)+.56*peak(v,.577,.061)
        s.beat=lag=>1.25*peak(v,.422+lag,.085)+.55*peak(v,.577+lag,.079)
        s.y=-14-7*b; scale(.89)
        const points=[]
        for(let j=0;j<=32;j++){
          const z=j/32, h=peak(z,v,.054)-.48*peak(z,v-.086,.055)
          points.push(pt(-93+186*z,105-32*h*sin(PI*z)))
        }
        s.back=line('M'+points.join('L'),8,c)
        aim(11*sin(a),3+3*b)
      }
      break
    }
    case 'persephone': {
      if(error) {
        s.bloom=j=>.94-(j===0?.9:.58)*window(.05+j*.033,.22+j*.033,.57,.863)
        s.r=21*pinch; s.y=12*pinch
        const f=ease(u,.21,.76)
        s.back=pop(leaf,56+68*sin(PI*f*.72),-85+170*f,166*f,sin(PI*f))
      } else if(done) {
        s.bloom=j=>lim(1-window(.021,.137,.162+j*.041,.36+j*.039))
        s.body=72*ease(u,.169,.726); scale(1-.13*press+.09*lift)
        for(let j=0;j<5;j++){
          const v=lim((u-.29-.024*j)/.384), b=T*j/5-1.7+.56*v
          s.back+=pop(leaf,127*cos(b),127*sin(b),b*180/PI+42,.82*sin(PI*v))
        }
      } else {
        s.bloom=j=>.15+.85*pulse(a-T*(j-u)/5)**2
        s.body=-72*u
        aim(6*cos(a),6*sin(a))
      }
      break
    }
    case 'atlas': {
      // Only Atlas has a real satellite. The near and far limbs keep their
      // own depth ordering while the plane of the orbit changes.
      if(error) {
        s.satellite=-.63+1.67*pinch-.58*p(.34,.071)+.42*p(.482,.063)
        s.inclination=-17+36*pinch
        s.depth=49+31*pinch
        s.y=9*pinch; aim(3,7*pinch)
      } else if(done) {
        s.satellite=-.63+T*ease(u,.09,.789)
        s.inclination=-17-19*lift+11*settle
        s.depth=51+20*lift
        s.y=7*press-17*lift
        for(const j of sides)s.back+=star(j*104,-79+10*j,14*p(.34+j*.091,.102),c,84*u)
      } else {
        s.satellite=2*a-.63
        s.inclination=27*sin(a)-8
        s.depth=50+16*cos(a)
        aim(10*cos(s.satellite),3*sin(s.satellite))
      }
      break
    }
    case 'chronos': {
      if(error) {
        // Sand stops in the throat and backs up, then drops as one.
        s.flow=.08+.49*window(.07,.252,.36,.537)+.18*window(.351,.495,.59,.782)
        s.r=17*p(.31,.073)-16*p(.469,.079)+8*p(.621,.066)
        s.eyeScale=.94
      } else if (done) {
        // Transfer the weight through the neck, then turn once by 180°.
        // Opposite fills make the two endpoint silhouettes identical.
        const pour=ease(u,.053,.402), turn=ease(u,.416,.78)
        const thud=p(.39,.064), swing=p(.611,.112), stop=p(.776,.057)
        s.flow=.025+.95*pour
        s.flip=turn-.052*thud+.044*stop-.013*p(.861,.053)
        s.y=10*thud-14*swing+6*stop
        scale(1+.10*thud+.059*stop,1-.118*thud-.066*stop)
        s.joy=()=>window(.248,.376,.715,.846)
        s.eyeScale=1-.13*p(.229,.062)
        s.levelEyes=true
      } else {
        s.flow=ease(u,.05,.74)
        s.flip=ease(u,.766,.995)
        s.eyeScale=.93
        for(const j of sides){
          const v=mod(3*u+.25*j)
          s.front+=dot(j*(51-11*sin(PI*v)),-29+58*v,7*sin(PI*v),c)
        }
      }
      break
    }
    case 'asteria': {
      if(error) {
        s.reach=j=>j===1?-40*pinch:j===3?9*pinch:-12*pinch
        s.body=23*pinch+12*p(.532,.075)
        s.x=-9*pinch
        s.front=star(112,-6+48*pinch,15*pinch,c,90*pinch)
      } else if(done) {
        s.reach=j=>21*p(.284+.041*j,.083)-18*press
        s.body=90*ease(u,.217,.7)
        for(let j=0;j<4;j++){
          const b=j*PI/2+.53+.51*u
          s.front+=star(122*cos(b),122*sin(b),17*p(.3+.073*j,.1),c,92*u)
        }
      } else {
        // The long corner locks on to one compass point at a time.
        const v=mod(4*u)
        s.body=90*(Math.floor(4*u)+ease(v,.13,.71))
        s.reach=j=>j===0?25*peak(v,.365,.24):j===2?-11*peak(v,.365,.24):0
        for(let j=0;j<4;j++){
          const point=j*PI*.5
          s.back+=dot(136*cos(point),136*sin(point),5+5*peak(u,j/4,.082),c)
        }
        aim(8*cos(a-1.57),7*sin(a-1.57))
      }
      break
    }
    case 'thetis': {
      if(error) {
        s.tail=3*a+1.8*sin(2*a)
        s.x=25*pinch-9*p(.177,.07); s.r=-13*pinch; scale(1-.16*pinch,1+.09*pinch)
        const v=ease(u,.078,.412)
        s.back=fade(ring(-111,1-10*v,9+23*v,8),window(.046,.143,.26,.4))
        for(const j of sides)s.back+=fade(stroke(-115,-9+j*36,-7,j*13),p(.389,.071))
      } else if(done) {
        const v=ease(u,.14,.75)
        s.tail=4*a; s.drive=lift
        s.x=16*sin(T*v); s.y=7*press-39*sin(PI*v); s.r=24*sin(T*v)
        for(const j of sides){
          const b=lim((u-.44-.063*j)/.4)
          s.back+=pop(drop,j*(53+55*b),64-39*sin(PI*b),24*j,.78*sin(PI*b))
        }
      } else {
        s.tail=5*a; s.drive=pulse(3*a); s.x=8-18*cos(2*a); s.y=16*sin(2*a)
        s.r=7*cos(2*a); scale(.868)
        for(let j=0;j<3;j++){
          const v=mod(2*u+j/3)
          s.back+=ring(-151+69*v,-42+43*v+12*sin(2*a),13*sin(PI*v),6)
        }
        aim(-9,2*sin(2*a))
      }
      break
    }
    case 'callisto': {
      if(error) {
        s.ear=j=>-1.73*window(.061+.04*j,.19+.04*j,.58,.791)+.48*p(.754+.043*j,.069)
        s.y=11*pinch; s.r=8*pinch; aim(0,9*pinch)
        scale(1+.06*pinch,1-.1*pinch)
      } else if (done) {
        const peek=p(.255,.125),nod=p(.59,.12),release=p(.735,.115)
        s.ear=j=>{
          const offset=j>0?.067:0
          return 1.9*p(.335+offset,.074)-.58*p(.405+offset,.072)+.52*p(.535+offset*.65,.082)
        }
        const first=p(.335,.105),second=p(.402,.105)
        s.x=6*(first-second)
        s.y=-12*peek+10*nod-4*release
        s.r=7*first-5*second+6*nod-3*release
        aim(5*(first-second),-3*peek)
        s.joy=j=>window(.10,.22+(j>0?.035:0),.72,.84)
      } else {
        const sweep=sin(a),dip=1-cos(2*a)
        s.drive=.22+.78*(.5+.5*sin(a-.7))
        s.pitch=.24*sin(a+.16)
        s.ear=j=>1.1*sin(a-.95*j)+.18*sin(2*a-j)
        s.x=17*sweep
        s.y=5*dip
        s.r=13*sweep
        aim(12*sin(a+.2),-3*cos(a-.14))
      }
      break
    }
    case 'dionysus': {
      if(error) {
        s.grape=k=>-1.62*window(.02+.061*k,.217+.058*k,.47+.068*k,.772+.054*k)
        s.r=-14*pinch; s.y=7*pinch
        s.x=9*p(.26,.09)-9*p(.5,.08)
      } else if (done) {
        const squeeze=window(.055,.16,.24,.33)
        const rebound=p(.535,.125),release=p(.725,.12)
        s.grape=k=>-1.20*squeeze
          +2.65*p(.302+.059*k,.076)-.93*p(.414+.047*k,.075)
          +1.48*p(.535+.032*k,.083)-.55*p(.664+.022*k,.086)
        s.y=5*squeeze-12*rebound+5*release
        s.r=5*p(.36,.11)-6*rebound+2*release
        s.joy=j=>window(.12,.24+(j>0?.03:0),.70,.82)
      } else {
        s.grape=k=>1.12*sin(3*a-1.56*k)
        s.y=6*sin(3*a); s.r=6*sin(a)
        for (const j of sides){
          const v=mod(2*u+(j<0?.5:0))
          s.back+=dot(j*(70+34*sin(PI*v)),-63+156*v,11*sin(PI*v),c)
        }
        aim(5*sin(a),6*cos(3*a))
      }
      break
    }
    case 'gaia': {
      if(error) {
        s.sprout=lag=>.89-1.53*window(.09+lag,.317+lag,.476+lag,.84+lag)
        s.pitch=2.54*pinch
        s.y=9*pinch; s.r=11*pinch; aim(4,6*pinch)
      } else if(done) {
        s.sprout=lag=>.97-.95*press+.37*p(.333+lag*2,.09)-.16*settle
        s.y=9*press-13*lift; s.pitch=1.6*lift-1.14*settle
        s.back=pop(leaf,-93,-91,-80,1.15*p(.48,.123))+pop(leaf,99,-96,22,.9*p(.374,.12))
      } else {
        const turn=sin(a-.35)
        s.sprout=lag=>.55+.50*sin(a-65*lag+.26)
        s.pitch=.92*sin(a-.44)
        s.r=8*turn
        s.x=11*turn
        s.y=8*sin(2*a-.3)
        aim(-9*sin(a-.2),-5-2*cos(a))
      }
      break
    }
    case 'zeus': {
      if(error) {
        const snap=p(.252,.034)+.61*p(.436,.033)-.33*p(.543,.058)
        s.charge=1.28*pinch-1.41*snap
        s.x=-15*pinch+14*snap; s.y=11*pinch-14*snap; s.r=-12*pinch
        for (const j of sides){
          s.back+=fade(stroke(75*j,-97*j,12*j,-19*j,9),pinch)
        }
      } else if (done) {
        const mark=window(.143,.34,.566,.813), snap=p(.293,.058), release=p(.761,.063)
        s.check=mark
        s.charge=1.36*p(.131,.069)-.88*release+.23*p(.84,.048)
        s.r=-10*p(.139,.071)+6*snap-3*release
        s.x=-8*p(.131,.065)+9*snap
        s.y=8*p(.131,.065)-5*snap
        scale(1+.095*snap,1+.078*snap)
        aim(-22*mark,23*mark)
        s.joy=j=>window(.166+.018*j,.301+.018*j,.56,.72)
      } else {
        // Two alternating currents travel along the outside of the bolt.
        // Its two tips compress and fire with the passing charge.
        const cycle=mod(2*u)
        const bolt=peak(cycle,.482,.068)+.56*peak(cycle,.832,.046)
        const store=hold(cycle,.014,.292,.325,.487)
        s.charge=1.26*store-.95*bolt
        s.r=7*sin(2*a)-6*bolt
        s.pitch=2*sin(a)
        s.x=6*cos(a)+5*bolt; s.y=-4*bolt-4*cos(a)
        for (const side of sides) {
          const v=mod(cycle+(side<0?.5:0))
          const run=ease(v,.033,.965), size=hold(v,.012,.216,.72,.965)
          const spark=line('M-19 25L-2 -3L4 4L20 -25',11,c)
          s.back+=fade(pop(spark,side*(113-90*run),side*(19+92*run),4*sin(T*v),size),ease(size,0,.62))
        }
        aim(8*sin(2*a),-6*sin(2*a))
      }
      break
    }
    case 'ariadne': {
      if(error) {
        s.loose=.49+.35*pinch
        s.tug=1.7*p(.303,.072)-1.21*p(.406,.06)+.7*p(.521,.064)
        s.thread=(x,y,b)=>fade(group(line('M0 0C21 36 -42 29 -29 -7C-21 -31 16 -22 17 19',12,c),
          x,y,b*180/PI,pinch),pinch)
      } else if (done) {
        // Take the free end to the crown and tie a bow, one loop at a
        // time. Wind it back in reverse order with a slight tug.
        const tie=window(.027,.255,.703,.937)
        s.loose=.47+.259*tie
        s.y=16*tie
        s.r=-9*p(.205,.084)+8*p(.425,.089)-5*p(.673,.081)
        s.tug=-.47*p(.602,.063)+.26*p(.696,.044)
        s.thread=(x,y)=>{
          let bow=''
          for (const j of sides) {
            const k=window(.263+.074*j,.422+.074*j,.592-.058*j,.755-.058*j)
            if(k>0)bow+=group(line('M0 0C6 -47 74 -65 70 -29C67 0 30 -10 0 0',16,c),
              x,y,-6*j*p(.55,.101),j*k,k)
          }
          return bow+dot(x,y,15+5*tie,c)
        }
        s.joy=j=>window(.242+.056*j,.398+.056*j,.59,.778)
      } else {
        // As the ball rolls, continue the actual last tangent into a
        // loose loop. A travelling bend carries the end of the yarn.
        const wind=.5-.5*cos(a), bearing=1.1+.32*sin(a)
        s.loose=.18+.67*wind
        s.tug=.58*sin(3*a)
        scale(.84); s.y=-24+4*cos(2*a); s.x=14+24*sin(a)
        s.thread=(x,y,b)=>{
          s.body=(bearing-b)*180/PI
          const radius=Math.hypot(x,y)*s.sx
          const X=s.x+radius*cos(bearing), Y=s.y+radius*sin(bearing)
          const roll=sin(a-.65), loop=-22+20*roll
          const tail=-108+13*roll, end=93+17*sin(2*a)
          const d='M'+pt(X,Y)+'C'+pt(X-27*sin(bearing),Y+27*cos(bearing))+
            ' '+pt(loop+23,137)+' '+pt(loop-12,106)+
            'C'+pt(loop-47,75)+' '+pt(loop+19,47)+' '+pt(loop+21,86)+
            'S'+pt(tail+21,132)+' '+pt(tail,end)
          s.back=line(d,16,c)+dot(tail,end,9,c)
          return ''
        }
        aim(-8*sin(a),8)
      }
      break
    }
    case 'orpheus': {
      if(error) {
        s.flag=-1.72*pinch+.87*p(.589,.047)
        s.r=18*pinch-10*p(.503,.071)
        const v=ease(u,.165,.742)
        s.front=pop(note,83+30*sin(PI*v),-38+121*v,102*v,.82*sin(PI*v))
      } else if(done) {
        s.flag=1.1*p(.315,.062)-.79*p(.476,.063)+.89*p(.621,.056)
        s.y=-26*lift-11*p(.638,.07); s.r=-13*lift+12*settle
        for (const j of sides){
          const f=lim((u-.191-.088*j)/.545)
          s.back+=pop(note,j*(70+38*f),-27-68*f-26*sin(PI*f),19*j,sin(PI*f))
        }
      } else {
        // A pendulum on the note head pulls the flag a fraction of a
        // beat late. Each reversal sends a note up the opposite side.
        const beat=mod(4*u)
        const hit=peak(beat,.21,.137)
        s.drive=.56*hit
        s.flag=1.25*sin(2*a-.85)+.61*sin(4*a-.6)
        s.r=16*sin(2*a)+4*sin(4*a)
        s.x=12*sin(2*a); s.y=5*cos(4*a)+8*hit
        scale(.94+.044*hit,.94-.056*hit)
        for(let j=0;j<2;j++){
          const v=mod(2*u-.027-j*.5), side=j?1:-1
          const x=side*(92+18*sin(PI*v))+6*sin(T*v)
          const size=1.12*hold(v,.028,.267,.624,.991)
          s.back+=fade(pop(note,x,49-167*v,side*(23-40*v),size),ease(size,0,.74))
        }
        aim(5*sin(2*a),-4*hit)
      }
      break
    }
    default: throw Error('Missing motion for '+name)
    }

    const f=make(i,c,s.q,false,s.drive,s.pitch,0,16.5,mode,s)
    let eyes, angle=s.gaze, size=f.es*s.eyeScale
    if (s.joy) {
      eyes=idleEyes(i,0,0,f.fullness,s.joy)
      angle=f.ea
    } else if (done) {
      const delay = { orpheus:.05, eros:.045, persephone:-.03, gaia:.025, thetis:-.04 }[name] || 0
      const wink = name==='asteria'
      const joy=window(.1,.185,.656,.77)
      eyes = joy === 0 ? idleEyes(i,0,0,f.fullness) : sides.map(j=>{
        const d=delay*j
        const k=window(.1,.245+d,.53+d,.77)*(wink && j<0 ? .13 : 1)
        const x=23*j, h=10*(1-k), span=14*k, raise=-19*k
        const y=k*3+j*delay*80*k
        return line('M'+pt(x-span+2*(1-k),y-h)+'Q'+pt(x,y+raise)+' '+
          pt(x+span-2*(1-k),y+h),21-10*k,white)
      }).join('')
      angle=f.ea
    } else if (error) {
      // A fading flame, wilted leaf or drooping ear loses its energy. A
      // jammed crown or broken pulse instead clenches on impact.
      const wilt = ['hestia','persephone','callisto','gaia','dionysus'].includes(name)
      const startled = ['iris','nyx','atlas','ariadne','orpheus'].includes(name)
      const squeeze = pinch * (.84+.16*cos(2*a))
      eyes = sides.map(j => {
        if (wilt) {
          const x=j*24, d=13*pinch - 4*j*(1-pinch), h=12*(1-pinch)
          return line('M'+pt(x-d,-h+4*j*pinch)+'Q'+pt(x,11*pinch)+' '+
            pt(x+d,h-4*j*pinch),19-8*pinch,white)
        }
        if (startled) {
          const x=j*22, h=11+pinch*(j<0?-8:1)
          return line('M'+pt(x+7*j,-h)+'L'+pt(x-7*j,h),18-3*pinch,white)
        }
        const x=j*(30+3*squeeze), y=12-2*squeeze
        const apex=j*(24-11*squeeze)
        return line('M'+pt(x,-y)+'Q'+pt(apex, -2)+' '+pt(apex,0)
          +'Q'+pt(apex,2)+' '+pt(x-13*j*(1-squeeze),y),16-5*squeeze,white)
      }).join('')
      angle=0
    } else {
      eyes = name === 'nyx' ? idleEyes(i,p(.855,.02),0,f.fullness)
        : face(0,0,0,21,39-25*p(.855,.02),23,0)
    }
    const gaze=group(eyes,f.ex+s.eyeX,f.ey+s.eyeY,angle,size/(s.levelEyes?s.sx:1),size/(s.levelEyes?s.sy:1))
    const body=group(f.body+(s.extra?f.extra:''),0,0,s.body)
    return s.back+group(body+gaze,s.x,s.y,s.r,s.sx,s.sy)+s.front
  }
  return action
}
