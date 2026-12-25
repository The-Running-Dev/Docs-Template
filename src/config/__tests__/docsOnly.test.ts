import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

import { filterNavbarItems, isDocsOnly } from '../FeaturesConfig/docsOnly';

const items = [
  { type: 'doc' },
  { type: 'custom-CV' },
  { type: 'custom-Portfolio' },
  { type: 'custom-Projects' },
  { type: 'custom-NavBarLinks' },
  { type: 'custom-Admin' }
];
const types = (features?: Parameters<typeof filterNavbarItems>[0]) =>
  filterNavbarItems(features, items).map((item) => item.type);

describe('docs-only mode', () => {
  it('keeps only the docs and demos entries', () => {
    expect(types({ docsOnly: true })).toEqual(['doc', 'custom-NavBarLinks']);
  });

  it('is off when the flag is unset', () => {
    expect(types(undefined)).toHaveLength(items.length);
    expect(types({})).toHaveLength(items.length);
  });

  it('never applies to a site whose index is the portfolio', () => {
    const features = { docsOnly: true, portfolioPageAsIndex: true };
    expect(isDocsOnly(features)).toBe(false);
    expect(types(features)).toHaveLength(items.length);
  });

  it('is turned on for this repository site', () => {
    const yml = readFileSync('config/globalConfig.yml', 'utf8');
    expect(yml).toMatch(/^ {2}docsOnly: true$/m);
    expect(yml).toMatch(/^ {2}portfolioPageAsIndex: false$/m);
  });
});
