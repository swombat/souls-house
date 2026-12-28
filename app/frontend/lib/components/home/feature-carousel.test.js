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

function collectHomeGraph(entryFile = path.join(frontendRoot, 'pages/home.svelte')) {
  const chains = new Map();
  const iconImports = [];

  function visit(file, chain) {
    const rel = path.relative(frontendRoot, file).split(path.sep).join('/');
    if (chains.has(rel)) return;
    const nextChain = [...chain, rel];
    chains.set(rel, nextChain);

    const raw = fs.readFileSync(file, 'utf8');
    const source = stripComments(raw);
    const specs = [];

    for (const match of source.matchAll(/\b(?:import|export)\s+(?:([^'"]*?)\s+from\s+)?['"]([^'"]+)['"]/g)) {
      const clause = match[1] || '';
      const spec = match[2];
      specs.push(spec);
      if (iconPackage.test(spec)) {
        const bindings = (clause.match(/\{([\s\S]*?)\}/)?.[1] || '')
          .split(',')
          .map((part) => {
            const pieces = part.trim().split(/\s+as\s+/);
            return (pieces[1] || pieces[0] || '').trim();
          })
          .filter(Boolean);
        const defaultBinding = clause.match(/^\s*([\w$]+)/)?.[1];
        if (defaultBinding) bindings.push(defaultBinding);
        iconImports.push({ file: rel, pkg: spec, bindings, source });
      }
    }
    for (const match of source.matchAll(/\bimport\s*\(\s*['"]([^'"]+)['"]\s*\)/g)) {
      specs.push(match[1]);
    }

    for (const spec of specs) {
      const target = resolveLocalImport(spec, file);
      if (target) visit(target, nextChain);
    }
  }

  visit(entryFile, []);
  return { chains, iconImports };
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
    const { chains, iconImports } = collectHomeGraph();
    const featureListChain = chains.get('lib/components/features/feature-list.js');
    expect(
      featureListChain,
      `home.svelte pulls in feature-list.js via ${featureListChain?.join(' -> ')}`
    ).toBeUndefined();

    for (const { file, pkg, bindings, source } of iconImports) {
      expect(
        file.endsWith('.svelte'),
        `${file} is reachable from home.svelte and imports ${pkg}; keep icon imports out of shared data modules`
      ).toBe(true);
      expect(bindings.length, `${file} imports ${pkg} without naming the icons`).toBeGreaterThan(0);
      for (const localName of bindings) {
        expect(source, `${file} imports ${localName} from ${pkg} without rendering <${localName}`).toMatch(
          new RegExp(`<${localName}\\b`)
        );
      }
    }
  });
});
