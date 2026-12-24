#!/usr/bin/env node
// Runs every static check and formatter check in CI mode from the repository root.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(fileURLToPath(new URL('..', import.meta.url)));
const bin = path.join(root, 'node_modules', '.bin');
const env = {
  ...process.env,
  PATH: `${bin}${path.delimiter}${process.env.PATH ?? ''}`,
};
const manifests = [
  'engine/Cargo.toml',
  'api/Cargo.toml',
  'neural/Cargo.toml',
  'board/Cargo.toml',
  'sdk/rust/Cargo.toml',
];

function walk(directory = root, relative = '', files = []) {
  for (const entry of fs.readdirSync(path.join(directory, relative), { withFileTypes: true })) {
    if (
      ['.git', '.build', '.swiftpm', 'node_modules', 'target', '.venv', 'dist'].includes(entry.name)
    )
      continue;
    const next = relative ? `${relative}/${entry.name}` : entry.name;
    if (entry.isDirectory()) walk(directory, next, files);
    else files.push(next);
  }
  return files;
}

const files = walk();
const swift = files.filter((file) => file.endsWith('.swift')).sort();
const shell = files.filter((file) => file.endsWith('.sh')).sort();
const cSources = files.filter((file) => /\.(?:c|cc|cpp|cxx|h|hpp)$/.test(file)).sort();
const clangTidySources = cSources.filter(
  // scripts/kb-kn.c includes the external Fathom tbprobe.c, which is not vendored.
  (file) => file !== 'scripts/kb-kn.c',
);

// SwiftLint on Linux loads libsourcekitdInProc.so from the active Swift toolchain.
function swiftEnvironment() {
  const info = spawnSync('swift', ['-print-target-info'], { encoding: 'utf8' });
  if (info.status !== 0) return env;
  try {
    const runtime = JSON.parse(info.stdout).paths.runtimeLibraryPaths[0];
    // runtimeLibraryPaths points at usr/lib/swift/linux; the sourcekit library is in usr/lib.
    const lib = path.resolve(runtime, '..', '..');
    if (!fs.existsSync(path.join(lib, 'libsourcekitdInProc.so'))) return env;
    return {
      ...env,
      LD_LIBRARY_PATH: [lib, process.env.LD_LIBRARY_PATH].filter(Boolean).join(':'),
    };
  } catch {
    return env;
  }
}

const failures = [];
function run(name, command, args, options = {}) {
  process.stdout.write(`\n== ${name}\n`);
  const result = spawnSync(command, args, { cwd: root, env, stdio: 'inherit', ...options });
  if (result.error) {
    console.error(`${name}: ${result.error.message}`);
    failures.push(name);
  } else if (result.status !== 0) {
    failures.push(name);
  }
}
function capture(name, command, args) {
  process.stdout.write(`\n== ${name}\n`);
  const result = spawnSync(command, args, { cwd: root, env, encoding: 'utf8' });
  if (result.error) {
    console.error(`${name}: ${result.error.message}`);
    failures.push(name);
    return;
  }
  if (result.stdout) process.stdout.write(result.stdout);
  if (result.stderr) process.stderr.write(result.stderr);
  if (result.status !== 0) failures.push(name);
}

// Formatting-only history entry must keep the bulk reformat out of git blame.
const blame = fs.readFileSync(path.join(root, '.git-blame-ignore-revs'), 'utf8');
if (!blame.includes('0e7b4148a724dbfa7b1f4db5020a6342f58cac05')) {
  console.error(
    '== .git-blame-ignore-revs\nMissing formatting commit 0e7b4148a724dbfa7b1f4db5020a6342f58cac05',
  );
  failures.push('.git-blame-ignore-revs');
}

for (const manifest of manifests)
  run(`rustfmt ${manifest}`, 'cargo', ['fmt', '--manifest-path', manifest, '--', '--check']);
for (const manifest of manifests)
  run(`clippy ${manifest}`, 'cargo', [
    'clippy',
    '--manifest-path',
    manifest,
    '--all-targets',
    '--locked',
    '--',
    '-D',
    'warnings',
  ]);
for (const manifest of manifests)
  run(`cargo-deny ${manifest}`, 'cargo', [
    'deny',
    '--manifest-path',
    manifest,
    '--config',
    'deny.toml',
    'check',
  ]);

// Toolchains expose the standalone binary on some images and the `swift format` subcommand on others.
const standaloneSwiftFormat = spawnSync('swift-format', ['--version'], { cwd: root, env });
const swiftFormatArgs = standaloneSwiftFormat.status === 0 ? ['lint'] : ['format', 'lint'];
run('swift-format', standaloneSwiftFormat.status === 0 ? 'swift-format' : 'swift', [
  ...swiftFormatArgs,
  '--strict',
  '--configuration',
  '.swift-format',
  ...swift,
]);
run('swiftlint', 'swiftlint', ['lint', '--no-cache', '--quiet', '--config', '.swiftlint.yml'], {
  env: swiftEnvironment(),
});

run('prettier', 'prettier', ['--check', '.']);
run('eslint', 'eslint', ['.']);
run('tsc build SDK', 'tsc', ['-p', 'sdk/typescript/tsconfig.build.json']);
run('tsc typecheck', 'tsc', ['-p', 'sdk/typescript/tsconfig.json', '--noEmit']);
run('stylelint', 'stylelint', ['public/**/*.css']);

run('ruff check', 'ruff', ['check', '.']);
run('ruff format', 'ruff', ['format', '--check', '.']);

run('shellcheck', 'shellcheck', shell);
capture('shfmt', 'shfmt', ['-l', ...shell]);
// actionlint 1.7.12 predates GitHub's concurrency.queue key used by scheduled/publication jobs.
run('actionlint', 'actionlint', ['-ignore', 'unexpected key "queue" for "concurrency" section']);

run('clang-format', 'clang-format', ['--dry-run', '--Werror', ...cSources]);
run('clang-tidy', 'clang-tidy', [
  '--quiet',
  ...clangTidySources.flatMap((file) => [file, '--', '-x', 'c', '-std=c11']),
]);

if (failures.length) {
  console.error(`\nFailed checks (${failures.length}): ${failures.join(', ')}`);
  process.exit(1);
}
console.log('\nAll checks passed.');
