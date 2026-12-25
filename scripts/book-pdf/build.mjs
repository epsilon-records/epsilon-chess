#!/usr/bin/env node
// Builds the Chess Made Simple PDF edition from the shipped whimsical HTML edition.
//
// The PDF is printed from public/book/html.bin (the same self-contained file the
// reader tab decrypts), so the PDF and the HTML can never drift. The print
// stylesheet in this folder keeps the design: cream paper, chapter hues, openers
// with artwork, callouts, diagrams with a static move list and the promotion
// finale. Playwright's Chromium prints it tagged and outlined.
//
//   node scripts/book-pdf/build.mjs \
//     [--html-bin public/book/html.bin] [--out public/book/pdf.bin] \
//     [--plain /private/tmp/chess-made-simple.pdf] [--key-file /path/Kit-delivery.txt]
//
// Playwright is not a repository dependency. Set PLAYWRIGHT_CORE to a
// playwright-core package directory, or rely on the local pnpm store. Set
// CHROMIUM to a Chromium/headless-shell executable, or rely on the ms-playwright
// cache. Never leave the decrypted HTML or the plaintext PDF in the repository.

import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = path.resolve(fileURLToPath(new URL('../..', import.meta.url)));

function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i += 1) {
    const flag = argv[i];
    if (!flag.startsWith('--')) throw new Error(`unexpected argument ${flag}`);
    const key = flag.slice(2).replace(/-(\w)/g, (_, c) => c.toUpperCase());
    const value = argv[i + 1];
    if (value === undefined || value.startsWith('--')) throw new Error(`${flag} needs a value`);
    args[key] = value;
    i += 1;
  }
  return args;
}

function locatePlaywrightCore() {
  const candidates = [];
  if (process.env.PLAYWRIGHT_CORE) candidates.push(process.env.PLAYWRIGHT_CORE);
  candidates.push(path.join(root, 'node_modules', 'playwright-core'));
  const store = path.join(
    homedir(),
    '.local',
    'share',
    'pnpm',
    'store',
    'v11',
    'links',
    '@',
    'playwright-core',
  );
  try {
    for (const version of readdirSync(store)) {
      for (const hash of readdirSync(path.join(store, version))) {
        candidates.push(path.join(store, version, hash, 'node_modules', 'playwright-core'));
      }
    }
  } catch {
    // No pnpm store on this machine; the other candidates still apply.
  }
  const found = candidates.find((dir) => existsSync(path.join(dir, 'index.js')));
  if (!found) {
    throw new Error(
      'playwright-core not found; install it or set PLAYWRIGHT_CORE to a playwright-core package directory',
    );
  }
  return found;
}

function locateChromium() {
  if (process.env.CHROMIUM) return process.env.CHROMIUM;
  const base = path.join(homedir(), '.cache', 'ms-playwright');
  try {
    const dirs = readdirSync(base)
      .filter((name) => name.startsWith('chromium_headless_shell-'))
      .sort()
      .reverse();
    for (const dir of dirs) {
      const exe = path.join(base, dir, 'chrome-headless-shell-linux64', 'chrome-headless-shell');
      if (existsSync(exe)) return exe;
    }
    for (const dir of dirs) {
      const exe = path.join(base, dir.replace('_headless_shell', ''), 'chrome-linux64', 'chrome');
      if (existsSync(exe)) return exe;
    }
  } catch {
    // Fall through to the default Playwright lookup.
  }
  return undefined;
}

function decrypt(box, aad) {
  const nonce = box.subarray(0, 12);
  const tag = box.subarray(box.length - 16);
  const ciphertext = box.subarray(12, box.length - 16);
  const decipher = createDecipheriv('aes-256-gcm', key(), nonce);
  decipher.setAAD(Buffer.from(aad));
  decipher.setAuthTag(tag);
  return Buffer.concat([decipher.update(ciphertext), decipher.final()]);
}

function encrypt(plain, aad) {
  const nonce = randomBytes(12);
  const cipher = createCipheriv('aes-256-gcm', key(), nonce);
  cipher.setAAD(Buffer.from(aad));
  const sealed = Buffer.concat([cipher.update(plain), cipher.final(), cipher.getAuthTag()]);
  return Buffer.concat([nonce, sealed]);
}

let cachedKey;
function key() {
  if (cachedKey) return cachedKey;
  const file =
    process.env.BOOK_DELIVERY_KEY_FILE ??
    path.join(homedir(), '.local', 'state', 'epsilon-book', 'Kit-delivery.txt');
  const text = readFileSync(file, 'utf8').trim();
  const base64 = text.split('#')[1];
  if (!base64) throw new Error(`no delivery key in ${file}`);
  const key = Buffer.from(base64.replace(/-/g, '+').replace(/_/g, '/'), 'base64');
  if (key.length !== 32) throw new Error('delivery key is not 32 bytes');
  cachedKey = key;
  return key;
}

function launchEnv() {
  const extra = path.join(
    homedir(),
    '.cache',
    'agent',
    'browser',
    'usr',
    'lib',
    'x86_64-linux-gnu',
  );
  if (!existsSync(extra)) return process.env;
  return {
    ...process.env,
    LD_LIBRARY_PATH: [extra, process.env.LD_LIBRARY_PATH].filter(Boolean).join(':'),
  };
}

// Injects the print design and the static stand-ins for interactive widgets.
async function decorate(page) {
  await page.evaluate(() => {
    for (const detail of document.querySelectorAll('details.extra')) detail.open = true;
    for (const player of document.querySelectorAll('.player')) {
      let lines;
      try {
        lines = JSON.parse(player.dataset.lines ?? '[]');
      } catch {
        lines = [];
      }
      if (!lines.length) continue;
      const box = document.createElement('div');
      box.className = 'pdf-moves';
      const title = document.createElement('b');
      title.textContent = lines.length > 1 ? 'Step through the lines' : 'Step through the moves';
      box.appendChild(title);
      const list = document.createElement('ul');
      for (const line of lines) {
        const item = document.createElement('li');
        if (lines.length > 1) {
          const label = document.createElement('span');
          label.className = 'label';
          label.textContent = `${line.n}:`;
          item.appendChild(label);
        }
        line.m.forEach((move, index) => {
          const span = document.createElement('span');
          span.className = 'mv';
          span.textContent = move;
          item.appendChild(span);
          if (index < line.m.length - 1) item.appendChild(document.createTextNode(' '));
        });
        list.appendChild(item);
      }
      box.appendChild(list);
      player.insertAdjacentElement('afterend', box);
    }
    const finale = document.querySelector('.finale');
    if (finale && !finale.querySelector('.pdf-cheer')) {
      const cheer = document.createElement('p');
      cheer.className = 'pdf-cheer';
      cheer.textContent = 'The pawn reached the last rank and became a queen.';
      finale.appendChild(cheer);
    }
  });
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const htmlBin = path.resolve(args.htmlBin ?? path.join(root, 'public', 'book', 'html.bin'));
  const out = path.resolve(args.out ?? path.join(root, 'public', 'book', 'pdf.bin'));
  const plain = args.plain ? path.resolve(args.plain) : undefined;
  const css = readFileSync(path.join(root, 'scripts', 'book-pdf', 'print.css'), 'utf8');

  const html = decrypt(readFileSync(htmlBin), 'html').toString('utf8');

  const playwright = pathToFileURL(path.join(locatePlaywrightCore(), 'index.js')).href;
  const module = await import(playwright);
  const { chromium } = module.default ?? module;
  const executablePath = locateChromium();
  const browser = await chromium.launch({
    ...(executablePath ? { executablePath } : {}),
    args: ['--no-sandbox', '--font-render-hinting=none'],
    env: launchEnv(),
  });
  const page = await browser.newPage({ viewport: { width: 1100, height: 1500 } });
  await page.setContent(html, { waitUntil: 'load' });
  await decorate(page);
  await page.addStyleTag({ content: css });
  await page.emulateMedia({ media: 'print' });
  await page.waitForTimeout(600);

  const pdf = await page.pdf({
    format: 'A4',
    printBackground: true,
    outline: true,
    tagged: true,
    margin: { top: '15mm', bottom: '16mm', left: '14mm', right: '14mm' },
    displayHeaderFooter: true,
    headerTemplate: '<span></span>',
    footerTemplate:
      '<div style="width:100%;font-family:sans-serif;font-size:9px;color:#8a7a5c;text-align:center">Chess Made Simple &nbsp;·&nbsp; <span class="pageNumber"></span></div>',
  });
  await browser.close();

  if (plain) {
    mkdirSync(path.dirname(plain), { recursive: true });
    writeFileSync(plain, pdf);
    console.log(`plaintext PDF ${plain} ${pdf.length} bytes`);
  }
  writeFileSync(out, encrypt(pdf, 'pdf'));
  console.log(`sealed ${out} ${readFileSync(out).length} bytes from ${htmlBin}`);
}

await main();
