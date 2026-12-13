import { zh } from "@blocknote/core/locales";
import { BlockNoteView } from "@blocknote/mantine";
import {
  DeleteLinkButton, EditLinkButton, FilePanelController, FormattingToolbar,
  FormattingToolbarController, LinkToolbar, LinkToolbarController,
  UploadTab, getFormattingToolbarItems, useComponentsContext,
  type FilePanelProps, type LinkToolbarProps,
} from "@blocknote/react";
import { flip, offset, shift } from "@floating-ui/react";
import { useCallback, useEffect, useRef, useState } from "react";
import { BlockToolsController } from "./block-tools";
import { attachWritingCaret } from "./caret";
import { InsertMenu } from "./insert-menu";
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

// Keep selection controls out of the native title field until it has scrolled away.
const selectionPlacement = {
  useFloatingOptions: {
    middleware: [
      offset(8),
      flip(() => {
        const header = parseFloat(document.getElementById("writing")!.style.getPropertyValue("--header-height")) || 0;
        return { padding: { top: Math.max(0, header - window.scrollY) + 4, bottom: 4 }, crossAxis: false };
      }),
      shift({ padding: 4 }),
    ],
  },
};

function LocalToolbar() {
  return <FormattingToolbar>{getFormattingToolbarItems().filter(item => item.key !== "fileDownloadButton")}</FormattingToolbar>;
}

function EditableLink(props: LinkToolbarProps) {
  return <LinkToolbar {...props}>
    <EditLinkButton {...props} />
    <DeleteLinkButton range={props.range} setToolbarOpen={props.setToolbarOpen} />
  </LinkToolbar>;
}

export function WritingView({ editor, editable, canUseBlockTools }: {
  editor: Editor;
  editable: boolean;
  canUseBlockTools: () => boolean;
}) {
  const canUse = useCallback(() => canUseBlockTools() && !editor.prosemirrorView.composing, [editor, canUseBlockTools]);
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
      <InsertMenu editor={editor} canUse={canUse} />
      <FormattingToolbarController formattingToolbar={LocalToolbar} floatingUIOptions={selectionPlacement} />
      <LinkToolbarController linkToolbar={EditableLink} floatingUIOptions={selectionPlacement} />
      <FilePanelController filePanel={LocalImagePanel} />
    </>}
  </BlockNoteView>;
}
