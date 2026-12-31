/**
 * Generated Projects links, checked against what Projects opens for them.
 * The real hooks and components run on a synthetic catalogue; only the data
 * source and the feature flags are replaced.
 */
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, renderHook } from '@testing-library/react';

const state = vi.hoisted(() => ({
  json: {} as Record<string, unknown>,
  projectsPage: true
}));

vi.mock('subzerodev-data-json/react', () => ({ useJson: () => state.json }));
vi.mock('../../../config', () => ({
  useFeaturesConfig: () => ({ projectsPage: state.projectsPage })
}));

import TechTags from '../../CV/TechTags';
import RecentProjects from '../components/RecentProjects';
import ProjectsLink from '../components/ProjectsLink';
import { useProcessor } from '../../Projects/hooks/useProcessor';
import { getTagKey } from '../../../utils/tagKey';

const project = (title: string, tags?: string[]) => ({
  title,
  summary: `${title} summary`,
  lastModified: '2020-01-01',
  ...(tags ? { tags } : {})
});

const catalog = [
  {
    category: 'Backend',
    subCategories: [
      {
        name: 'Data',
        projects: [
          project('Postgres only', ['PostgreSQL']),
          project('Server', ['SQL Server', 'C#', '.NET']),
          project('Lite', ['SQLite']),
          project('Untagged')
        ]
      },
      {
        name: 'Services',
        projects: [
          project('Pipeline', ['DevOps', 'Azure DevOps', 'CI/CD']),
          project('Actions', ['GitHub  Actions', 'State Versioning']),
          project('Upper node', ['Node.JS']),
          project('Lower node', ['Node.js']),
          project('Twice', ['node.js', 'NODE.JS'])
        ]
      }
    ]
  }
];

const loaded = (data: unknown) => ({
  ok: true,
  data,
  loading: false,
  refetch: vi.fn()
});

const withSql = [
  ...catalog,
  {
    category: 'Tools',
    subCategories: [
      { name: 'Migrations', projects: [project('Plain SQL', ['SQL'])] }
    ]
  }
];

/** The titles Projects shows for an address it is given. */
function opened(href: string, data: unknown[] = catalog): string[] {
  const filter = new URL(href, 'https://site.test').searchParams.get('filter')!;
  const { result } = renderHook(() =>
    useProcessor(data as any[], { selectedCategory: filter })
  );

  return result.current.processedData.categories
    .flatMap((category) => category.subCategories)
    .flatMap((sub) => sub.projects.map((item) => item.title))
    .sort();
}

/** Each technology's link address, or null when it is plain text. */
function links(techString: string): Record<string, string | null> {
  const { container, unmount } = render(<TechTags techString={techString} />);
  const found = Object.fromEntries(
    Array.from(container.querySelectorAll('.cv-tech-tag')).map((element) => [
      element.textContent!,
      element.getAttribute('href')
    ])
  );
  unmount();

  return found;
}

beforeEach(() => {
  state.json = loaded(catalog);
  state.projectsPage = true;
});

describe('generated tag links', () => {
  it('does not link SQL or Ops to tags that only contain them', () => {
    expect(links('SQL, Ops')).toEqual({ SQL: null, Ops: null });
  });

  it.each([
    ['SQL', ['Plain SQL']],
    ['SQL Server', ['Server']],
    ['PostgreSQL', ['Postgres only']],
    ['SQLite', ['Lite']]
  ])('keeps %s as its own exact tag', (tag, titles) => {
    state.json = loaded(withSql);

    expect(opened(links(tag)[tag]!, withSql)).toEqual(titles);
  });

  it.each([
    ['GitHub Actions', ['Actions']],
    ['github    ACTIONS', ['Actions']],
    ['SQL Server', ['Server']],
    ['State Versioning', ['Actions']],
    ['C#', ['Server']],
    ['.NET', ['Server']],
    ['CI/CD', ['Pipeline']],
    ['Node.js', ['Lower node', 'Twice', 'Upper node']]
  ])('links %s to the projects that carry it', (tag, titles) => {
    expect(opened(links(tag)[tag]!)).toEqual(titles);
  });

  it('encodes characters that have a meaning in an address', () => {
    expect(links('C#, CI/CD')).toEqual({
      'C#': '/projects?filter=tag-c%23',
      'CI/CD': '/projects?filter=tag-ci%2Fcd'
    });
  });

  it('links recent project tags by the same rule', () => {
    const { container } = render(
      <RecentProjects
        projects={[project('Recent', ['GitHub  Actions', 'Ops'])] as any}
      />
    );

    const anchors = Array.from(
      container.querySelectorAll('a.portfolioProjectTag')
    );
    expect(anchors.map((a) => a.textContent)).toEqual(['GitHub  Actions']);
    expect(opened(anchors[0].getAttribute('href')!)).toEqual(['Actions']);
  });

  it.each([
    ['unknown tag', loaded(catalog)],
    ['missing catalogue', loaded(null)],
    ['loading catalogue', { loading: true, refetch: vi.fn() }],
    [
      'failed catalogue',
      { ok: false, message: 'no source', loading: false, refetch: vi.fn() }
    ]
  ])('makes no link for an %s', (name, json) => {
    state.json = json;
    const tag = name === 'unknown tag' ? 'COBOL' : 'DevOps';

    expect(links(tag)).toEqual({ [tag]: null });
  });

  it('keeps configured links and the disabled Projects page', () => {
    const anchor = (configuredLink: string) =>
      render(
        <ProjectsLink configuredLink={configuredLink} filter="tag-none">
          label
        </ProjectsLink>
      ).container.querySelector('a');

    expect(anchor('/elsewhere')?.getAttribute('href')).toBe('/elsewhere');

    state.projectsPage = false;
    expect(anchor('/elsewhere')).toBeNull();
    expect(links('DevOps')).toEqual({ DevOps: null });
  });

  it('keeps category and subcategory filters', () => {
    const { container } = render(
      <ProjectsLink filter="category-backend">label</ProjectsLink>
    );
    const href = container.querySelector('a')!.getAttribute('href')!;

    expect(href).toBe('/projects?filter=category-backend');
    expect(opened(href)).toHaveLength(9);
    expect(opened('/projects?filter=Backend-Data')).toHaveLength(4);
  });

  it('leaves full-text search matching parts of words', () => {
    const { result } = renderHook(() =>
      useProcessor(catalog as any[], { searchTerm: 'sql' })
    );

    expect(
      result.current.processedData.categories
        .flatMap((category) => category.subCategories)
        .flatMap((sub) => sub.projects.map((item) => item.title))
        .sort()
    ).toEqual(['Lite', 'Postgres only', 'Server']);
  });

  it('forms one key from case and repeated spaces', () => {
    expect(getTagKey('GitHub   Actions')).toBe('github-actions');
    expect(getTagKey('github-actions')).toBe('github-actions');
  });
});
