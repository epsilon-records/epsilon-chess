import fs from 'node:fs';import path from 'node:path';import assert from 'node:assert/strict';const root=path.resolve('public');const required=['index.html','404.html','privacy/index.html','styles.css','fonts.css','theme.js','nav.js','favicon.svg','robots.txt','sitemap.xml','site.webmanifest','llms.txt','images/macos-main.png','fonts/LICENSE.txt'];for(const f of required)assert.ok(fs.existsSync(path.join(root,f)),`Missing public/${f}`);const pages=[];function walk(d){for(const e of fs.readdirSync(d,{withFileTypes:true})){const p=path.join(d,e.name);if(e.isDirectory())walk(p);else if(e.name.endsWith('.html'))pages.push(p)}}walk(root);for(const f of pages){const s=fs.readFileSync(f,'utf8');assert.doesNotMatch(s,/\b(?:iOS|iPadOS|iPhone|iPad|Android|mobile)\b/i,`Mobile reference in ${f}`);assert.match(s,/<title>[^<]+<\/title>/);assert.match(s,/<meta name="viewport"/);assert.doesNotMatch(s,/\son[a-z]+\s*=/i);for(const m of s.matchAll(/(?:href|src)="(\/[^"#?]*)"/g)){const u=m[1];if(u==='/')continue;const p=path.join(root,u.slice(1));assert.ok([p,path.join(p,'index.html'),p+'.html'].some(fs.existsSync),`${f}: broken ${u}`)}}const home=fs.readFileSync(path.join(root,'index.html'),'utf8');for(const t of ['Epsilon Chess','Epsilon Engine','epsilonchess.org','github.com/epsilon-records/epsilon-chess','Download for macOS'])assert.ok(home.includes(t));assert.ok(!home.includes('epsilonchess.com'),'Old .com domain remains in homepage');console.log(`Site checks passed: ${pages.length} pages and required assets.`);
const release = home.match(/href="https:\/\/github\.com\/epsilon-records\/epsilon-chess\/releases\/tag\/(v\d+\.\d+\.\d+)"/)?.[1];
assert.ok(release, 'Link to the published release notes');
const llms = fs.readFileSync(path.join(root, 'llms.txt'), 'utf8');
for (const file of [`EpsilonChess-${release}-macOS.zip`, 'epsilon-engine-macos-universal', 'epsilon-engine-linux-x86_64', 'SHA256SUMS.txt']) {
  const url = `https://github.com/epsilon-records/epsilon-chess/releases/download/${release}/${file}`;
  assert.ok(home.includes(`href="${url}"`) && llms.includes(url), `Missing release link for ${file}`);
}
for (const [, id] of home.matchAll(/href="#([^"]+)"/g)) {
  assert.ok(home.includes(`id="${id}"`), `Broken homepage fragment #${id}`);
}
// Every alternate host must redirect to the canonical domain, ahead of any path rule.
// Reads active `key = value` lines only, so a commented-out value does not count.
const redirects = fs.readFileSync('netlify.toml', 'utf8').split(/^(?=\s*\[)/m)
  .filter((block) => /^\s*\[\[\s*redirects\s*\]\]/.test(block))
  .map((block) => Object.fromEntries([...block.matchAll(/^[ \t]*(\w+)[ \t]*=[ \t]*(?:"([^"]*)"|'([^']*)'|([^\s#]+))/gm)]
    .map(([, key, double, single, bare]) => [key, double ?? single ?? bare])));
const alternateHosts = ['www.epsilonchess.org', 'epsilonchess.com', 'www.epsilonchess.com'];
for (const host of alternateHosts) {
  const rule = redirects.slice(0, alternateHosts.length).find(({ from }) => from === `https://${host}/*`);
  assert.ok(rule, `Missing redirect for ${host} before path rules`);
  assert.deepEqual(rule, { from: `https://${host}/*`, to: 'https://epsilonchess.org/:splat', status: '301', force: 'true' });
}
assert.ok(!redirects.some(({ from }) => /^(?:https?:)?\/\/epsilonchess\.org(?:\/|$)/.test(from)), 'Canonical domain must not redirect');
