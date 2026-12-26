'use strict';

// Offline compiler for the approved 20-avatar Bloub Olympus animation set.
// The source is repository-local, and the shared eye geometry comes from the
// same BloubFlatCore.swift used by the app. No preview page or network access
// is used at runtime.
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..', '..', '..');
const flatCorePath = path.join(root, 'src', 'ios', 'Agent', 'Bots', 'BloubFlatCore.swift');
const flatCoreSwift = fs.readFileSync(flatCorePath, 'utf8');
const flatCoreMatch = flatCoreSwift.match(/static let script = #"""([\s\S]*?)"""#/);
if (!flatCoreMatch) throw new Error('Unable to read PsycheFlat from BloubFlatCore.swift');

// These four source expressions are the same defaults used in the 20-avatar
// preview. Resolve them from PsycheFlat so this module does not fork its eye
// matrices or embed another copy of the Bloub rendering core.
const PsycheFlat = vm.runInNewContext(flatCoreMatch[1] + '\nPsycheFlat', {}, { filename: flatCorePath });
const flatEyes = [
  ['circle', 'attentive'],
  ['droplet', 'neutral'],
  ['jellyfish', 'curious'],
  ['octopus', 'attentive'],
].map(([shape, expression]) =>
  JSON.parse(PsycheFlat.create(shape, expression, 'idle')(-1, shape, expression, 'idle')).eyes
);

module.exports = require('./poses-engine.cjs')(PsycheFlat, flatEyes);
