import { filterSuggestionItems } from "@blocknote/core";
import { SuggestionMenu } from "@blocknote/core/extensions";
import { zh } from "@blocknote/core/locales";
import {
  GenericPopover, getDefaultReactSlashMenuItems, useBlockNoteContext, useCloseSuggestionMenuNoItems,
  useExtension, useExtensionState, useSuggestionMenuKeyboardHandler,
} from "@blocknote/react";
import { flip, offset, shift } from "@floating-ui/react";
import { useEffect, useLayoutEffect, useMemo, useRef } from "react";
import { textBlockChoices } from "./block-tools";
import type { Editor } from "./schema";

type MenuProps = { editor: Editor; canUse: () => boolean };
const placement = [offset(8), flip({ padding: 8, crossAxis: false }), shift({ padding: 8 })];
const keys = [...textBlockChoices.map(({ key }) => key), "image", "table", "heading_4", "heading_5", "heading_6"] as const;
const groupStarts = new Set(["bullet_list", "image", "heading_4"]);
const aliases: Record<string, string[]> = {
  paragraph: ["文本", "文字"],
  check_list: ["待办", "任务", "todo"],
  quote: ["quote", "引用", "摘录"],
  image: ["照片", "本地图片"],
};

function insertItems(editor: Editor) {
  const byTitle = new Map(getDefaultReactSlashMenuItems(editor).map(item => [item.title, item]));
  return keys.flatMap(key => {
    const item = byTitle.get(zh.slash_menu[key].title);
    if (!item) return [];
    const { title, icon, onItemClick } = item;
    return [{ key, title, icon, onItemClick, aliases: [...(item.aliases ?? []), ...(aliases[key] ?? [])] }];
  });
}

function InsertOptions({ editor, canUse, query }: MenuProps & { query: string }) {
  const suggestions = useExtension(SuggestionMenu);
  const setEditorProps = useBlockNoteContext()!.setContentEditableProps!;
  const selectedButton = useRef<HTMLButtonElement>(null);
  const choices = useMemo(() => insertItems(editor), [editor]);
  const items = useMemo(() => filterSuggestionItems(choices, query), [choices, query]);
  useCloseSuggestionMenuNoItems(items, query, suggestions.closeMenu);

  const choose = (item: typeof items[number]) => {
    if (!canUse()) return;
    suggestions.closeMenu();
    suggestions.clearQuery();
    item.onItemClick();
  };
  const { selectedIndex, setSelectedIndex, handler } = useSuggestionMenuKeyboardHandler(items, choose);
  const selected = items[selectedIndex];
  useLayoutEffect(() => setSelectedIndex(0), [query, setSelectedIndex]);

  useLayoutEffect(() => {
    const body = editor.domElement!;
    const navigate = (event: KeyboardEvent) => {
      if (!canUse() || event.isComposing || event.keyCode === 229 || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
      if (items.length && (event.key === "ArrowLeft" || event.key === "ArrowRight")) {
        event.preventDefault();
        const step = event.key === "ArrowLeft" ? -1 : 1;
        setSelectedIndex(index => (index + step + items.length) % items.length);
      } else if (!handler(event)) return;
      event.stopPropagation();
    };
    body.addEventListener("keydown", navigate, true);
    return () => body.removeEventListener("keydown", navigate, true);
  }, [editor, canUse, items, handler, setSelectedIndex]);

  useLayoutEffect(() => {
    setEditorProps(props => ({ ...props, "aria-expanded": true, "aria-controls": "redraft-insert",
      "aria-activedescendant": selected && `redraft-insert-${selected.key}` }));
    const button = selectedButton.current;
    const list = button?.parentElement;
    if (button && list && list.scrollWidth > list.clientWidth) {
      if (button.offsetLeft < list.scrollLeft) list.scrollLeft = button.offsetLeft;
      else if (button.offsetLeft + button.offsetWidth > list.scrollLeft + list.clientWidth) {
        list.scrollLeft = button.offsetLeft + button.offsetWidth - list.clientWidth;
      }
    }
  }, [selected, setEditorProps]);
  useLayoutEffect(() => () => setEditorProps(props => ({ ...props, "aria-expanded": false,
    "aria-controls": undefined, "aria-activedescendant": undefined })), [setEditorProps]);

  return <div className="redraft-insert">
    <div id="redraft-insert" role="listbox" aria-label="插入内容" aria-orientation="horizontal">
      {items.map((item, index) => <button key={item.key} type="button" role="option" tabIndex={-1}
        id={`redraft-insert-${item.key}`} aria-label={item.title} aria-selected={item === selected}
        data-divider={(!query && groupStarts.has(item.key)) || undefined}
        ref={item === selected ? selectedButton : undefined}
        onMouseMove={() => setSelectedIndex(index)} onClick={() => choose(item)}>
        {item.icon}{items.length === 1 && item.title}
      </button>)}
    </div>
    {items.length > 1 && <span aria-hidden="true">{selected?.title}</span>}
    {!items.length && <span role="status">{zh.suggestion_menu.no_items_title}</span>}
  </div>;
}

export function InsertMenu({ editor, canUse }: MenuProps) {
  const suggestions = useExtension(SuggestionMenu);
  const state = useExtensionState(SuggestionMenu);
  useEffect(() => {
    suggestions.addSuggestionMenu({ triggerCharacter: "/", shouldOpen: state => {
      const { $from, empty } = state.selection;
      const { parent, parentOffset } = $from;
      return canUse() && empty && !parent.type.isInGroup("tableContent") &&
        (parentOffset === 0 || /\s/u.test(parent.textBetween(parentOffset - 1, parentOffset, "\n", "\uFFFC")));
    } });
    return () => suggestions.removeSuggestionMenu("/");
  }, [suggestions, canUse]);

  if (!state?.show || state.triggerCharacter !== "/") return null;
  return <GenericPopover
    reference={{ element: editor.domElement?.firstElementChild ?? undefined, getBoundingClientRect: () => state.referencePos }}
    useFloatingOptions={{ open: true, placement: "bottom-start", middleware: placement,
      onOpenChange: open => { if (!open) suggestions.closeMenu(); } }}
    focusManagerProps={{ disabled: true }}
    elementProps={{ style: { zIndex: 80 }, onMouseDownCapture: event => event.preventDefault() }}>
    <InsertOptions editor={editor} canUse={canUse} query={state.query.trim()} />
  </GenericPopover>;
}
