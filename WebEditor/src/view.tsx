import { filterSuggestionItems } from "@blocknote/core";
import { zh } from "@blocknote/core/locales";
import { BlockNoteView } from "@blocknote/mantine";
import {
  DeleteLinkButton, EditLinkButton, FilePanelController, FormattingToolbar,
  FormattingToolbarController, LinkToolbar, LinkToolbarController, SuggestionMenuController,
  UploadTab, getDefaultReactSlashMenuItems, getFormattingToolbarItems, useComponentsContext,
  type DefaultReactSuggestionItem, type FilePanelProps, type LinkToolbarProps,
} from "@blocknote/react";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { BlockToolsController, textBlockChoices } from "./block-tools";
import { attachWritingCaret } from "./caret";
import type { Editor } from "./schema";
import "@blocknote/mantine/style.css";
import "./paper.css";

// Keep the stock localized upload control; the network-embed tab is intentionally absent.
function LocalImagePanel({ blockId }: FilePanelProps) {
  const components = useComponentsContext()!;
  const [loading, setLoading] = useState(false);
  const name = zh.file_panel.upload.title;
  return <components.FilePanel.Root className="bn-panel" loading={loading} openTab={name}
    defaultOpenTab={name} setOpenTab={() => {}} tabs={[{ name, tabPanel: <UploadTab blockId={blockId} setLoading={setLoading} /> }]} />;
}

function LocalToolbar() {
  return <FormattingToolbar>{getFormattingToolbarItems().filter(item => item.key !== "fileDownloadButton")}</FormattingToolbar>;
}

function EditableLink(props: LinkToolbarProps) {
  return <LinkToolbar {...props}>
    <EditLinkButton {...props} />
    <DeleteLinkButton range={props.range} setToolbarOpen={props.setToolbarOpen} />
  </LinkToolbar>;
}

const slashGroups: { name: string; keys: readonly (keyof typeof zh.slash_menu)[] }[] = [
  { name: "常用块", keys: textBlockChoices.map(({ key }) => key) },
  { name: "图片与表格", keys: ["image", "table"] },
  { name: "更多标题", keys: ["heading_4", "heading_5", "heading_6"] },
];

const slashAliases: Record<string, string[]> = {
  paragraph: ["文本", "文字"],
  check_list: ["待办", "任务", "todo"],
  quote: ["quote", "引用", "摘录"],
  image: ["照片", "本地图片"],
};

export function WritingView({ editor, editable, canUseBlockTools }: {
  editor: Editor;
  editable: boolean;
  canUseBlockTools: () => boolean;
}) {
  const canUse = useCallback(() => canUseBlockTools() && !editor.prosemirrorView.composing, [editor, canUseBlockTools]);
  const items = useMemo(() => {
    const byTitle = new Map(getDefaultReactSlashMenuItems(editor).map(item => [item.title, item]));
    return slashGroups.flatMap(({ name, keys }) => keys.flatMap(key => {
      const item = byTitle.get(zh.slash_menu[key].title);
      return item ? [{ ...item, group: name, aliases: [...(item.aliases ?? []), ...(slashAliases[key] ?? [])] }] : [];
    }));
  }, [editor]);
  const getItems = useCallback(async (query: string) => filterSuggestionItems(items, query.trim()), [items]);
  const selectItem = useCallback((item: DefaultReactSuggestionItem) => {
    if (canUse()) item.onItemClick();
  }, [canUse]);
  // The React wrapper remounts ProseMirror when this prop changes. The bridge
  // sets editor.isEditable in place; re-render just the controls on a mode switch.
  const mountedEditable = useRef(editable);
  useEffect(() => {
    if (editable) return attachWritingCaret(editor);
  }, [editor, editable]);
  return <BlockNoteView editor={editor} editable={mountedEditable.current} className="redraft-paper"
    comments={false} emojiPicker={false} sideMenu={false} tableHandles={editable}
    filePanel={false} linkToolbar={false} slashMenu={false} formattingToolbar={false}>
    {editable && <>
      <BlockToolsController editor={editor} canUse={canUse} />
      <SuggestionMenuController triggerCharacter="/" getItems={getItems} onItemClick={selectItem}
        shouldOpen={state => {
          const { $from, empty } = state.selection;
          const { parent, parentOffset } = $from;
          return canUse() && empty && !parent.type.isInGroup("tableContent") &&
            (parentOffset === 0 || /\s/u.test(parent.textBetween(parentOffset - 1, parentOffset, "\n", "\uFFFC")));
        }} />
      <FormattingToolbarController formattingToolbar={LocalToolbar} />
      <LinkToolbarController linkToolbar={EditableLink} />
      <FilePanelController filePanel={LocalImagePanel} />
    </>}
  </BlockNoteView>;
}
