#!/usr/bin/env node
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';

const root = resolve(process.argv[2] ?? '.');
const dir = join(root, '.agents', 'decisions');

if (!existsSync(dir)) {
  console.log(`decision ledger: no ${dir}, nothing to check`);
  process.exit(0);
}

const errors = [];
const unenforced = [];
let enforced = 0;

for (const file of readdirSync(dir).filter((name) => name.endsWith('.md') && name !== 'README.md').sort()) {
  const entries = readFileSync(join(dir, file), 'utf8').split(/^## /m).slice(1);
  for (const entry of entries) {
    const where = `${file}: ${entry.split('\n', 1)[0].trim()}`;
    const line = entry.match(/^- Enforced by:(.*)$/m);
    if (!line) {
      errors.push(`${where}: missing "- Enforced by:" line`);
      continue;
    }
    const value = line[1].trim().replace(/^`(unenforced)`$/, '$1');
    if (value === 'unenforced') {
      unenforced.push(where);
      continue;
    }
    const paths = [...value.matchAll(/`([^`]+)`/g)].map((match) => match[1]);
    if (paths.length === 0) {
      errors.push(`${where}: "Enforced by" must name backticked paths or say unenforced`);
      continue;
    }
    const missing = paths.filter((path) => !existsSync(join(root, path)));
    for (const path of missing) errors.push(`${where}: enforced-by path does not exist: ${path}`);
    if (missing.length === 0) enforced += 1;
  }
}

for (const where of unenforced) console.log(`unenforced: ${where}`);
for (const error of errors) console.error(`error: ${error}`);
console.log(`decision ledger: ${enforced} enforced, ${unenforced.length} unenforced, ${errors.length} errors`);
process.exit(errors.length > 0 ? 1 : 0);
