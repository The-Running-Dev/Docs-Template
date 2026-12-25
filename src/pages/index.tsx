import type { ReactNode } from 'react';
import clsx from 'clsx';
import useDocusaurusContext from '../docusaurus/useDocusaurusContext';
import Layout from '@theme/Layout';
import Heading from '@theme/Heading';
import Head from '@docusaurus/Head';
import { Redirect } from '@docusaurus/router';
import useBaseUrl from '@docusaurus/useBaseUrl';

import {
  Features,
  isDocsOnly,
  useFeatureFlag,
  useFeaturesConfig
} from '../config/FeaturesConfig';
import PortfolioPage from '../components/Portfolio';

import styles from './index.module.css';

function HomepageHeader() {
  const { siteConfig } = useDocusaurusContext();
  const enableCVPage = useFeatureFlag(Features.CVPage);
  const enablePortfolioPage = useFeatureFlag(Features.PortfolioPage);

  return (
    <header className={clsx('hero hero--primary', styles.heroBanner)}>
      <div className="container">
        <Heading as="h1" className="hero__title">
          {siteConfig.title}
        </Heading>
        <p className={styles.heroSubtitle}>Welcome to my technical portfolio</p>
        <div style={{ marginTop: '2rem' }}>
          {enablePortfolioPage && (
            <a
              className="button button--secondary button--lg"
              href="/portfolio"
            >
              View Portfolio
            </a>
          )}
          {enableCVPage && (
            <a
              className="button button--secondary button--lg"
              href="/cv"
              style={{ marginLeft: enablePortfolioPage ? '1rem' : '0' }}
            >
              View CV/Resume
            </a>
          )}
        </div>
      </div>
    </header>
  );
}

export default function Home(): ReactNode {
  const usePortfolioPageAsIndex = useFeatureFlag(Features.PortfolioPageAsIndex);
  const enablePortfolioPage = useFeatureFlag(Features.PortfolioPage);
  const docsOnly = isDocsOnly(useFeaturesConfig());
  const docsUrl = useBaseUrl('/docs');

  if (docsOnly) {
    // The meta refresh covers the static HTML, where <Redirect> renders nothing.
    return (
      <>
        <Head>
          <meta httpEquiv="refresh" content={`0; url=${docsUrl}`} />
        </Head>
        <Redirect to={docsUrl} />
      </>
    );
  }

  // If UsePortfolioPageAsIndex is enabled AND portfolio page is enabled, show the Portfolio page directly
  if (usePortfolioPageAsIndex && enablePortfolioPage) {
    return (
      <Layout
        title="Portfolio"
        description="Technical portfolio showcasing full-stack development, DevOps, and automation projects"
      >
        <PortfolioPage />
      </Layout>
    );
  }

  // Otherwise show the simple welcome page
  return (
    <Layout
      title="Welcome"
      description="Welcome to Ben's technical portfolio and professional profile"
    >
      <HomepageHeader />
    </Layout>
  );
}
