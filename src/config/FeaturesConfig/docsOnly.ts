import type { FeaturesConfig } from './models';

const HIDDEN_IN_DOCS_ONLY = new Set([
  'custom-CV',
  'custom-Portfolio',
  'custom-Projects',
  'custom-Admin'
]);

/**
 * Whether this is a documentation-only site. A site that uses the portfolio as
 * its index page is a portfolio site, so `docsOnly` never applies to it, even
 * if it inherits the flag from the template's configuration.
 */
export function isDocsOnly(features?: Partial<FeaturesConfig>): boolean {
  return features?.docsOnly === true && features.portfolioPageAsIndex !== true;
}

export function filterNavbarItems<T extends { type: string }>(
  features: Partial<FeaturesConfig> | undefined,
  items: T[]
): T[] {
  return isDocsOnly(features)
    ? items.filter((item) => !HIDDEN_IN_DOCS_ONLY.has(item.type))
    : items;
}
