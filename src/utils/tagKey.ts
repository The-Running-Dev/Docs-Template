/**
 * The one form a tag takes in a `tag-` filter key. Link eligibility and the
 * Projects filter both compare tags in this form, exactly, so a generated link
 * never opens an empty page. Full-text search does not use it.
 */
export function getTagKey(tag: string): string {
  return tag.toLowerCase().replace(/\s+/g, '-');
}
