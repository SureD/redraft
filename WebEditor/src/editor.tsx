import { getBlockInfoFromNode, getNodeById } from "@blocknote/core";
import { SuggestionMenu } from "@blocknote/core/extensions";
import { closeHistory } from "prosemirror-history";
import { flushSync } from "react-dom";
import { createRoot } from "react-dom/client";
import { Selection as PMSelection } from "prosemirror-state";
import { checkRaster, uploadRaster } from "./media";
import { createEditor, type Blocks, type Editor } from "./schema";
import { WritingView } from "./view";

type Open = { token: string; blocks: Blocks; editable: boolean; focus: boolean; focusAtEnd?: boolean; headerHeight?: number };
type Configuration = { editable?: boolean; highlight?: string | null; reveal?: boolean };
type ProofreadingEdit = {
  token: string; version: number; requestID: string; blockID: string;
  paragraph: string; original: string; replacement: string;
};
type Selection = { id: string; location?: number; length?: number };
type FocusPosition = "start" | "end";
type Checkpoint = "ready" | "composing" | "importing";
type Message = { kind: "ready" }
  | { kind: "change"; token: string; blocks: Blocks; version: number; proofreadingID?: string }
  | ({ kind: "selection"; token: string } & Selection)
  | { kind: "headerScroll"; token: string; offset: number }
  | { kind: "focusTitle"; token: string }
  | { kind: "checkpoint"; id: string; token: string; version: number; status: Checkpoint }
  | { kind: "composition"; token: string; active: boolean } | { kind: "error"; token: string; message: string };

declare global {
  interface Window {
    webkit: { messageHandlers: {
      redraft: { postMessage(message: Message): void };
      redraftImage: { postMessage(image: { token: string; dataURL: string }): Promise<string> };
    } };
    redraft: {
      open(data: Open): void; configure(data: Configuration): void; focus(position?: FocusPosition): void;
      checkpoint(token: string, id: string): Promise<boolean>;
      applyProofreading(edit: ProofreadingEdit): boolean; markdown(paths?: Record<string, string>): string;
    };
  }
}
const host = document.getElementById("writing")!;
const highlightStyle = document.createElement("style");
document.head.append(highlightStyle);
let current: WritingSession | undefined;
function post(message: Message) { window.webkit.messageHandlers.redraft.postMessage(message); }
function error(token: string, cause: unknown) {
  post({ kind: "error", token, message: cause instanceof Error ? cause.message : String(cause) });
}
const root = createRoot(host, { onUncaughtError: cause => error(current?.token ?? "", cause) });
const compositionSettleMilliseconds = 30;

// One ProseMirror history per authoritative token, not one history per block/render.
class WritingSession {
  readonly editor: Editor;
  readonly token: string;
  editable: boolean;
  private published: Editor["prosemirrorState"]["doc"];
  private version = 0;
  private proofreadingID?: string;
  private readonly events = new AbortController();
  private composing = false;
  private pendingCompositionConfirm = false;
  private finishTimer?: number;
  private imageUploads = 0;
  private nextEditable?: boolean;
  private highlight: string | null = null;
  private selectionQueued = false;
  private lastSelection?: string;

  constructor(data: Open) {
    this.token = data.token;
    this.editable = data.editable;
    const report = (cause: unknown) => { if (current === this) error(this.token, cause); };
    this.editor = createEditor(data.blocks, async file => {
      try { return await this.upload(file); }
      catch (cause) { report(cause); throw cause; }
    }, report);
    this.published = this.editor.prosemirrorState.doc;
  }

  private async upload(file: File) {
    this.imageUploads++;
    try { return await uploadRaster(file, this.token, () => current === this && this.editable); }
    finally { this.imageUploads--; }
  }

  render() {
    flushSync(() => root.render(<WritingView key={this.token} editor={this.editor} editable={this.editable}
      canUseBlockTools={() => this.editable && !this.composing} />));
  }

  focus(position?: FocusPosition) {
    if (!this.editable) return;
    if (position) this.editor.transact(tr => tr.setSelection(
      position === "start" ? PMSelection.atStart(tr.doc) : PMSelection.atEnd(tr.doc),
    ).scrollIntoView());
    this.editor.focus();
  }

  listen(headerHeight = 0) {
    const { signal } = this.events;
    const opts = { capture: true, signal };
    host.style.setProperty("--header-height", headerHeight + "px");
    window.scrollTo(0, 0);
    if (headerHeight) {
      let previous = -1;
      const syncHeader = () => {
        const offset = Math.min(headerHeight, Math.max(0, window.scrollY));
        if (offset === previous) return;
        previous = offset;
        post({ kind: "headerScroll", token: this.token, offset });
      };
      syncHeader();
      window.addEventListener("scroll", syncHeader, { signal, passive: true });
    }
    const body = this.editor.domElement!;
    const off = [
      this.editor.onChange(() => { if (!this.composing) this.publish(); }),
      this.editor.onSelectionChange(() => this.queueSelection()),
      this.editor.onFocusChange((_, { focused }) => { if (focused) this.queueSelection(); }),
    ];
    signal.addEventListener("abort", () => off.forEach(fn => fn()), { once: true });
    body.addEventListener("compositionstart", () => this.beginComposition(), opts);
    body.addEventListener("compositionupdate", () => this.beginComposition(), opts);
    body.addEventListener("compositionend", () => {
      // On WebKit the DOM observer can still have the commit queued *after*
      // compositionend. Let the input and ProseMirror's end-composition pass finish.
      this.pendingCompositionConfirm = true;
      clearTimeout(this.finishTimer);
      this.finishTimer = window.setTimeout(() => {
        this.finishTimer = undefined;
        this.endComposition();
      }, compositionSettleMilliseconds);
    }, opts);
    host.addEventListener("keydown", event => {
      if (!(event.target instanceof Node) || !body.contains(event.target)) return;
      if (event.isComposing) {
        this.pendingCompositionConfirm = false;
        return;
      }
      const imeKey = event.keyCode === 229 || event.key === "Process";
      if (imeKey) {
        // WebKit dispatches keydown(keyCode 229, isComposing false) after compositionend
        // for the key that confirmed an IME candidate. Block ProseMirror/BlockNote keymaps
        // without interfering with non-composing keys that start a new composition.
        const wasPending = this.pendingCompositionConfirm;
        this.pendingCompositionConfirm = false;
        if (this.composing || wasPending || event.key === "Enter") {
          event.preventDefault();
          event.stopImmediatePropagation();
        }
        return;
      }
      if (this.pendingCompositionConfirm) {
        this.pendingCompositionConfirm = false;
        if (event.key === "Enter" && !event.altKey && !event.ctrlKey && !event.metaKey && !event.shiftKey) {
          event.preventDefault();
          event.stopImmediatePropagation();
        }
      }
    }, opts);
    host.addEventListener("keyup", () => { this.pendingCompositionConfirm = false; }, opts);
    host.addEventListener("pointerdown", () => { this.pendingCompositionConfirm = false; }, opts);
    body.addEventListener("keydown", event => {
      if ((event.key !== "ArrowUp" && event.key !== "ArrowDown") ||
        event.altKey || event.ctrlKey || event.metaKey || event.shiftKey ||
        event.isComposing || this.composing || !this.editable) return;
      if (this.editor.getExtension(SuggestionMenu)?.shown()) return;
      const { doc, selection } = this.editor.prosemirrorState;
      if (event.key === "ArrowUp") {
        if (!selection.eq(PMSelection.atStart(doc)) ||
          !Array.isArray(this.editor.getTextCursorPosition().block.content)) return;
        event.preventDefault();
        window.scrollTo(0, 0);
        post({ kind: "focusTitle", token: this.token });
        return;
      }
      if (!selection.eq(PMSelection.atEnd(doc))) return;
      const block = this.editor.getTextCursorPosition().block;
      if (block.type !== "table" && block.type !== "image") return;
      // The stock trailing widget is mouse-only at the end of a table.
      // Only intercept the document boundary, not navigation between cells or lines.
      event.preventDefault(); event.stopImmediatePropagation();
      this.editor.transact(tr => { this.continueAfter(block.id); tr.scrollIntoView(); });
    }, opts);
    body.addEventListener("paste", event => this.receiveFiles(event, event.clipboardData), opts);
    body.addEventListener("drop", event => this.receiveFiles(event, event.dataTransfer), opts);
    body.addEventListener("auxclick", event => {
      if (event.target instanceof Element && event.target.closest("a[href]")) event.preventDefault();
    }, opts);
    body.addEventListener("click", event => {
      const el = event.target instanceof Element ? event.target : null;
      if (el?.closest("a[href]")) event.preventDefault();
      const id = el?.closest<HTMLElement>(".bn-block[data-id]")?.dataset.id;
      if (this.editable) this.queueSelection();
      else if (id) this.sendSelection({ id });
    }, opts);
    this.published = this.editor.prosemirrorState.doc;
  }

  stop() {
    this.events.abort();
    clearTimeout(this.finishTimer);
    highlightStyle.textContent = "";
  }

  async checkpoint(id: string): Promise<boolean> {
    // Give ProseMirror's DOM observer a turn, and allow a confirmed candidate to settle.
    await new Promise(resolve => window.setTimeout(resolve, 0));
    if (this.finishTimer !== undefined) {
      await new Promise(resolve => window.setTimeout(resolve, compositionSettleMilliseconds));
    }
    if (current !== this) return false;
    if (!this.composing) this.publish();
    const status = this.composing ? "composing" : this.imageUploads ? "importing" : "ready";
    // This acknowledgement follows any pending changes on the same bridge.
    post({ kind: "checkpoint", id, token: this.token, version: this.version, status });
    return true;
  }

  private publish(force = false) {
    if (current !== this || !this.editable) return;
    const doc = this.editor.prosemirrorState.doc;
    if (!force && this.published.eq(doc)) return;
    // WK's structured message body does not accept undefined (e.g. an unset
    // image width); absent properties are omitted and missing array cells become null.
    const blocks: Blocks = JSON.parse(JSON.stringify(this.editor.document));
    post({ kind: "change", token: this.token, blocks, version: ++this.version,
      ...(this.proofreadingID ? { proofreadingID: this.proofreadingID } : {}) });
    this.published = doc;
  }

  private beginComposition() {
    if (!this.editable) return;
    clearTimeout(this.finishTimer);
    this.finishTimer = undefined;
    this.pendingCompositionConfirm = false;
    if (this.composing) return;
    this.composing = true;
    post({ kind: "composition", token: this.token, active: true });
  }

  private endComposition() {
    if (!this.composing || current !== this) return;
    this.pendingCompositionConfirm = false;
    this.publish(true);
    this.composing = false;
    post({ kind: "composition", token: this.token, active: false });
    this.queueSelection();
    if (this.nextEditable !== undefined) this.configure({ editable: this.nextEditable });
    this.nextEditable = undefined;
  }

  private sendSelection(selection: Selection) {
    const key = JSON.stringify(selection);
    if (key === this.lastSelection) return;
    this.lastSelection = key;
    post({ kind: "selection", token: this.token, ...selection });
  }

  private queueSelection() {
    if (this.selectionQueued || this.composing) return;
    this.selectionQueued = true;
    // Tiptap reports selectionUpdate before update; publish newly inserted IDs
    // to native in their document before referring to them as the selection.
    queueMicrotask(() => {
      this.selectionQueued = false;
      if (current !== this || this.composing || !this.editable) return;
      const block = this.editor.getTextCursorPosition().block;
      const { $from, $to } = this.editor.prosemirrorState.selection;
      const selection: Selection = { id: block.id };
      if ($from.sameParent($to) && $from.parent.isTextblock && $from.parent.type.name === block.type) {
        selection.location = $from.parentOffset;
        selection.length = $to.parentOffset - $from.parentOffset;
      }
      this.sendSelection(selection);
    });
  }

  configure({ editable, highlight, reveal }: Configuration) {
    if (editable !== undefined) {
      if (this.composing) this.nextEditable = editable;
      else if (editable !== this.editable) {
        this.editable = this.editor.isEditable = editable;
        this.render();
      }
    }
    if (highlight === undefined || (highlight === this.highlight && !reveal)) return;
    this.highlight = highlight;
    this.lastSelection = undefined; // A click can reselect a block after native highlighted another one.
    const selector = highlight ? `.bn-block[data-id="${CSS.escape(highlight)}"]` : null;
    // Do not touch DOM managed by ProseMirror or dispatch a cursor transaction.
    highlightStyle.textContent = selector ? `.redraft-paper ${selector} > .bn-block-content { background: var(--review-fill); box-shadow: -3px 0 var(--mark); border-radius: 2px; }` : "";
    if (selector) host.querySelector(selector)?.scrollIntoView({ block: "nearest", inline: "nearest" });
  }

  applyProofreading(edit: ProofreadingEdit): boolean {
    if (edit.token !== this.token || edit.version !== this.version || !this.editable || this.composing ||
      !edit.original || edit.original === edit.replacement) return false;
    const state = this.editor.prosemirrorState;
    if (!this.published.eq(state.doc)) return false;
    const block = getNodeById(edit.blockID, state.doc);
    if (!block) return false;
    const info = getBlockInfoFromNode(block.node, block.posBeforeNode);
    if (!info.hasContent || !info.content.node.isTextblock) return false;
    const node = info.content.node;
    let paragraph = "";
    let mapped = true;
    node.forEach(child => {
      if (child.isText) paragraph += child.text!;
      else if (child.type.name === "hardBreak") paragraph += "\n";
      else mapped = false;
    });
    if (!mapped || paragraph !== edit.paragraph) return false;
    const start = paragraph.indexOf(edit.original);
    if (start < 0 || paragraph.indexOf(edit.original, start + 1) >= 0) return false;
    const end = start + edit.original.length;
    let marks: typeof node.marks | undefined;
    let textOnly = true;
    node.nodesBetween(start, end, child => {
      if (child.isText) marks = marks?.filter(mark => mark.isInSet(child.marks)) ?? child.marks;
      else textOnly = false;
      return false;
    });
    if (!textOnly) return false;

    const from = info.contentStart + start;
    const to = info.contentStart + end;
    this.proofreadingID = edit.requestID;
    try {
      this.editor.transact(tr => {
        closeHistory(tr);
        if (edit.replacement) tr.replaceWith(from, to, state.schema.text(edit.replacement, marks));
        else tr.delete(from, to);
      });
      this.editor.transact(tr => { closeHistory(tr); });
      return true;
    } finally {
      this.proofreadingID = undefined;
    }
  }

  private continueAfter(id: string) {
    const next = this.editor.getNextBlock(id);
    const typing = next?.type === "paragraph" && !next.content.length ? next
      : this.editor.insertBlocks([{ type: "paragraph" }], id, "after")[0];
    this.editor.setTextCursorPosition(typing);
  }

  private receiveFiles(event: ClipboardEvent | DragEvent, data: DataTransfer | null) {
    const files = Array.from(data?.files ?? []);
    if (!files.length) return; // Ordinary content uses BlockNote's rich paste and drag handlers.
    event.preventDefault();
    event.stopImmediatePropagation();
    if (!this.editable) return;
    try { files.forEach(checkRaster); }
    catch (cause) { error(this.token, cause); return; }
    const target = event.type === "drop" && event.target instanceof Element
      ? event.target.closest<HTMLElement>(".bn-block[data-id]") : null;
    const id = target?.dataset.id || this.editor.getTextCursorPosition().block.id;
    const atPaste = this.editor.prosemirrorState;
    const before = target && event instanceof DragEvent && event.clientY < target.getBoundingClientRect().top + target.offsetHeight / 2;
    void (async () => {
      const images: { type: "image"; props: { url: string; name: string } }[] = [];
      for (const file of files) images.push({ type: "image" as const, props: { url: await this.upload(file), name: file.name } });
      const anchor = this.editor.getBlock(id);
      if (current !== this || !this.editable || !anchor) return;
      const state = this.editor.prosemirrorState;
      const continueWriting = event.type === "paste" && this.editor.isFocused() &&
        state.doc === atPaste.doc && state.selection.eq(atPaste.selection);
      this.editor.transact(() => {
        let last: string;
        if (anchor.type === "paragraph" && !anchor.content.length && !anchor.children.length) {
          const first = this.editor.updateBlock(id, images[0]);
          last = images.length === 1 ? first.id : this.editor.insertBlocks(images.slice(1), id, "after").at(-1)!.id;
        } else last = this.editor.insertBlocks(images, id, before ? "before" : "after").at(-1)!.id;
        // Match the slash menu's writing flow, but don't move a caret that the
        // author has already moved while native was storing the file.
        if (continueWriting) this.continueAfter(last);
      });
    })().catch(cause => { if (current === this) error(this.token, cause); });
  }
}

window.redraft = {
  open(data) {
    try {
      if (data.token === current?.token) return;
      const next = new WritingSession(data);
      const old = current;
      old?.stop();
      current = next;
      next.render();
      old?.editor._tiptapEditor.destroy(); // React has now unmounted its old view.
      next.listen(data.headerHeight);
      if (data.focus) next.focus(data.focusAtEnd ? "end" : undefined);
    } catch (cause) { error(data.token, cause); }
  },
  configure(data) { current?.configure(data); },
  focus(position) { current?.focus(position); },
  async checkpoint(token, id) {
    if (current?.token !== token) return false;
    return current.checkpoint(id);
  },
  applyProofreading(edit) { return current?.applyProofreading(edit) ?? false; },
  markdown(paths) {
    if (!current) return "";
    const { editor } = current;
    if (!paths) return editor.blocksToMarkdownLossy();
    const blocks = structuredClone(editor.document);
    function rewriteImages(items: typeof blocks) {
      for (const block of items) {
        if (block.type === "image" && block.props.url) {
          const path = paths![block.id.toLowerCase()];
          if (!path) throw new Error(`缺少图片 ${block.id} 的导出路径。`);
          block.props = { ...block.props, url: path };
        }
        rewriteImages(block.children);
      }
    }
    rewriteImages(blocks);
    return editor.blocksToMarkdownLossy(blocks);
  },
};
post({ kind: "ready" });
