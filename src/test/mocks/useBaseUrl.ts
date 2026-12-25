// Resolution target for a Docusaurus alias; tests replace it with vi.mock.
// One file per alias, because Vitest keys mocks on the resolved path.
export default function useBaseUrl(url: string) {
  return url;
}
