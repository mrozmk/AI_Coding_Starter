// Test-only race injector for history-intake.test.mjs, loaded with `node --import`: on the first *.jsonl
// read it acts like a sync starting between the row read and the re-check — RACE=lock creates the host
// lock, RACE=manifest rewrites the partition manifest. The production CLI never loads this file.
import fs from 'node:fs';
import path from 'node:path';
import { syncBuiltinESMExports } from 'node:module';

const original = fs.readFileSync;
let fired = false;
fs.readFileSync = function readFileSync(p, ...rest) {
  if (!fired && typeof p === 'string' && p.endsWith('.jsonl')) {
    fired = true;
    const part = path.dirname(path.dirname(p));
    if (process.env.RACE === 'lock') fs.mkdirSync(path.join(path.dirname(part), '.lock'));
    if (process.env.RACE === 'manifest') fs.appendFileSync(path.join(part, 'manifest.json'), ' ');
  }
  return original.call(this, p, ...rest);
};
// The named `readFileSync` imports of the libraries see the wrapper only after this.
syncBuiltinESMExports();
