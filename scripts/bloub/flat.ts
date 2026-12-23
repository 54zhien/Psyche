// Only the platform-independent Flat engine is linked. Times are seconds.
import { BotEngine, BODY_RADIUS, HALF_VIEWBOX, SHAPES, EXPRESSIONS, STATES, POSES, type StateId } from 'bloub-core'

export const catalog = {
  shapes: SHAPES.map(s => s.id), expressions: EXPRESSIONS.map(e => e.id),
  states: STATES.map(s => s.id), radius: BODY_RADIUS, halfViewBox: HALF_VIEWBOX,
}

// Convert Bloub's positive, short elliptical SVG arc segments to cubic paths.
// The other paths emitted by the engine are cubic contours or linear polygons.
function orbit(path: string) {
  const segments: number[][] = []
  let x = 0, y = 0
  for (const match of path.matchAll(/([MA])([^MA]+)/g)) {
    const v = match[2].trim().split(/[ ,]+/).map(Number)
    if (match[1] === 'M') {
      segments.push(v)
      ;[x, y] = v
      continue
    }
    const [rx, ry, angle, , , endX, endY] = v
    const c = Math.cos(angle*Math.PI/180), s = Math.sin(angle*Math.PI/180)
    const dx = endX - x, dy = endY - y
    const u = (dx*c + dy*s) / rx, w = (-dx*s + dy*c) / ry
    const r = Math.min(1, Math.hypot(u,w)/2)
    if (!r) continue
    const k = Math.sqrt(1-r*r)/(2*r)
    const ax = -u/2+w*k, ay = -w/2-u*k
    const t = 4/3 * Math.tan(Math.asin(r)/2)
    const tx = (a:number,b:number) => t * (-rx*c*b-ry*s*a)
    const ty = (a:number,b:number) => t * (-rx*s*b+ry*c*a)
    segments.push([x+tx(ax,ay),y+ty(ax,ay),endX-tx(ax+u,ay+w),endY-ty(ax+u,ay+w),endX,endY])
    x=endX
    y=endY
  }
  return segments
}

function points(path:string) {
  return path.slice(1, -1).split(/[CL ]/).map(Number)
}

export function create(shape:string, expression:string, state:StateId) {
  const radii = (key:string) => SHAPES.find(s => s.id === key)!.radii
  const face = (key:string) => EXPRESSIONS.find(e => e.id === key)!
  const engine = new BotEngine(BODY_RADIUS, state, radii(shape), face(expression))
  return (now:number, nextShape:string, nextFace:string, nextState:StateId) => {
    if (now < 0) now = POSES[nextState]
    if (state !== nextState) engine.setState(state=nextState, now)
    if (shape !== nextShape) engine.setShape(radii(shape=nextShape), now)
    if (expression !== nextFace) engine.setExpression(face(expression=nextFace), now)
    const f = engine.sample(now)
    return JSON.stringify({
      body: points(f.bodyPath), bodyAlpha:f.bodyAlpha, notch:f.notch, notif:f.notif,
      eyes:f.eyes.map(({coefficients,w,h,alpha})=>({coefficients,w,h,alpha})),
      dotsBehind:f.dotsBehind,
      dots:f.dots.map(({d,...dot})=> d ? {...dot, polygon:points(d)} : dot),
      arcs:f.arcs.map(({back,front,...arc})=>({...arc, back:orbit(back), front:orbit(front)})),
    })
  }
}
