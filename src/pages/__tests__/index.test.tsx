import React from 'react';
import { render, screen } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import Home from '../index';

const features = vi.hoisted(() => ({ current: {} as Record<string, boolean> }));

vi.mock('../../config/FeaturesConfig', async () => {
  const { isDocsOnly } = await import('../../config/FeaturesConfig/docsOnly');
  const { Features, FeatureToConfigMap } = await import(
    '../../config/FeaturesConfig/models'
  );
  return {
    Features,
    isDocsOnly,
    useFeaturesConfig: () => features.current,
    useFeatureFlag: (feature: number) =>
      features.current[FeatureToConfigMap[feature]] === true
  };
});
vi.mock('@docusaurus/router', () => ({
  Redirect: ({ to }: { to: string }) => <div data-testid="redirect">{to}</div>
}));
vi.mock('@docusaurus/Head', () => ({ default: () => null }));
vi.mock('@docusaurus/useBaseUrl', () => ({ default: (url: string) => url }));
vi.mock('@theme/Layout', () => ({
  default: ({ children }: { children: React.ReactNode }) => <>{children}</>
}));
vi.mock('../../docusaurus/useDocusaurusContext', () => ({
  default: () => ({ siteConfig: { title: 'Site' } })
}));
vi.mock('../../components/Portfolio', () => ({
  default: () => <div data-testid="portfolio" />
}));

describe('home page', () => {
  beforeEach(() => {
    features.current = { portfolioPage: true, cvPage: true };
  });

  it('redirects to the docs in docs-only mode', () => {
    features.current.docsOnly = true;
    render(<Home />);
    expect(screen.getByTestId('redirect')).toHaveTextContent('/docs');
    expect(screen.queryByText(/technical portfolio/)).toBeNull();
  });

  it('keeps the welcome page when the flag is unset', () => {
    render(<Home />);
    expect(screen.getByText('View Portfolio')).toBeInTheDocument();
    expect(screen.queryByTestId('redirect')).toBeNull();
  });

  it('keeps the portfolio index even if docsOnly is inherited', () => {
    features.current.docsOnly = true;
    features.current.portfolioPageAsIndex = true;
    render(<Home />);
    expect(screen.getByTestId('portfolio')).toBeInTheDocument();
    expect(screen.queryByTestId('redirect')).toBeNull();
  });
});
