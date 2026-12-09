// The notes source editor on the web build: CodeMirror 6 with optional Vim
// keys, driven from Dart (lib/widgets/source_editor_web.dart) through
// window.RecettasEditor. Every change is reported back so the Flutter
// preview next to it updates live.
import { EditorState, Compartment, EditorSelection } from "@codemirror/state";
import {
  EditorView, keymap, drawSelection, highlightActiveLine, placeholder,
} from "@codemirror/view";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { markdown } from "@codemirror/lang-markdown";
import { syntaxHighlighting, HighlightStyle, indentOnInput } from "@codemirror/language";
import { searchKeymap, highlightSelectionMatches } from "@codemirror/search";
import { tags as t } from "@lezer/highlight";
import { vim, Vim, getCM } from "@replit/codemirror-vim";

// JetBrains Mono (SIL OFL), served next to this bundle in editor/fonts/.
(function loadFont() {
  const base = (document.currentScript && document.currentScript.src || "editor/note_editor.js")
    .replace(/[^/]*$/, "") + "fonts/";
  const face = (weight, style, file) =>
    `@font-face{font-family:'JetBrains Mono';font-weight:${weight};font-style:${style};` +
    `font-display:swap;src:url('${base}${file}') format('woff2');}`;
  const css = document.createElement("style");
  css.textContent =
    face(400, "normal", "jetbrains-mono-latin-400-normal.woff2") +
    face(700, "normal", "jetbrains-mono-latin-700-normal.woff2") +
    face(400, "italic", "jetbrains-mono-latin-400-italic.woff2");
  document.head.appendChild(css);
})();

const theme = EditorView.theme({
  "&": { height: "100%", backgroundColor: "#FFFFFF", color: "#2D1B14", fontSize: "14px" },
  "&.cm-focused": { outline: "none" },
  ".cm-scroller": {
    fontFamily: "'JetBrains Mono', 'Cascadia Code', Consolas, monospace",
    lineHeight: "1.55",
  },
  ".cm-content": { padding: "10px 4px 40px", caretColor: "#FF8C42" },
  ".cm-activeLine": { backgroundColor: "#FFF8F3" },
  ".cm-selectionBackground, &.cm-focused .cm-selectionBackground": { backgroundColor: "#FFE4D6 !important" },
  ".cm-cursor": { borderLeftColor: "#FF8C42", borderLeftWidth: "2px" },
  ".cm-fat-cursor": { background: "#FFB366 !important", color: "#2D1B14 !important" },
  "&:not(.cm-focused) .cm-fat-cursor": { background: "none !important", outline: "1px solid #FFB366" },
  ".cm-panels": { backgroundColor: "#FFF8F3", color: "#2D1B14", borderTop: "1px solid #FFE4D6" },
  ".cm-vim-panel input": { fontFamily: "inherit" },
  ".cm-placeholder": { color: "#B8A89F" },
});

const highlight = HighlightStyle.define([
  { tag: t.heading1, fontWeight: "800", fontSize: "1.25em" },
  { tag: t.heading2, fontWeight: "800", fontSize: "1.12em" },
  { tag: [t.heading3, t.heading4, t.heading5, t.heading6], fontWeight: "700" },
  { tag: t.strong, fontWeight: "700" },
  { tag: t.emphasis, fontStyle: "italic" },
  { tag: t.strikethrough, textDecoration: "line-through" },
  { tag: [t.link, t.url], color: "#E67828" },
  { tag: t.monospace, color: "#8B4513" },
  { tag: t.quote, color: "#8B4513", fontStyle: "italic" },
  { tag: [t.processingInstruction, t.meta, t.contentSeparator], color: "#A88F80" },
  { tag: t.list, color: "#E67828" },
]);

// ::: directive lines and the ==highlight== / {.pill} extras, coloured
// with a light decoration on top of the Markdown highlighting.
const directiveLine = EditorView.baseTheme({
  ".cm-line.cm-directive": { color: "#7B4FA6", fontWeight: "600" },
});
import { ViewPlugin, Decoration } from "@codemirror/view";
const directives = ViewPlugin.fromClass(class {
  constructor(view) { this.decorations = this.build(view); }
  update(u) { if (u.docChanged || u.viewportChanged) this.decorations = this.build(u.view); }
  build(view) {
    const marks = [];
    for (const { from, to } of view.visibleRanges) {
      for (let pos = from; pos <= to;) {
        const line = view.state.doc.lineAt(pos);
        if (/^:{3,}/.test(line.text)) marks.push(Decoration.line({ class: "cm-directive" }).range(line.from));
        pos = line.to + 1;
      }
    }
    return Decoration.set(marks);
  }
}, { decorations: (v) => v.decorations });

let exDefined = false;

function create(parent, text, opts) {
  opts = opts || {};
  const vimMode = new Compartment();
  let silent = false;
  const view = new EditorView({
    parent,
    state: EditorState.create({
      doc: text || "",
      extensions: [
        vimMode.of(opts.vim ? vim() : []), // must come first
        history(),
        drawSelection(),
        highlightActiveLine(),
        highlightSelectionMatches(),
        indentOnInput(),
        EditorView.lineWrapping,
        markdown(),
        syntaxHighlighting(highlight),
        directiveLine,
        directives,
        theme,
        placeholder(opts.placeholder || ""),
        keymap.of([
          { key: "Mod-s", run: () => { opts.onSave && opts.onSave(); return true; } },
          ...defaultKeymap, ...historyKeymap, ...searchKeymap, indentWithTab,
        ]),
        EditorView.updateListener.of((u) => {
          if (u.docChanged && !silent && opts.onChange) opts.onChange(u.state.doc.toString());
        }),
      ],
    }),
  });

  if (!exDefined) {
    exDefined = true;
    // :w saves now, :q / :wq go back to the list (Dart decides what that means).
    Vim.defineEx("write", "w", (cm) => cm.cm6 && cm.cm6._recettas?.onSave?.());
    Vim.defineEx("quit", "q", (cm) => cm.cm6 && cm.cm6._recettas?.onQuit?.());
    Vim.defineEx("wq", "wq", (cm) => { cm.cm6?._recettas?.onSave?.(); cm.cm6?._recettas?.onQuit?.(); });
    Vim.map("jk", "<Esc>", "insert");
  }
  view._recettas = opts;

  const replaceSelection = (fn) => {
    const s = view.state;
    view.dispatch(s.changeByRange((r) => {
      const inner = s.sliceDoc(r.from, r.to);
      const { insert, from, to } = fn(inner, r, s);
      return { changes: { from: r.from, to: r.to, insert }, range: EditorSelection.range(r.from + from, r.from + to) };
    }));
    view.focus();
  };

  return {
    getValue: () => view.state.doc.toString(),
    setValue: (value) => {
      if (value === view.state.doc.toString()) return;
      silent = true;
      const head = Math.min(view.state.selection.main.head, value.length);
      view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: value }, selection: { anchor: head } });
      silent = false;
    },
    focus: () => view.focus(),
    setVim: (on) => view.dispatch({ effects: vimMode.reconfigure(on ? vim() : []) }),
    /** Wraps the selection in left/right (bold, highlight, [[link]]). */
    wrap: (left, right) => replaceSelection((inner) => ({
      insert: left + inner + right,
      from: left.length,
      to: left.length + inner.length,
    })),
    /** Inserts a block on its own lines; the cursor goes to cursorAt in it. */
    insertBlock: (block, cursorAt) => replaceSelection((inner, r, s) => {
      const before = s.sliceDoc(Math.max(0, r.from - 2), r.from);
      const lead = r.from === 0 || before.endsWith("\n\n") ? "" : before.endsWith("\n") ? "\n" : "\n\n";
      let insert = block;
      let cursor = cursorAt < 0 ? block.length : cursorAt;
      if (inner && block.includes("\n\n:::")) {
        insert = block.replace("\n\n:::", "\n" + inner + "\n:::");
        cursor = insert.length;
      }
      return { insert: lead + insert, from: lead.length + cursor, to: lead.length + cursor };
    }),
    destroy: () => view.destroy(),
    vimActive: () => !!getCM(view),
  };
}

window.RecettasEditor = { create };
