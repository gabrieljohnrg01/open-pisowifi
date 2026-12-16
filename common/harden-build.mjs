#!/usr/bin/env node
/**
 * Build-time production hardening for staged OpenPisoWiFi rootfs:
 * - Minifies & mangles JS/CSS (via esbuild when available)
 * - Strips comments and excess whitespace from HTML
 * - Strips non-shebang comments and blank lines from shell scripts
 * Runs ONLY on the temporary staged build directory; never modifies repo sources.
 */

import fs from 'node:fs';
import path from 'node:path';
import cp from 'node:child_process';

const stageDir = process.argv[2];
if (!stageDir || !fs.existsSync(stageDir)) {
  console.error('Usage: node harden-build.mjs <staged-rootfs-dir>');
  process.exit(1);
}

function walk(dir, out = []) {
  for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, ent.name);
    if (ent.isDirectory()) walk(full, out);
    else out.push(full);
  }
  return out;
}

function hasEsbuild() {
  try {
    cp.execFileSync('esbuild', ['--version'], { stdio: 'ignore' });
    return 'esbuild';
  } catch {
    return null;
  }
}

const esbuildBin = hasEsbuild();
const files = walk(stageDir);
let jsCount = 0;
let cssCount = 0;
let htmlCount = 0;
let shCount = 0;

for (const f of files) {
  const rel = path.relative(stageDir, f).replace(/\\/g, '/');

  if (f.endsWith('.js') && esbuildBin) {
    const out = cp.execFileSync(esbuildBin, [
      f, '--minify', '--legal-comments=none', '--target=es2018',
    ]);
    fs.writeFileSync(f, out);
    jsCount++;
    continue;
  }

  if (f.endsWith('.css') && esbuildBin) {
    const out = cp.execFileSync(esbuildBin, [
      f, '--minify', '--legal-comments=none',
    ]);
    fs.writeFileSync(f, out);
    cssCount++;
    continue;
  }

  if (f.endsWith('.html')) {
    const raw = fs.readFileSync(f, 'utf8');
    const min = raw
      .replace(/<!--[\s\S]*?-->/g, '')
      .replace(/\n\s+/g, '\n')
      .replace(/\n{2,}/g, '\n')
      .trim() + '\n';
    fs.writeFileSync(f, min, 'utf8');
    htmlCount++;
    continue;
  }

  // Strip full-line comments and blank lines from shell scripts (preserving shebang & heredocs)
  const raw = fs.readFileSync(f, 'utf8');
  if (raw.startsWith('#!/bin/sh') && !rel.endsWith('.nft')) {
    const lines = raw.split('\n');
    const outLines = [];
    let inHeredoc = null;
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      if (i === 0) { outLines.push(line); continue; }
      if (inHeredoc) {
        outLines.push(line);
        if (line.trim() === inHeredoc) inHeredoc = null;
        continue;
      }
      const hd = line.match(/<<-?\s*['"]?([A-Za-z0-9_]+)['"]?\s*$/);
      if (hd) {
        inHeredoc = hd[1];
        outLines.push(line);
        continue;
      }
      const trimmed = line.trim();
      if (!trimmed || trimmed.startsWith('#')) continue;
      outLines.push(line);
    }
    fs.writeFileSync(f, outLines.join('\n') + '\n', 'utf8');
    shCount++;
  }
}

console.log(`Hardened staged rootfs: ${jsCount} JS, ${cssCount} CSS, ${htmlCount} HTML, ${shCount} shell scripts (esbuild=${Boolean(esbuildBin)})`);
