// Inline formatting for platform system notices (`message.role === 'system'`).
//
// System notices stay quiet, single-block centered lines rather than full
// prose/Streamdown cards, and may only link to in-app paths. Parsing into plain
// tokens rendered by Svelte (never `{@html}`) lets notices like `Commitment due`
// and `RepositoryWatch` show bold labels, short `code` spans, paragraph breaks,
// and in-app `[label](/path)` links without opening external links or raw HTML.

const IN_APP_PATH_RE = /^\/(?![\/\\])[^\s\u0000-\u001f\u007f]*$/;

const INLINE_TOKEN_RE =
  /\[([^\[\]\n]*(?:\[[^\[\]\n]*\][^\[\]\n]*)*)\]\((\/(?![\/\\])[^\s()<>"'\u0000-\u001f\u007f]*)\)|\*\*(?!\s)((?:(?!\*\*)[^\n])*?\S)\*\*|`([^`\n]+)`/g;

function pushText(tokens, text) {
  if (!text) return;
  const last = tokens[tokens.length - 1];
  if (last && last.type === 'text') {
    last.text += text;
  } else {
    tokens.push({ type: 'text', text });
  }
}

export function isInAppPath(path) {
  return typeof path === 'string' && IN_APP_PATH_RE.test(path);
}

export function parseSystemNoticeLine(line) {
  const source = String(line ?? '');
  if (!source) return [];

  const tokens = [];
  let cursor = 0;
  INLINE_TOKEN_RE.lastIndex = 0;

  let match;
  while ((match = INLINE_TOKEN_RE.exec(source)) !== null) {
    if (match.index > cursor) {
      pushText(tokens, source.slice(cursor, match.index));
    }
    if (match[1] !== undefined && match[2] !== undefined) {
      if (match[1].trim().length > 0) {
        tokens.push({ type: 'link', label: match[1], href: match[2] });
      } else {
        pushText(tokens, match[0]);
      }
    } else if (match[3] !== undefined) {
      tokens.push({ type: 'strong', text: match[3] });
    } else if (match[4] !== undefined) {
      tokens.push({ type: 'code', text: match[4] });
    }
    cursor = match.index + match[0].length;
  }

  if (cursor < source.length) {
    pushText(tokens, source.slice(cursor));
  }
  return tokens;
}

export function parseSystemNotice(content) {
  const source = String(content ?? '');
  if (!source) return [];

  return source
    .split(/\r?\n+/)
    .filter((line) => line.length > 0)
    .map(parseSystemNoticeLine);
}
