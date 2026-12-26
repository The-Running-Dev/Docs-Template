import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';

import { writeHomePage } from '../../../scripts/write-home-page';

describe('writeHomePage', () => {
  let root: string;
  const home = () => fs.readFileSync(path.join(root, 'data/home.md'), 'utf-8');

  beforeEach(() => {
    root = fs.mkdtempSync(path.join(os.tmpdir(), 'home-'));
  });
  afterEach(() => fs.rmSync(root, { recursive: true, force: true }));

  it('publishes the README in docs-only mode', () => {
    fs.writeFileSync(path.join(root, 'README.md'), '# My Project\n');
    writeHomePage(root, { docsOnly: true });
    expect(home()).toBe('# My Project\n');
  });

  it('leaves the README out otherwise', () => {
    fs.writeFileSync(path.join(root, 'README.md'), '# My Project\n');
    writeHomePage(root, {});
    expect(home()).not.toContain('My Project');
  });

  it('links to the docs when there is no README', () => {
    writeHomePage(root, { docsOnly: true });
    expect(home()).toContain('](/docs)');
  });
});
