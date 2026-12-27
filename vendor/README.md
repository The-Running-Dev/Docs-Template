# Packed MCP packages

Two packages from [SubZeroDev.Mcp](https://github.com/The-Running-Dev/SubZeroDev.Mcp)
(MIT), packed with `npm pack` from commit `ba67ee7` because they are not on npm
yet:

- `@subzerodevelopment/docusaurus-plugin-mcp-content`
- `@subzerodevelopment/mcp-contracts`, which the plugin depends on

## Turn the plugin on

It is off unless `MCP_CONTENT` is `true` at build time:

```powershell
$env:MCP_CONTENT = 'true'; pnpm run build
```

The build then also writes `artifacts/mcp-content/v1/`, which the SubZeroDev MCP
content host reads. The plugin needs Node 22 or later. The host accepts only an
`https` site URL, apart from loopback addresses.

The switch is in this repository's `docusaurus.config.ts` only. A project that
brings its own config has to add the plugin there.

## Update or remove

To update, pack both packages in SubZeroDev.Mcp after `npm run build`, replace
the files here and run `pnpm install`. If the version changed, first change the
file names in `package.json` and `pnpm-workspace.yaml`. Once the packages are on npm, point
`package.json` at the published versions, remove the override in
`pnpm-workspace.yaml`, the `COPY vendor` line in the `Dockerfile`, the
`!vendor/*.tgz` line in `.gitignore`, and this folder.
