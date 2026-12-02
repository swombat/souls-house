import { describe, expect, test } from 'vitest';
import fs from 'fs';
import path from 'path';
import { relationalFeatures, technicalFeatures, moreFeatures } from './feature-list.js';

// config/features_text.json is the Features page's words for readers that don't
// run JavaScript (FeaturesText, app/views/plain_pages/_features). It has to say
// what this file says. WRITE_FEATURES_TEXT=1 rewrites it from here.
const jsonPath = path.resolve('config/features_text.json');
const words = (list) => list.map(({ key, title, description }) => ({ key, title, description }));
const expected = {
  _comment:
    'Generated from app/frontend/lib/components/features/feature-list.js by its test (WRITE_FEATURES_TEXT=1). Do not edit by hand.',
  relational: words(relationalFeatures),
  technical: words(technicalFeatures),
  more: words(moreFeatures),
};

describe('config/features_text.json', () => {
  test('says what feature-list.js says', () => {
    if (process.env.WRITE_FEATURES_TEXT) fs.writeFileSync(jsonPath, `${JSON.stringify(expected, null, 2)}\n`);
    expect(
      JSON.parse(fs.readFileSync(jsonPath, 'utf8')),
      'config/features_text.json is behind feature-list.js: run WRITE_FEATURES_TEXT=1 bun run test:unit --run feature-list'
    ).toEqual(expected);
  });

  test('every feature has words to give', () => {
    for (const feature of [...relationalFeatures, ...technicalFeatures, ...moreFeatures]) {
      expect(typeof feature.title).toBe('string');
      expect(typeof feature.description).toBe('string');
    }
  });
});
