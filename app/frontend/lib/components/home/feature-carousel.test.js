import { describe, expect, test } from 'vitest';
import fs from 'fs';
import path from 'path';
import { alternatingClipFeatures } from './feature-carousel.js';

const clip = (title) => ({ title, media: { kind: 'video', src: `/${title}.mp4` } });
const still = (title) => ({ title, media: { kind: 'image', src: `/${title}.png` } });

const frontendRoot = path.resolve('app/frontend');
// The package itself, or one icon by its own path ('@lucide/svelte/icons/check').
const iconPackage = /^(?:phosphor-svelte|@phosphor-icons\/core|@lucide\/svelte)(?:\/|$)/;

const stripComments = (source) =>
  source.replace(/(['"`])(?:\\[\s\S]|(?!\1)[\s\S])*\1|<!--[\s\S]*?-->|\/\*[\s\S]*?\*\/|\/\/[^\n]*/g, (match, quote) =>
    quote ? match : ' '
  );

function resolveLocalImport(spec, fromFile) {
  let base;
  if (spec.startsWith('$lib/')) base = path.join(frontendRoot, 'lib', spec.slice(5));
  else if (spec.startsWith('@/')) base = path.join(frontendRoot, spec.slice(2));
  else if (spec.startsWith('.')) base = path.resolve(path.dirname(fromFile), spec);
  else return null;

  for (const candidate of [
    base,
    `${base}.js`,
    `${base}.mjs`,
    `${base}.ts`,
    `${base}.svelte`,
    path.join(base, 'index.js'),
  ]) {
    if (fs.existsSync(candidate) && fs.statSync(candidate).isFile()) return candidate;
  }
  throw new Error(`Unresolved local import ${spec} from ${path.relative(frontendRoot, fromFile)}`);
}

function collectHomeGraph(
  entryFile = path.join(frontendRoot, 'pages/home.svelte'),
  readFile = (file) => fs.readFileSync(file, 'utf8')
) {
  const chains = new Map();
  const iconImports = [];

  function visit(file, chain) {
    const rel = path.relative(frontendRoot, file).split(path.sep).join('/');
    if (chains.has(rel)) return;
    const nextChain = [...chain, rel];
    chains.set(rel, nextChain);

    const raw = readFile(file);
    const source = stripComments(raw);
    const imports = [];

    for (const match of source.matchAll(/\b(?:import|export)\s+(?:([^'"]*?)\s+from\s+)?['"]([^'"]+)['"]/g)) {
      imports.push({ clause: match[1] || '', spec: match[2], dynamic: false });
    }
    for (const match of source.matchAll(/(?<!\.)\bimport\s*\(\s*(['"`])([^'"`]+)\1(?:\s*,|\s*\))/g)) {
      if (match[1] === '`' && match[2].includes('${')) continue; // a path built at run time
      imports.push({ clause: '', spec: match[2], dynamic: true });
    }

    for (const { clause, spec, dynamic } of imports) {
      if (iconPackage.test(spec)) {
        const bindings = dynamic
          ? []
          : (clause.match(/\{([\s\S]*?)\}/)?.[1] || '')
              .split(',')
              .map((part) => {
                const pieces = part.trim().split(/\s+as\s+/);
                return (pieces[1] || pieces[0] || '').trim();
              })
              .filter(Boolean);
        const defaultBinding = dynamic ? null : clause.match(/^\s*([\w$]+)/)?.[1];
        if (defaultBinding) bindings.push(defaultBinding);
        iconImports.push({ file: rel, pkg: spec, bindings, dynamic, source });
        continue;
      }
      const target = resolveLocalImport(spec, file);
      if (target) visit(target, nextChain);
    }
  }

  visit(entryFile, []);
  return { chains, iconImports };
}

function assertCleanHomeGraph({ chains, iconImports } = collectHomeGraph()) {
  const featureListChain = chains.get('lib/components/features/feature-list.js');
  expect(
    featureListChain,
    `home.svelte pulls in feature-list.js via ${featureListChain?.join(' -> ')}`
  ).toBeUndefined();

  for (const { file, pkg, bindings, dynamic, source } of iconImports) {
    expect(
      file.endsWith('.svelte'),
      `${file} is reachable from home.svelte and imports ${pkg}; keep icon imports out of shared data modules`
    ).toBe(true);
    expect(dynamic, `${file} dynamically imports ${pkg}; import only the named icons rendered on home.svelte`).toBe(
      false
    );
    expect(bindings.length, `${file} imports ${pkg} without naming the icons`).toBeGreaterThan(0);
    for (const localName of bindings) {
      expect(source, `${file} imports ${localName} from ${pkg} without rendering <${localName}`).toMatch(
        new RegExp(`<${localName}\\b`)
      );
    }
  }
}

describe('alternatingClipFeatures', () => {
  test('alternates relational and technical, keeping only features with a clip', () => {
    const out = alternatingClipFeatures([clip('a'), still('x'), clip('b'), clip('c')], [clip('1'), clip('2')]);
    expect(out.map((f) => f.title)).toEqual(['a', '1', 'b', '2', 'c']);
    expect(out.map((f) => f.side)).toEqual(['A life', 'A working house', 'A life', 'A working house', 'A life']);
  });

  test('the companion app is in the carousel and links to its page', () => {
    const companion = alternatingClipFeatures().find((f) => f.key === 'companion-foundation');
    expect(companion?.side).toBe('A working house');
    expect(companion?.link).toBe('/companion');
  });

  test('the real feature lists give a non-empty carousel', () => {
    expect(alternatingClipFeatures().length).toBeGreaterThan(1);
  });

  test('home.svelte does not pull in /features icons (#1505)', () => {
    assertCleanHomeGraph();
  });

  test.each([
    [
      'dynamic icon package in shared module',
      'lib/components/features/feature-data.js',
      "() => import('phosphor-svelte');",
      'keep icon imports out of shared data modules',
    ],
    [
      'dynamic deep icon in shared module',
      'lib/components/features/feature-data.js',
      "() => import('@lucide/svelte/icons/check');",
      'keep icon imports out of shared data modules',
    ],
    [
      'dynamic icon package on home.svelte',
      'pages/home.svelte',
      "<script>import('phosphor-svelte');</script>",
      'dynamically imports phosphor-svelte',
    ],
    [
      'static deep icon in shared module',
      'lib/components/features/feature-data.js',
      "import Plant from 'phosphor-svelte/lib/Plant';",
      'keep icon imports out of shared data modules',
    ],
    [
      'dynamic feature-list import',
      'lib/components/home/feature-carousel.js',
      "export const loadAll = () => import('../features/feature-list.js');",
      'home.svelte pulls in feature-list.js',
    ],
    [
      'dynamic feature-list import through $lib',
      'lib/components/home/feature-carousel.js',
      "export const loadAll = () => import('$lib/components/features/feature-list.js');",
      'home.svelte pulls in feature-list.js',
    ],
    [
      'bare feature-list import just before another import',
      'lib/components/home/feature-carousel.js',
      "import '../features/feature-list.js';\nimport { relationalFeatures as again } from '../features/feature-data.js';",
      'home.svelte pulls in feature-list.js',
    ],
    [
      'unrendered icon on home.svelte',
      'pages/home.svelte',
      "<script>import { Plant } from 'phosphor-svelte';</script>",
      'imports Plant from phosphor-svelte without rendering <Plant',
    ],
  ])('home icon guard rejects %s', (_case, targetRel, snippet, expectedMessage) => {
    const targetFile = path.join(frontendRoot, targetRel);
    const graph = collectHomeGraph(undefined, (file) => {
      const text = fs.readFileSync(file, 'utf8');
      return file === targetFile ? `${text}\n${snippet}\n` : text;
    });
    expect(() => assertCleanHomeGraph(graph)).toThrow(expectedMessage);
  });
});
