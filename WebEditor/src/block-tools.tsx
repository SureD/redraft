import { SideMenuExtension, SuggestionMenu } from "@blocknote/core/extensions";
import { zh } from "@blocknote/core/locales";
import { BlockColorsItem, SideMenuController, TableColumnHeaderItem, TableRowHeaderItem,
  useComponentsContext, useExtension, useExtensionState, usePortalElement,
} from "@blocknote/react";
import { closeHistory } from "prosemirror-history";
import { createContext, useCallback, useContext, useEffect, useRef, useState } from "react";
import type { Blocks, Editor } from "./schema";

type Block = Editor["document"][number];
type DraftBlock = Blocks[number];
type ToolsProps = { editor: Editor; canUse: () => boolean };
const KeyboardRequest = createContext<string | null>(null);

export const textBlockChoices = [
  { key: "paragraph", update: { type: "paragraph" } },
  { key: "heading", update: { type: "heading", props: { level: 1 } } },
  { key: "heading_2", update: { type: "heading", props: { level: 2 } } },
  { key: "heading_3", update: { type: "heading", props: { level: 3 } } },
  { key: "bullet_list", update: { type: "bulletListItem" } },
  { key: "numbered_list", update: { type: "numberedListItem" } },
  { key: "check_list", update: { type: "checkListItem" } },
  { key: "quote", update: { type: "quote" } },
] as const satisfies readonly { key: keyof typeof zh.slash_menu; update: DraftBlock }[];

function duplicate({ id: _id, children, ...block }: Block): DraftBlock {
  return { ...block, children: children.map(duplicate) };
}

function runBlockEdit(editor: Editor, edit: () => void) {
  editor.transact(tr => {
    closeHistory(tr);
    edit();
    tr.scrollIntoView();
  });
  editor.transact(closeHistory);
  editor.focus();
}

function BlockActions({ editor, canUse, block }: ToolsProps & { block: Block }) {
  const { Generic: { Menu } } = useComponentsContext()!;
  const portal = usePortalElement();
  const before = editor.getPrevBlock(block);
  const after = editor.getNextBlock(block);

  const edit = (change: (current: Block) => void) => {
    const current = editor.getBlock(block.id);
    if (current && canUse()) runBlockEdit(editor, () => change(current));
  };
  const move = (current: Block, direction: "before" | "after") => {
    const adjacent = direction === "before" ? editor.getPrevBlock(current) : editor.getNextBlock(current);
    if (!adjacent) return;
    editor.removeBlocks([current]);
    editor.insertBlocks([current], adjacent, direction);
    editor.setTextCursorPosition(current, "end");
  };

  return <Menu.Dropdown className="bn-menu-dropdown bn-drag-handle-menu redraft-block-menu">
    {Array.isArray(block.content) && <Menu.Root sub position="right-start" portalElement={portal}>
      <Menu.Trigger sub><Menu.Item subTrigger className="bn-menu-item">转换块类型</Menu.Item></Menu.Trigger>
      <Menu.Dropdown sub className="bn-menu-dropdown redraft-block-menu">
        {textBlockChoices.map(({ key, update }) => {
          const currentType = block.type === update.type &&
            (update.type !== "heading" || (block.type === "heading" && block.props.level === update.props.level));
          return <Menu.Item key={key} className="bn-menu-item" checked={currentType} disabled={currentType}
            onClick={() => edit(current => {
              editor.updateBlock(current, update);
              editor.setTextCursorPosition(current, "end");
            })}>{zh.slash_menu[key].title}</Menu.Item>;
        })}
      </Menu.Dropdown>
    </Menu.Root>}
    <Menu.Item className="bn-menu-item" onClick={() => edit(current => {
      const copy = editor.insertBlocks([duplicate(current)], current, "after")[0];
      editor.setTextCursorPosition(copy, "end");
    })}>复制块</Menu.Item>
    <Menu.Item className="bn-menu-item" disabled={!before}
      onClick={() => edit(current => move(current, "before"))}>上移块</Menu.Item>
    <Menu.Item className="bn-menu-item" disabled={!after}
      onClick={() => edit(current => move(current, "after"))}>下移块</Menu.Item>
    <BlockColorsItem>{zh.drag_handle.colors_menuitem}</BlockColorsItem>
    <TableRowHeaderItem>{zh.drag_handle.header_row_menuitem}</TableRowHeaderItem>
    <TableColumnHeaderItem>{zh.drag_handle.header_column_menuitem}</TableColumnHeaderItem>
    <Menu.Divider />
    <Menu.Item className="bn-menu-item redraft-block-delete" onClick={() => edit(current => {
      const selected = editor.getSelection()?.blocks;
      editor.removeBlocks(selected?.some(item => item.id === current.id) ? selected : [current]);
    })}>删除块</Menu.Item>
  </Menu.Dropdown>;
}

function BlockTools({ editor, canUse, onKeyboardOpen }: ToolsProps & { onKeyboardOpen: () => void }) {
  const { Generic: { Menu } } = useComponentsContext()!;
  const portal = usePortalElement();
  const sideMenu = useExtension(SideMenuExtension);
  const suggestions = useExtension(SuggestionMenu);
  const blockId = useExtensionState(SideMenuExtension, { selector: state => state?.block.id });
  const handle = useRef<HTMLButtonElement>(null);
  const keyboardRequest = useContext(KeyboardRequest);
  const [menuOpen, setMenuOpen] = useState(false);
  const block = blockId ? editor.getBlock(blockId) : undefined;

  useEffect(() => {
    if (keyboardRequest === null || keyboardRequest !== blockId || !handle.current || menuOpen) return;
    handle.current.focus({ preventScroll: true });
    handle.current.click();
    onKeyboardOpen();
  }, [keyboardRequest, blockId, menuOpen, onKeyboardOpen]);

  if (!block) return null;

  const add = () => {
    const current = editor.getBlock(block.id);
    if (!current || !canUse()) return;
    const reuse = Array.isArray(current.content) && current.content.length === 0 && current.children.length === 0;
    if (reuse) editor.setTextCursorPosition(current);
    else {
      editor.transact(tr => {
        closeHistory(tr);
        const inserted = editor.insertBlocks([{ type: "paragraph" }], current, "after")[0];
        editor.setTextCursorPosition(inserted);
      });
    }
    sideMenu.hideMenuIfNotFrozen();
    suggestions.openSuggestionMenu("/");
  };

  return <div className="bn-side-menu redraft-block-tools" data-block-type={block.type}
    data-heading-level={block.type === "heading" ? block.props.level : undefined}
    data-first-in-group={block.type === "heading" && !editor.getPrevBlock(block) || undefined}
    data-file-empty={block.type === "image" && !block.props.url || undefined}
    onKeyDownCapture={event => {
      if (event.key !== "Escape" || !menuOpen || !canUse()) return;
      event.preventDefault();
      event.stopPropagation();
      handle.current?.click();
      editor.focus();
    }}>
    <button type="button" className="bn-button redraft-block-add" aria-label="添加块" title="添加块"
      onMouseDown={event => event.preventDefault()} onClick={add}>
      <svg width="16" height="16" viewBox="0 0 16 16" fill="none" aria-hidden="true">
        <path d="M4 8h8M8 4v8" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" />
      </svg>
    </button>
    <Menu.Root portalElement={portal} position="right-start" onOpenChange={open => {
      setMenuOpen(open);
      if (open) sideMenu.freezeMenu();
      else sideMenu.unfreezeMenu();
    }}>
      <Menu.Trigger>
        <button ref={handle} type="button" className="bn-button redraft-block-handle" aria-label="块操作"
          title="块操作，拖动可移动" draggable onClickCapture={event => {
            if (canUse()) return;
            event.preventDefault();
            event.stopPropagation();
          }} onDragStart={event => {
            if (canUse()) sideMenu.blockDragStart(event, block);
            else event.preventDefault();
          }} onDragEnd={sideMenu.blockDragEnd}>
          <svg width="18" height="18" viewBox="0 0 18 18" fill="currentColor" aria-hidden="true">
            {[5, 9, 13].map(y => <g key={y}><circle cx="7" cy={y} r="1.2" /><circle cx="11" cy={y} r="1.2" /></g>)}
          </svg>
        </button>
      </Menu.Trigger>
      {menuOpen && <BlockActions editor={editor} canUse={canUse} block={block} />}
    </Menu.Root>
  </div>;
}

const placement = {
  useFloatingOptions: { middleware: [] },
  // Keep commands above link and formatting popovers anchored to the same block.
  elementProps: { style: { zIndex: 60 } },
};

export function BlockToolsController({ editor, canUse }: ToolsProps) {
  const sideMenu = useExtension(SideMenuExtension);
  const suggestions = useExtension(SuggestionMenu);
  const [keyboardRequest, setKeyboardRequest] = useState<string | null>(null);
  const clearRequest = useCallback(() => setKeyboardRequest(null), []);
  const Tools = useCallback(() => <BlockTools editor={editor} canUse={canUse} onKeyboardOpen={clearRequest} />,
    [editor, canUse, clearRequest]);

  useEffect(() => {
    const body = editor.domElement;
    if (!body) return;
    const showForCursor = (event: KeyboardEvent) => {
      const contextKey = event.key === "ContextMenu" || (event.key === "F10" && event.shiftKey);
      if (!contextKey || event.altKey || event.ctrlKey || event.metaKey || event.isComposing ||
        event.keyCode === 229 || !canUse() || suggestions.shown()) return;
      const { block } = editor.getTextCursorPosition();
      const element = body.querySelector(`.bn-block[data-id="${CSS.escape(block.id)}"] > .bn-block-content`);
      if (!element) return;
      event.preventDefault();
      event.stopPropagation();
      sideMenu.store.setState({ show: true, block, referencePos: element.getBoundingClientRect() });
      setKeyboardRequest(block.id);
    };
    body.addEventListener("keydown", showForCursor, true);
    return () => {
      body.removeEventListener("keydown", showForCursor, true);
      if (body.isConnected && sideMenu.menuFrozen) sideMenu.unfreezeMenu();
      sideMenu.hideMenuIfNotFrozen();
    };
  }, [editor, canUse, sideMenu, suggestions]);

  return <KeyboardRequest.Provider value={keyboardRequest}>
    <SideMenuController sideMenu={Tools} floatingUIOptions={placement} />
  </KeyboardRequest.Provider>;
}
