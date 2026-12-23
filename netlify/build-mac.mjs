import { createHash } from 'node:crypto';
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { LOCALES, t } from './lib/i18n.mjs';

// Only a production-scoped approval can authorize public, static distribution.
// Never trust approval flags in the blob store or accept a caller-supplied URL.
export async function buildMac(root, env, load) {
  const entries = await readdir(root);
  if (entries.includes('downloads'))
    throw new Error('Expected clean site without staged downloads');
  if (env.CONTEXT !== 'production' || !env.MAC_PUBLIC_APPROVAL) return;
  let release, bytes;
  try {
    release = JSON.parse(env.MAC_PUBLIC_APPROVAL);
    const { version, build, teamId, submissionId, filename, sha256, approved } = release;
    const matches = (value, pattern) => typeof value === 'string' && pattern.test(value);
    if (
      approved !== true ||
      !matches(version, /^\d+\.\d+\.\d+$/) ||
      !matches(build, /^[1-9]\d{0,3}(?:\.\d{1,2}){0,2}$/) ||
      !matches(teamId, /^[A-Z0-9]{10}$/) ||
      !matches(submissionId, /^[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}$/i) ||
      filename !== `EpsilonChess-v${version}-macOS-universal.pkg` ||
      !matches(sha256, /^[a-f\d]{64}$/)
    )
      throw Error();
    bytes = Buffer.from(await load(sha256));
    if (!bytes.length || createHash('sha256').update(bytes).digest('hex') !== sha256) throw Error();
  } catch {
    console.warn('Mac installer unavailable or unverified. Omitting download.');
    return;
  }

  const { filename, version, sha256 } = release;
  const link = `href="/downloads/${sha256}/${filename}" download="${filename}"`;
  const pages = [];
  for (const locale of LOCALES) {
    const page = join(root, locale === 'en' ? '' : locale, 'index.html');
    const template = await readFile(page, 'utf8').catch((error) => {
      if (locale !== 'en' && error.code === 'ENOENT') return null;
      throw error;
    });
    if (template === null) continue;
    const say = (key, params) => t(locale, 'mac', key, params);
    pages.push([
      page,
      template
        .replace(
          '<!-- mac-download -->',
          `<a class="btn btn-primary btn-lg" ${link}>${say('download')}</a>`,
        )
        .replace(
          '<!-- mac-version -->',
          `<p class="hero-note">${say('details', { version: `v${version}` })}</p>`,
        )
        .replace(
          '<!-- mac-details -->',
          `<a class="link" ${link}>${say('package')}</a><p class="checksum">SHA-256 <code>${sha256}</code></p>`,
        ),
    ]);
  }
  await mkdir(join(root, 'downloads', sha256), { recursive: true });
  await writeFile(join(root, 'downloads', sha256, filename), bytes, { flag: 'wx' });
  for (const [page, html] of pages) await writeFile(page, html);
}
