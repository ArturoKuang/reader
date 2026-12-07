// https://docs.expo.dev/guides/using-eslint/
const { defineConfig } = require('eslint/config');
const expoConfig = require('eslint-config-expo/flat');

const disallow = (patterns, message) => ({
  'no-restricted-imports': ['error', { patterns: patterns.map((group) => ({ group: [group], message })) }],
});

module.exports = defineConfig([
  expoConfig,
  {
    ignores: ['dist/*', 'assets/vendor/**', 'android/**'],
  },
  {
    files: ['scripts/**/*.mjs'],
    languageOptions: {
      globals: {
        Buffer: 'readonly',
      },
    },
  },
  // Never import test-support mocks into production runtime source files.
  {
    files: ['src/**/*.ts', 'src/**/*.tsx'],
    ignores: ['src/**/*.test.ts', 'src/**/*.jest.ts', 'src/**/*.jest.tsx', 'src/formal/**'],
    rules: disallow(['**/test-support/**'], 'Runtime src/ files must not import test-support mocks.'),
  },
  // Layer 1 (contract): leaf — no sibling or higher-layer imports.
  {
    files: ['src/contract/**/*.ts'],
    ignores: ['src/contract/**/*.test.ts', 'src/contract/**/*.jest.ts'],
    rules: disallow(
      ['../shared/**', '../highlight/**', '../sync/**', '../reader/**', '../library/**', '../notebook/**', '../search/**', '../ui/**'],
      'src/contract/ is a leaf layer and must not import higher layers.',
    ),
  },
  // Layer 2 (shared): may import only contract.
  {
    files: ['src/shared/**/*.ts'],
    ignores: ['src/shared/**/*.test.ts', 'src/shared/**/*.jest.ts'],
    rules: disallow(
      ['../highlight/**', '../sync/**', '../reader/**', '../library/**', '../notebook/**', '../search/**', '../ui/**'],
      'src/shared/ may import only src/contract/.',
    ),
  },
  // Layer 3 (highlight): may import only contract, shared.
  {
    files: ['src/highlight/**/*.ts'],
    ignores: ['src/highlight/**/*.test.ts', 'src/highlight/**/*.jest.ts'],
    rules: disallow(
      ['../sync/**', '../reader/**', '../library/**', '../notebook/**', '../search/**', '../ui/**'],
      'src/highlight/ may import only contract and shared.',
    ),
  },
  // Layer 4 (sync): may import only contract, shared, highlight.
  {
    files: ['src/sync/**/*.ts', 'src/sync/**/*.tsx'],
    ignores: ['src/sync/**/*.test.ts', 'src/sync/**/*.jest.ts', 'src/sync/**/*.jest.tsx'],
    rules: disallow(
      ['../reader/**', '../library/**', '../notebook/**', '../search/**', '../ui/**'],
      'src/sync/ must not import reader, library, notebook, search, or ui.',
    ),
  },
  // Layer 5 (reader): must not import library, notebook, search, or ui.
  {
    files: ['src/reader/**/*.ts', 'src/reader/**/*.tsx'],
    ignores: ['src/reader/**/*.test.ts', 'src/reader/**/*.jest.ts', 'src/reader/**/*.jest.tsx'],
    rules: disallow(
      ['../library/**', '../notebook/**', '../search/**', '../ui/**'],
      'src/reader/ must not import library, notebook, search, or ui.',
    ),
  },
  // Layer 6 (library, notebook): must not import search or ui.
  {
    files: ['src/library/**/*.ts', 'src/notebook/**/*.ts'],
    ignores: ['**/*.test.ts', '**/*.jest.ts'],
    rules: disallow(
      ['../search/**', '../ui/**'],
      'src/library/ and src/notebook/ must not import search or ui.',
    ),
  },
  // Layer 7 (search): must not import ui.
  {
    files: ['src/search/**/*.ts'],
    ignores: ['src/search/**/*.test.ts', 'src/search/**/*.jest.ts'],
    rules: disallow(['../ui/**'], 'src/search/ must not import src/ui/.'),
  },
]);
