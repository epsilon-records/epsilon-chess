// Audits public/ with Lighthouse three times and requires a median score of 100 in each category.
// Usage: node scripts/lighthouse-median.mjs   (set CHROME_PATH if Chrome is not found)
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';

const RUNS = 3;
// The Lighthouse version that @netlify/plugin-lighthouse 6 resolves to.
const LIGHTHOUSE = 'lighthouse@9.6.8';
// Same scale as netlify.toml: 1 means 100.
export const THRESHOLDS = { performance: 1, accessibility: 1, 'best-practices': 1, seo: 1 };

export const median = (values) => [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)];

// Each run maps category ids to scores from 0 to 1. A missing score is an error, never a pass.
export function checkMedians(runs, thresholds = THRESHOLDS) {
  return Object.entries(thresholds).map(([id, threshold]) => {
    const scores = runs.map((run) => run[id]);
    if (!scores.length || !scores.every(Number.isFinite)) throw new Error(`Lighthouse returned no ${id} score`);
    const score = median(scores);
    return { id, scores, median: score, pass: score >= threshold };
  });
}

const TYPES = { '.html': 'text/html; charset=utf-8', '.css': 'text/css', '.js': 'text/javascript', '.svg': 'image/svg+xml',
  '.png': 'image/png', '.ico': 'image/x-icon', '.webp': 'image/webp', '.woff2': 'font/woff2', '.txt': 'text/plain; charset=utf-8',
  '.xml': 'application/xml', '.webmanifest': 'application/manifest+json', '.json': 'application/json' };

// Like the plugin's server: static files with gzip, without the netlify.toml headers.
export function serve(root) {
  const server = http.createServer((request, response) => {
    let file;
    try {
      file = path.join(root, decodeURIComponent(new URL(request.url, 'http://localhost').pathname));
      if (!file.startsWith(path.join(root, path.sep))) throw new Error('Outside the site');
      if (fs.statSync(file).isDirectory()) file = path.join(file, 'index.html');
      const body = fs.readFileSync(file);
      const type = TYPES[path.extname(file)] ?? 'application/octet-stream';
      const gzip = /^text|javascript|json|xml/.test(type) && /\bgzip\b/.test(request.headers['accept-encoding'] ?? '');
      response.writeHead(200, { 'Content-Type': type, ...(gzip && { 'Content-Encoding': 'gzip' }) });
      response.end(gzip ? zlib.gzipSync(body) : body);
    } catch {
      response.writeHead(404).end();
    }
  });
  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
}

async function audit(url, output) {
  const args = ['--yes', LIGHTHOUSE, url, '--quiet', '--output=json', `--output-path=${output}`,
    `--only-categories=${Object.keys(THRESHOLDS)}`,
    '--chrome-flags=--headless --no-sandbox --disable-gpu --disable-dev-shm-usage'];
  const code = await new Promise((resolve, reject) => {
    spawn('npx', args, { stdio: ['ignore', 'inherit', 'inherit'] }).once('error', reject).once('exit', resolve);
  });
  if (code !== 0) throw new Error(`Lighthouse exited with ${code}`);
  const { categories, audits, runtimeError } = JSON.parse(fs.readFileSync(output, 'utf8'));
  if (runtimeError) throw new Error(`${runtimeError.code}: ${runtimeError.message}`);
  for (const { id, auditRefs } of Object.values(categories)) {
    for (const ref of auditRefs) {
      const { score, title, displayValue = '' } = audits[ref.id];
      if (ref.weight > 0 && score !== null && score < 1) console.log(`  ${id}: ${title} ${displayValue} (${score})`);
    }
  }
  return Object.fromEntries(Object.values(categories).map(({ id, score }) => [id, score]));
}

async function main() {
  const temporary = fs.mkdtempSync(path.join(os.tmpdir(), 'epsilon-lighthouse-'));
  const server = await serve(fileURLToPath(new URL('../public', import.meta.url)));
  try {
    const runs = [];
    // One at a time: parallel runs compete for CPU and lower the performance score.
    for (let run = 1; run <= RUNS; run++) {
      console.log(`Lighthouse run ${run}/${RUNS}`);
      runs.push(await audit(`http://127.0.0.1:${server.address().port}/`, path.join(temporary, `${run}.json`)));
    }
    const percent = (score) => Math.round(score * 100);
    for (const { id, scores, median: score, pass } of checkMedians(runs)) {
      console.log(`${pass ? 'PASS' : 'FAIL'} ${id}: median ${percent(score)} (${scores.map(percent).join(', ')})`);
      if (!pass) process.exitCode = 1;
    }
  } finally {
    server.close();
    server.closeAllConnections();
    fs.rmSync(temporary, { recursive: true, force: true });
  }
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) await main();
