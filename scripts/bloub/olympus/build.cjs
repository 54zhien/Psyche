// Compile the approved procedural portraits once. The iOS app reads only
// this data asset, with no SVG parser, JS clock or per-size sprite sheets.
'use strict'
const fs = require('node:fs')
const path = require('node:path')
const {deflateRawSync} = require('node:zlib')
const svgpath = require('svgpath')
const transform = require('svgpath/lib/transform_parse')
const {cast, modes, render, duration} = require('./poses.cjs')
const ink = '#7566D9'
const output = path.resolve(__dirname, '../../../src/ios/Assets.xcassets/OlympusMotion.dataset/OlympusMotion.bin')
const catalog = {}
const chunks = []
let position = 0

function paint(value) {
  // Store a role, never a fixed accent that could survive a change of ink.
  if (value.toUpperCase() === ink) return 0
  if (['white', '#fff', '#ffffff'].includes(value.toLowerCase())) return 1
  if (value === 'transparent') return 2
  throw Error('Unknown portrait paint: ' + value)
}

function roundedRect(attrs) {
  const {x, y, width: w, height: h, rx} = Object.fromEntries(
    ['x', 'y', 'width', 'height', 'rx'].map(k => [k, Number(attrs[k] || 0)]))
  const r = Math.min(w / 2, h / 2, rx), d = r * (1 - 0.5522847498)
  const a = x + w, b = y + h
  return [
    ['M', x + r, y], ['L', a - r, y], ['C', a - d, y, a, y + d, a, y + r],
    ['L', a, b - r], ['C', a, b - d, a - d, b, a - r, b],
    ['L', x + r, b], ['C', x + d, b, x, b - d, x, b - r],
    ['L', x, y + r], ['C', x, y + d, x + d, y, x + r, y], ['Z']
  ]
}

function segments(tag, attrs) {
  if (tag === 'rect') return roundedRect(attrs)
  if (tag === 'circle') {
    const x = +attrs.cx, y = +attrs.cy, r = +attrs.r
    // An ellipse is represented by its centre and two axis endpoints.
    return [['E', x, y, x + r, y, x, y + r]]
  }
  if (tag !== 'path') throw Error('Unknown element ' + tag)
  const p = svgpath(attrs.d).abs().unshort().unarc()
  if (p.err) throw Error(p.err)
  p.iterate(([verb, n], i, x, y) => {
    if (verb === 'H') return [['L', n, y]]
    if (verb === 'V') return [['L', x, n]]
  })
  return p.segments
}

// The studio emits only groups, paths, circles and rounded rectangles.
// Flatten their transforms into the common, centred 316-unit viewBox.
function frame(svg, ms) {
  const stack = [{transform: '', opacity: 1, fill: ink}]
  const program = [], values = []
  const opcodes = {M: 0, L: 1, C: 2, Q: 3, Z: 4, E: 5}
  for (const [, close, tag, raw] of svg.matchAll(/<(\/?)(\w+)\b([^>]*)>/g)) {
    if (close) {
      if (tag === 'g') stack.pop()
      continue
    }
    const attrs = Object.fromEntries(Array.from(raw.matchAll(/([\w:-]+)="([^"]*)"/g), m => [m[1], m[2]]))
    const parent = stack.at(-1)
    const group = {
      transform: parent.transform + ' ' + (attrs.transform || ''),
      opacity: parent.opacity * (attrs.opacity ?? 1),
      fill: attrs.fill || parent.fill
    }
    if (tag === 'g') { stack.push(group); continue }
    const matrix = transform(group.transform.trim())
    const [a, b, c, d] = matrix.toArray()
    const width = attrs.stroke ? Number(attrs['stroke-width']) * Math.sqrt(Math.abs(a*d - b*c)) : 0
    const parts = segments(tag, attrs)
    if (attrs.stroke && group.fill !== 'none') throw Error('Combined paint not supported')
    program.push(paint(attrs.stroke || group.fill), parts.length)
    values.push(Math.round(1024 * group.opacity), Math.round(64 * width))
    for (const [verb, ...xy] of parts) {
      const code = opcodes[verb.toUpperCase()]
      if (code == null) throw Error('Unknown path command ' + verb)
      program.push(code)
      for (let i = 0; i < xy.length; i += 2) {
        const [x, y] = matrix.calc(xy[i], xy[i + 1])
        values.push(Math.round(64 * x), Math.round(64 * y))
      }
    }
  }
  if (!values.length || stack.length !== 1 || values.some(v => !Number.isInteger(v) || Math.abs(v) > 32767))
    throw Error('Invalid frame at ' + ms)
  return {ms, program, signature: program.join(','), values}
}

// Keep extra keys for quick blinks, curls and changes in direction. The
// maximum error of a linear span is 18/64 of a viewBox unit or 18/1024 alpha.
function simplify(frames) {
  if (frames.length < 3) return frames
  const keep = new Set([0, frames.length - 1])
  function split(l, r) {
    const a = frames[l], b = frames[r]
    let worst = 18, index = -1
    for (let i = l + 1; i < r; i++) {
      const {ms, values} = frames[i], f = (ms - a.ms) / (b.ms - a.ms)
      for (let j = 0; j < values.length; j++) {
        const e = Math.abs(values[j] - a.values[j] - f * (b.values[j] - a.values[j]))
        if (e > worst) { worst = e; index = i }
      }
    }
    if (index < 0) return
    keep.add(index)
    split(l, index)
    split(index, r)
  }
  split(0, frames.length - 1)
  return frames.filter((_, i) => keep.has(i))
}

// Keep the loop entry used by OlympusMotion.parts, even when simplification
// would remove it. Spread the settled dots' sub-unit drift over the full loop.
function thinkingKeys(run) {
  const pivot = run.findIndex(key => key.ms === 1200)
  if (pivot < 0) throw Error('Expected one continuous three-dot loop after 1.2 s')
  const loop = run.slice(pivot), first = loop[0], last = loop.at(-1)
  const drift = last.values.map((value, j) => first.values[j] - value)
  for (const key of loop.slice(1)) {
    const phase = (key.ms - first.ms) / (last.ms - first.ms)
    const weight = phase * phase * (3 - 2 * phase)
    key.values = key.values.map((value, j) => value + Math.round(drift[j] * weight))
  }
  return simplify(run.slice(0, pivot + 1)).slice(0, -1).concat(simplify(loop))
}

// One drawing program per run of compatible paths. Each run contains
// 16-bit words. The clip index uses byte offsets. Coordinates and widths use signed 1/64-unit fixed point.
function encodeRun(frames) {
  const {program, values} = frames[0]
  const words = 3 + program.length + frames.length * (1 + values.length)
  const chunk = Buffer.allocUnsafe(words * 2)
  let p = 0
  for (const n of [program.length, values.length, frames.length, ...program])
    p = chunk.writeUInt16LE(n, p)
  let previous
  for (const {ms, values} of frames) {
    p = chunk.writeUInt16LE(ms, p)
    // Neighbouring keyframes mostly differ by sub-unit displacements.
    for (let i = 0; i < values.length; i++)
      p = chunk.writeUInt16LE((values[i] - (previous ? previous[i] : 0)) & 65535, p)
    previous = values
  }
  return chunk
}

function clip(id, mode) {
  const seconds = duration(id, mode), samples = Math.round(seconds * 60)
  const start = position, runs = []
  let run = []
  for (let i = 0; i <= samples; i++) {
    const t = seconds * i / samples
    const key = frame(render(id, mode, Math.min(t, seconds - 1e-6), true), Math.round(t * 1000))
    // Matching opcodes alone do not guarantee matching points. When a
    // contour changes its starting vertex (e.g. the inverted hourglass),
    // lerping the two identical silhouettes can collapse it to a point.
    // Split BEFORE simplifying: this bound applies only to adjacent 60 Hz
    // samples, never to legitimate long spans between compressed keys.
    const previous = run.at(-1)
    if (previous && (previous.signature !== key.signature ||
        key.values.some((v, j) => Math.abs(v - previous.values[j]) > 64 * 40))) {
      runs.push(encodeRun(simplify(run)))
      run = []
    }
    run.push(key)
  }
  runs.push(encodeRun(mode === 'thinking' ? thinkingKeys(run) : simplify(run)))
  const bytes = Buffer.concat(runs)
  const compressed = deflateRawSync(bytes, {level: 9})
  chunks.push(compressed)
  position += compressed.length
  return {seconds, start, length: compressed.length, words: bytes.length / 2}
}

for (const [id, name, , , color] of cast) {
  const clips = {}, before = position
  for (const [mode] of modes) clips[mode] = clip(id, mode)
  catalog[id] = {name, color, clips}
  console.log(id, Math.round((position - before) / 1024), 'KiB')
}
const index = Buffer.from(JSON.stringify({catalog}))
const header = Buffer.alloc(4 + index.length + index.length % 2, 32)
header.writeUInt32LE(header.length, 0)
index.copy(header, 4)
fs.writeFileSync(output, Buffer.concat([header, ...chunks]))
console.log(cast.length * modes.length, 'clips exported to', output)
