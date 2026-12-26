import fs from 'node:fs';
import path from 'node:path';

import { isDocsOnly } from '../src/config/FeaturesConfig/docsOnly';
import type { FeaturesConfig } from '../src/config/FeaturesConfig/models';

const FALLBACK = '[Read the documentation](/docs)\n';

/**
 * Writes `data/home.md`, which the home page renders in docs-only mode: the
 * project README, or a link to the docs when there is none. The file is written
 * either way because `src/pages/index.tsx` imports it unconditionally.
 */
export function writeHomePage(
  rootDir: string,
  features?: Partial<FeaturesConfig>
): void {
  const readmePath = path.join(rootDir, 'README.md');
  const useReadme = isDocsOnly(features) && fs.existsSync(readmePath);
  const dataDir = path.join(rootDir, 'data');

  fs.mkdirSync(dataDir, { recursive: true });
  fs.writeFileSync(
    path.join(dataDir, 'home.md'),
    useReadme ? fs.readFileSync(readmePath, 'utf-8') : FALLBACK,
    'utf-8'
  );
}
