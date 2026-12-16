declare module 'monaco-vim' {
  export const VimMode: { Vim: { defineEx: (name: string, short: string, handler: () => void) => void } }
  export function initVimMode(editor: unknown, status: HTMLElement): { dispose: () => void }
}
