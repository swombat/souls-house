import { describe, expect, test } from 'vitest';
import fs from 'fs';
import path from 'path';
import {
  relationalFeatures as relationalFeatureData,
  technicalFeatures as technicalFeatureData,
} from './feature-data.js';
import { relationalFeatures, technicalFeatures, moreFeatures } from './feature-list.js';
import { alternatingClipFeatures } from '../home/feature-carousel.js';

// config/features_text.json is the Features page's words for readers that don't
// run JavaScript (FeaturesText, app/views/plain_pages/_features and _home) and
// for AboutSheet. It has to say what this file and feature-carousel.js say.
// WRITE_FEATURES_TEXT=1 rewrites it from here.
const jsonPath = path.resolve('config/features_text.json');
const words = (list) =>
  list.map(({ key, title, description, link }) =>
    link ? { key, title, description, link } : { key, title, description }
  );
const expected = {
  _comment:
    'Generated from app/frontend/lib/components/features/feature-list.js by its test (WRITE_FEATURES_TEXT=1). Do not edit by hand.',
  relational: words(relationalFeatures),
  technical: words(technicalFeatures),
  more: words(moreFeatures),
  home_carousel: alternatingClipFeatures(relationalFeatureData, technicalFeatureData).map(({ key, side }) => ({
    key,
    side,
  })),
};

describe('config/features_text.json', () => {
  test('says what feature-list.js says', () => {
    if (process.env.WRITE_FEATURES_TEXT) fs.writeFileSync(jsonPath, `${JSON.stringify(expected, null, 2)}\n`);
    expect(
      JSON.parse(fs.readFileSync(jsonPath, 'utf8')),
      'config/features_text.json is behind feature-list.js: run WRITE_FEATURES_TEXT=1 bun run test:unit --run feature-list'
    ).toEqual(expected);
  });

  test('every feature has words and an icon to give, while feature-data stays icon-free', () => {
    for (const feature of [...relationalFeatureData, ...technicalFeatureData]) {
      expect(feature.icon, `${feature.key} in feature-data.js must not carry an icon`).toBeUndefined();
    }
    for (const feature of [...relationalFeatures, ...technicalFeatures, ...moreFeatures]) {
      expect(typeof feature.title).toBe('string');
      expect(typeof feature.description).toBe('string');
      expect(feature.icon, `missing icon in feature-list.js for ${feature.key}`).toBeTruthy();
    }
  });
});
