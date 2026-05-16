# i18n extraction spec (follow exactly)

Goal: replace **user-visible** hardcoded Chinese strings in assigned Vue/TS files with
`getMessage('key')` calls, and emit a JSON fragment of the new keys. A central merge
step adds the keys to `_locales/en/messages.json` and `_locales/zh_CN/messages.json`.

## What IS user-visible (translate these)

- Text nodes inside `<template>` (between tags).
- Bound display attributes: `placeholder`, `title`, `data-tooltip`, `aria-label`,
  `alt`, and any attribute whose value is shown to the user.
- Script strings shown to the user: `alert(...)`, `confirm(...)`, toast/notification
  text, validation messages returned to the UI, and string defaults that get assigned
  to reactive state that renders (e.g. `errorMessage.value = '...'`).

## What is NOT user-visible (DO NOT touch)

- Comments: `// ...`, `/* ... */`, `<!-- ... -->`.
- `console.log/warn/error/debug(...)` arguments.
- `throw new Error('...')` unless that message is rendered to the UI.
- Internal identifiers, keys, enum values, CSS classes.

## How to replace

- Static template attribute: `placeholder="中文"` → `:placeholder="getMessage('key')"`
  (add the `:` to make it a binding). For already-bound `:title="..."` keep bound.
- Template text: `<span>中文</span>` → `<span>{{ getMessage('key') }}</span>`.
- Ternary text: `{{ a ? '中' : '文' }}` → `{{ a ? getMessage('k1') : getMessage('k2') }}`.
- Interpolated string `\`删除 "${x}" 吗\`` → `getMessage('key', [x])` and the message
  text uses a named placeholder `$NAME$` (see placeholders below).
- Ensure the file imports getMessage. In `<script setup>` / TS:
  `import { getMessage } from '@/utils/i18n';` (add if absent; check first).

## Key naming

- camelCase, prefixed with the assigned prefix for your batch (e.g. `prop_`, `bld_`,
  `side_`, `popup_`). Make keys descriptive and unique across the whole batch.
- Reuse common keys for trivially identical strings _within your own fragment_ (e.g.
  one `prop_cancel` for repeated 取消). Do NOT assume keys from other batches exist.

## Placeholders (for interpolated strings)

Chrome i18n uses named placeholders. In the fragment, list them and write the message
with `$NAME$`. Example fragment entry:
`"side_confirmDeleteMarker": { "en": "Delete \"$NAME$\"?", "zh": "确定删除 \"$NAME$\"?", "desc": "...", "placeholders": ["NAME"] }`
Call site: `getMessage('side_confirmDeleteMarker', [marker.name])` (positional → $1 maps
to first placeholder, etc.).

## Output fragment

Write `scripts/i18n-fragments/<your-fragment-name>.json`:

```json
{
  "<key>": {
    "en": "<English>",
    "zh": "<original Chinese>",
    "desc": "<short context>",
    "placeholders": ["NAME"]
  }
}
```

`placeholders` is optional (omit if none). `zh` must be the EXACT original Chinese
removed from source. English must be natural, concise UI English.

## Do not

- Do not edit `_locales/*` (central merge handles it).
- Do not reformat unrelated code or change logic.
- Do not translate the `.output/` build dir or test files.
