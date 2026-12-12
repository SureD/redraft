import type { Editor } from "./schema";

// WebKit sizes the insertion bar from the font's full ascent and descent.
// Paint only the bar outside ProseMirror; the selection and IME remain native.
export function attachWritingCaret(editor: Editor) {
  const events = new AbortController();
  const { signal } = events;
  const body = editor.domElement!;
  const caret = document.createElement("div");
  caret.className = "redraft-caret";
  caret.setAttribute("aria-hidden", "true");
  caret.hidden = true;
  document.body.append(caret);

  let frame = 0;
  function hide() {
    caret.hidden = true;
  }

  function draw() {
    frame = 0;
    const selection = window.getSelection();
    if (!editor.isEditable || !document.hasFocus() || document.activeElement !== body ||
      !selection?.isCollapsed || !selection.rangeCount || !body.contains(selection.anchorNode) ||
      body.classList.contains("ProseMirror-hideselection")) return hide();

    const range = selection.getRangeAt(0);
    const node = range.startContainer;
    const element = node instanceof Element ? node : node.parentElement;
    if (!element?.closest(".bn-inline-content, td p, th p")) return hide();

    // A collapsed range on an empty paragraph or after a soft break has no
    // rectangle in WebKit. Use the editor's position for that line instead.
    const rects = range.getClientRects();
    // At a wrap some engines expose both the end and the start of a line.
    // Only the native caret knows which side the user clicked.
    if (rects.length > 1) return hide();
    const view = editor.prosemirrorView;
    const rect = rects[0] ?? view.coordsAtPos(view.state.selection.head);
    if (rect.bottom <= rect.top) return hide();
    const table = element.closest(".tableWrapper");
    if (table) {
      const clip = table.getBoundingClientRect();
      if (rect.left < clip.left || rect.left > clip.right) return hide();
    }

    caret.style.fontSize = getComputedStyle(element).fontSize;
    caret.style.left = rect.left + window.scrollX + "px";
    caret.style.top = (rect.top + rect.bottom) / 2 + window.scrollY + "px";
    caret.hidden = false;
    for (const animation of caret.getAnimations()) animation.currentTime = 0;
  }

  function schedule() {
    if (!frame) frame = requestAnimationFrame(draw);
  }

  const resize = new ResizeObserver(schedule);
  resize.observe(body);
  const stopChanges = editor.onChange(schedule);
  document.addEventListener("selectionchange", schedule, { signal });
  body.addEventListener("input", schedule, { signal });
  body.addEventListener("load", schedule, { capture: true, signal });
  body.addEventListener("scroll", schedule, { capture: true, signal });
  body.addEventListener("focus", schedule, { signal });
  body.addEventListener("blur", hide, { signal });
  window.addEventListener("focus", schedule, { signal });
  window.addEventListener("blur", hide, { signal });
  schedule();
  return () => {
    events.abort();
    cancelAnimationFrame(frame);
    stopChanges();
    resize.disconnect();
    caret.remove();
  };
}
