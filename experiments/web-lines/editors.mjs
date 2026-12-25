// Two editors that many web apps are made with, on a page of our own. `npm run build` packs them.
import { EditorState as CodeState } from "@codemirror/state";
import { Decoration as CodeDecoration, EditorView as CodeView } from "@codemirror/view";
import { StateEffect, StateField } from "@codemirror/state";
import { baseKeymap } from "prosemirror-commands";
import { history } from "prosemirror-history";
import { keymap } from "prosemirror-keymap";
import { schema } from "prosemirror-schema-basic";
import { EditorState, Plugin, TextSelection } from "prosemirror-state";
import { Decoration, DecorationSet, EditorView } from "prosemirror-view";

// Each redraw marks the text anew, like a spelling or a syntax check does.
function prosemirror(host, lines) {
  let turn = 0;
  const marks = new Plugin({
    props: {
      decorations(state) {
        const found = [];
        state.doc.descendants((node, at) => {
          if (node.isText) found.push(Decoration.inline(at, at + node.nodeSize, { "data-turn": String(turn) }));
        });
        return DecorationSet.create(state.doc, found);
      },
    },
  });
  const paragraphs = lines.map(line => schema.node("paragraph", null, line ? [schema.text(line)] : []));
  const view = new EditorView(host, {
    state: EditorState.create({
      doc: schema.node("doc", null, paragraphs), plugins: [history(), keymap(baseKeymap), marks],
    }),
  });
  return {
    element: view.dom,
    focus: () => view.focus(),
    text() {
      const found = [];
      view.state.doc.forEach(node => found.push(node.textContent));
      return found.join("\n");
    },
    caret(line) {
      let at = 0;
      for (let i = 0; i <= line; i++) at += view.state.doc.child(i).nodeSize;
      view.dispatch(view.state.tr.setSelection(TextSelection.create(view.state.doc, at - 1)));
      view.focus();
    },
    redraw() { turn++; view.dispatch(view.state.tr.setMeta("turn", turn)) },
  };
}

function codemirror(host, lines) {
  let turn = 0;
  const mark = StateEffect.define();
  const marks = StateField.define({
    create: () => CodeDecoration.none,
    update(old, change) {
      for (const effect of change.effects)
        if (effect.is(mark) && change.newDoc.length)
          return CodeDecoration.set([
            CodeDecoration.mark({ attributes: { "data-turn": String(effect.value) } })
              .range(0, change.newDoc.length)]);
      return old.map(change.changes);
    },
    provide: field => CodeView.decorations.from(field),
  });
  const view = new CodeView({
    parent: host, state: CodeState.create({ doc: lines.join("\n"), extensions: [marks] }),
  });
  return {
    element: view.contentDOM,
    focus: () => view.focus(),
    text: () => view.state.doc.toString(),
    caret(line) { view.dispatch({ selection: { anchor: view.state.doc.line(line + 1).to } }); view.focus() },
    redraw() { view.dispatch({ effects: mark.of(++turn) }) },
  };
}

globalThis.editors = { prosemirror, codemirror };
