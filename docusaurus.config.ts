import { themes as prismThemes } from 'prism-react-renderer';
import type { Config } from '@docusaurus/types';
import type * as Preset from '@docusaurus/preset-classic';

import { getData } from './src/data';
import { GlobalConfig } from './src/entities';
import { filterNavbarItems } from './src/config/FeaturesConfig/docsOnly';
import { globalConfig as configData } from './data/';

const globalConfig = getData<GlobalConfig>(configData);
const config: Config = {
  ...globalConfig.site,
  trailingSlash: false,
  favicon: 'img/favicon.ico',
  onBrokenLinks: 'warn',
  onBrokenMarkdownLinks: 'warn',
  markdown: {
    mermaid: true
  },
  themes: ['@docusaurus/theme-mermaid'],
  // Opt-in: MCP_CONTENT=true also writes the MCP content bundle to
  // artifacts/mcp-content/v1/ for the SubZeroDev MCP content host, which accepts
  // only an https site url (apart from loopback). The plugin needs Node 22 or
  // later. A project with its own config has to add the plugin there.
  // Spread so that the key is absent when it is off.
  ...(process.env.MCP_CONTENT === 'true'
    ? {
        plugins: [
          [
            '@subzerodevelopment/docusaurus-plugin-mcp-content',
            { sourceId: 'docs-template' }
          ]
        ]
      }
    : {}),
  i18n: {
    defaultLocale: 'en',
    locales: ['en']
  },
  presets: [
    [
      'classic',
      {
        docs: {
          sidebarPath: './sidebars.ts',
          path: 'docs',
          id: 'default',
          routeBasePath: 'docs'
        },
        theme: {
          customCss: './static/themes/default.css'
        }
      } satisfies Preset.Options
    ]
  ],
  themeConfig: {
    ...globalConfig.theme,
    image: 'img/docusaurus-social-card.jpg',
    navbar: {
      ...globalConfig?.theme?.navbar,
      hideOnScroll: false,
      items: filterNavbarItems(globalConfig.features, [
        {
          type: 'doc',
          docId: 'template-overview',
          position: 'left',
          label: 'Docs'
        },
        {
          type: 'custom-CV',
          position: 'left'
        },
        {
          type: 'custom-Portfolio',
          position: 'left'
        },
        {
          type: 'custom-Projects',
          position: 'left'
        },
        {
          type: 'custom-NavBarLinks',
          position: 'left'
        },
        {
          type: 'custom-VersionDisplay',
          position: 'right'
        },
        {
          type: 'custom-ThemeSwitcher',
          position: 'right'
        },
        {
          type: 'custom-TextSizeSwitcher',
          position: 'right'
        },
        {
          type: 'custom-ReaderMode',
          position: 'right'
        },
        {
          type: 'custom-Admin',
          position: 'right'
        }
      ])
    },
    colorMode: {
      defaultMode: 'dark',
      disableSwitch: false,
      respectPrefersColorScheme: false
    },
    prism: {
      theme: prismThemes.github,
      darkTheme: prismThemes.dracula
    }
  } satisfies Preset.ThemeConfig
};

export default config;
