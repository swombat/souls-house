import { describe, expect, test } from 'vitest';
import fs from 'fs';
import path from 'path';
import { parse } from 'svelte/compiler';
import { alternatingClipFeatures } from './feature-carousel.js';

const clip = (title) => ({ title, media: { kind: 'video', src: `/${title}.mp4` } });
const still = (title) => ({ title, media: { kind: 'image', src: `/${title}.png` } });

const frontendRoot = path.resolve('app/frontend');
// The package itself, or one icon by its own path ('@lucide/svelte/icons/check').
const iconPackage = /^(?:phosphor-svelte|@phosphor-icons\/core|@lucide\/svelte)(?:\/|$)/;

function parseModuleAst(file, raw) {
  if (file.endsWith('.svelte')) return parse(raw, { modern: true });
  // Svelte's parser reads plain modules too, once they are wrapped in a script tag.
  const lang = file.endsWith('.ts') ? ' lang="ts"' : '';
  return parse(`<script module${lang}>\n${raw.replaceAll('</script', '<\\/script')}\n</script>`, { modern: true })
    .module;
}

function walkAst(node, visitNode) {
  if (!node || typeof node !== 'object') return;
  if (Array.isArray(node)) {
    for (const child of node) walkAst(child, visitNode);
    return;
  }
  if (typeof node.type === 'string') visitNode(node);
  for (const [key, value] of Object.entries(node)) {
    if (key === 'loc' || key === 'start' || key === 'end') continue;
    walkAst(value, visitNode);
  }
}

function readModuleGraph(file, raw) {
  const ast = parseModuleAst(file, raw);
  const imports = [];
  const rendered = new Set();

  walkAst(ast, (node) => {
    if (node.type === 'ImportDeclaration') {
      if (node.importKind === 'type') return;
      const specs = node.specifiers || [];
      const valueSpecs = specs.filter((s) => s.importKind !== 'type');
      if (specs.length > 0 && valueSpecs.length === 0) return;
      const bindings = valueSpecs
        .filter((s) => s.type === 'ImportSpecifier' || s.type === 'ImportDefaultSpecifier')
        .map((s) => s.local.name);
      imports.push({ spec: node.source.value, bindings, dynamic: false });
    } else if (node.type === 'ExportNamedDeclaration' || node.type === 'ExportAllDeclaration') {
      if (node.exportKind === 'type' || !node.source?.value) return;
      const specs = node.specifiers || [];
      if (specs.length > 0 && specs.every((s) => s.exportKind === 'type')) return;
      imports.push({ spec: node.source.value, bindings: [], dynamic: false });
    } else if (node.type === 'ImportExpression') {
      const src = node.source;
      if (src?.type === 'Literal' && typeof src.value === 'string') {
        imports.push({ spec: src.value, bindings: [], dynamic: true });
      } else if (src?.type === 'TemplateLiteral') {
        const head = src.quasis[0]?.value?.cooked ?? '';
        if (src.expressions.length === 0 || iconPackage.test(head)) {
          imports.push({ spec: head, bindings: [], dynamic: true });
        }
      }
    } else if (node.type === 'Component') {
      rendered.add(node.name);
    }
  });

  return { imports, rendered };
}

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

    const { imports, rendered } = readModuleGraph(file, readFile(file));

    for (const { spec, bindings, dynamic } of imports) {
      if (iconPackage.test(spec)) {
        iconImports.push({ file: rel, pkg: spec, bindings, dynamic, rendered });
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

  for (const { file, pkg, bindings, dynamic, rendered } of iconImports) {
    expect(
      file.endsWith('.svelte'),
      `${file} is reachable from home.svelte and imports ${pkg}; keep icon imports out of shared data modules`
    ).toBe(true);
    expect(dynamic, `${file} dynamically imports ${pkg}; import only the named icons rendered on home.svelte`).toBe(
      false
    );
    expect(bindings.length, `${file} imports ${pkg} without naming the icons`).toBeGreaterThan(0);
    for (const localName of bindings) {
      expect(rendered.has(localName), `${file} imports ${localName} from ${pkg} without rendering <${localName}`).toBe(
        true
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
      "import('phosphor-svelte');",
      'dynamically imports phosphor-svelte',
    ],
    [
      'static deep icon in shared module',
      'lib/components/features/feature-data.js',
      "import Plant from 'phosphor-svelte/lib/Plant';",
      'keep icon imports out of shared data modules',
    ],
    [
      'no-space icon import in shared module',
      'lib/components/features/feature-data.js',
      "import{Plant}from'phosphor-svelte';",
      'keep icon imports out of shared data modules',
    ],
    [
      'icon re-export in shared module',
      'lib/components/features/feature-data.js',
      "export { Plant } from 'phosphor-svelte';",
      'keep icon imports out of shared data modules',
    ],
    [
      'icon package re-export in shared module',
      'lib/components/features/feature-data.js',
      "export * from 'phosphor-svelte';",
      'keep icon imports out of shared data modules',
    ],
    [
      'icon path built at run time in shared module',
      'lib/components/features/feature-data.js',
      'export const loadIcon = (name) => import(`phosphor-svelte/lib/${name}`);',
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
      "import { Plant } from 'phosphor-svelte';",
      'imports Plant from phosphor-svelte without rendering <Plant',
    ],
    [
      'no-space unrendered icon on home.svelte',
      'pages/home.svelte',
      "import{Plant}from'phosphor-svelte';",
      'imports Plant from phosphor-svelte without rendering <Plant',
    ],
    [
      'renamed unrendered icon on home.svelte',
      'pages/home.svelte',
      "import { Plant as Leaf } from 'phosphor-svelte';",
      'imports Leaf from phosphor-svelte without rendering <Leaf',
    ],
    [
      'unrendered icon with <Icon string decoy on home.svelte',
      'pages/home.svelte',
      "import { Plant } from 'phosphor-svelte'; const decoy = '<Plant />';",
      'imports Plant from phosphor-svelte without rendering <Plant',
    ],
    [
      'namespace icon import on home.svelte',
      'pages/home.svelte',
      "import * as Icons from 'phosphor-svelte';",
      'imports phosphor-svelte without naming the icons',
    ],
    [
      'icon import in <script module> on home.svelte',
      'pages/home.svelte',
      "<script module>import { Plant } from 'phosphor-svelte';</script>",
      'imports Plant from phosphor-svelte without rendering <Plant',
    ],
  ])('home icon guard rejects %s', (_case, targetRel, snippet, expectedMessage) => {
    const targetFile = path.join(frontendRoot, targetRel);
    const graph = collectHomeGraph(undefined, (file) => {
      const text = fs.readFileSync(file, 'utf8');
      if (file !== targetFile) return text;
      return file.endsWith('.svelte') && !snippet.startsWith('<')
        ? text.replace('<script>', `<script>\n${snippet}`)
        : `${text}\n${snippet}\n`;
    });
    expect(() => assertCleanHomeGraph(graph)).toThrow(expectedMessage);
  });

  test('home icon guard parses .ts modules and ignores comments and type-only imports', () => {
    const tsEntry = path.join(frontendRoot, 'lib/sample.ts');
    const cleanGraph = collectHomeGraph(
      tsEntry,
      () =>
        "// import 'phosphor-svelte';\nimport type { Icon } from 'phosphor-svelte';\nimport { type IconProps } from '@lucide/svelte';\nexport const count: number = 1;\n"
    );
    expect(() => assertCleanHomeGraph(cleanGraph)).not.toThrow();

    const leakyGraph = collectHomeGraph(
      tsEntry,
      () => "import { type IconProps, Plant } from 'phosphor-svelte';\nexport const count: number = 1;\n"
    );
    expect(() => assertCleanHomeGraph(leakyGraph)).toThrow('keep icon imports out of shared data modules');
  });
});
