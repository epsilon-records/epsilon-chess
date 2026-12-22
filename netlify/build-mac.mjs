import { createHash } from 'node:crypto'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

// Only a production-scoped approval can authorize public, static distribution.
// Never trust approval flags in the blob store or accept a caller-supplied URL.
export async function buildMac(root, env, load) {
  const entries = await readdir(root)
  if (entries.includes('downloads')) throw new Error('Expected clean site without staged downloads')
  if (env.CONTEXT !== 'production' || !env.MAC_PUBLIC_APPROVAL) return
  let release, bytes
  try {
    release = JSON.parse(env.MAC_PUBLIC_APPROVAL)
    const { version, build, teamId, submissionId, filename, sha256, approved } = release
    const matches = (value, pattern) => typeof value === 'string' && pattern.test(value)
    if (approved !== true || !matches(version, /^\d+\.\d+\.\d+$/) ||
        !matches(build, /^[1-9]\d{0,3}(?:\.\d{1,2}){0,2}$/) ||
        !matches(teamId, /^[A-Z0-9]{10}$/) ||
        !matches(submissionId, /^[a-f\d]{8}(?:-[a-f\d]{4}){3}-[a-f\d]{12}$/i) ||
        filename !== `EpsilonChess-v${version}-macOS-universal.pkg` ||
        !matches(sha256, /^[a-f\d]{64}$/)) throw Error()
    bytes = Buffer.from(await load(sha256))
    if (!bytes.length || createHash('sha256').update(bytes).digest('hex') !== sha256) throw Error()
  } catch {
    console.warn('Mac installer unavailable or unverified. Omitting download.')
    return
  }

  const { filename, version, sha256 } = release
  const page = join(root, 'index.html')
  const template = await readFile(page, 'utf8')
  const link = `href="/downloads/${filename}" download="${filename}"`
  const html = template
    .replace('<!-- mac-download -->', `<a class="btn btn-primary btn-lg" ${link}>Download for macOS</a>`)
    .replace('<!-- mac-version -->', `<p class="hero-note">v${version} · Apple silicon and Intel · macOS 14+</p>`)
    .replace('<!-- mac-details -->', `<a class="link" ${link}>Download for macOS (.pkg)</a><p class="checksum">SHA-256 <code>${sha256}</code></p>`)
  await mkdir(join(root, 'downloads'))
  await writeFile(join(root, 'downloads', filename), bytes, { flag: 'wx' })
  await writeFile(page, html)
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  await buildMac('../public', process.env, async key => {
    const { getStore } = await import('@netlify/blobs')
    return getStore('mac-installers').get(key, { type: 'arrayBuffer' })
  })
}
