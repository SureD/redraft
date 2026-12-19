import { after, before, test } from "node:test";
import assert from "node:assert/strict";
import { chromium } from "playwright-core";

const index = new URL("../dist/index.html", import.meta.url).href;
const a = "12008509-27a0-46bf-b4ea-650508c9dbc4";
const b = "7639f7aa-c05b-4505-ba94-47c57c0076ae";
const c = "1a994d60-7b00-4866-acd2-ee767241482f";
const asset = "redraft-image://asset/fcbcf62c-10e3-44fc-b420-1f2185b21f00";
const png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j4XoAAAAASUVORK5CYII=";
const mod = process.platform === "darwin" ? "Meta" : "Control";
const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
const paragraph = (id, content = "") => ({ id, type: "paragraph", content });
let browser;

before(async () => {
  // No browser download or test server: exercise exactly the distributed file URL.
  browser = await chromium.launch(process.env.REDRAFT_CHROME
    ? { executablePath: process.env.REDRAFT_CHROME }
    : { channel: "chrome" });
});
after(async () => { await browser?.close(); });

async function pageFor(t) {
  const page = await browser.newPage();
  const errors = [], network = [], popups = [];
  page.on("pageerror", e => errors.push(e.message));
  page.on("request", req => { if (/^(https?|wss?):/.test(req.url())) network.push(req.url()); });
  page.on("popup", p => { popups.push(p.url()); return p.close(); });
  page.setDefaultTimeout(5_000);
  t.after(async () => {
    await page.close();
    assert.deepEqual({ errors, network, popups }, { errors: [], network: [], popups: [] });
  });
  await page.addInitScript(({ asset }) => {
    window.messages = []; window.uploads = [];
    window.webkit = { messageHandlers: {
      redraft: { postMessage(m) { window.messages.push(structuredClone(m)); } },
      redraftImage: { async postMessage(image) {
        window.uploads.push(image);
        if (window.delayImage) await new Promise(resolve => { window.finishUpload = resolve; });
        return asset;
      } },
    } };
  }, { asset });
  await page.goto(index);
  assert.deepEqual(await page.evaluate(() => window.messages), [{ kind: "ready" }]);
  return page;
}
function open(page, blocks, options = {}) {
  return page.evaluate(args => window.redraft.open(args), { token: "draft", editable: true, focus: true, blocks, ...options });
}
function changes(page) { return page.evaluate(() => window.messages.filter(m => m.kind === "change")); }
function markdown(page, paths) { return page.evaluate(paths => window.redraft.markdown(paths), paths); }
function paste(page, values) {
  return page.evaluate(flavors => {
    const d = new DataTransfer();
    for (const [type, value] of Object.entries(flavors)) d.setData(type, value);
    document.querySelector(".bn-editor").dispatchEvent(new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData: d }));
  }, values);
}
function pasteFile(page, { mime = "image/png", b64 = png, size } = {}) {
  return page.evaluate(({ mime, b64, size }) => {
    const bytes = size ? new Uint8Array(size) : Uint8Array.from(atob(b64), c => c.charCodeAt(0));
    const d = new DataTransfer(); d.items.add(new File([bytes], "春日.png", { type: mime }));
    document.querySelector(".bn-editor").dispatchEvent(new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData: d }));
  }, { mime, b64, size });
}
function select(page, id, from, to) {
  return page.evaluate(({ id, from, to }) => {
    const p = document.querySelector(`.bn-block[data-id="${id}"] .bn-inline-content`).firstChild;
    window.getSelection().setBaseAndExtent(p, from, p, to);
  }, { id, from, to });
}

test("the caret is centered at the insertion point and extends 1px above and below the font size", async t => {
  const p = await pageFor(t);
  await p.emulateMedia({ reducedMotion: "reduce" });
  await open(p, [paragraph(a), { id: b, type: "heading", props: { level: 1 }, content: "我的标题" },
    { id: c, type: "heading", props: { level: 3 }, content: "Redraft 试写" }]);
  const caret = p.locator(".redraft-caret");
  async function checkLine() {
    await p.waitForFunction(() => {
      const selection = getSelection();
      const range = selection.getRangeAt(0);
      const el = range.startContainer;
      const line = (el.nodeType === Node.TEXT_NODE ? el.parentElement : el).closest(".bn-inline-content");
      const point = range.getClientRects()[0] ??
        line.querySelector(".ProseMirror-trailingBreak")?.getBoundingClientRect();
      const bar = document.querySelector(".redraft-caret")?.getBoundingClientRect();
      const size = parseFloat(getComputedStyle(line).fontSize);
      return point && bar && bar.height === size + 2 &&
        Math.abs(bar.left + bar.width / 2 - point.left) < 0.1 &&
        Math.abs((bar.top + bar.bottom - point.top - point.bottom) / 2) < 0.1 &&
        getComputedStyle(line).caretColor === "rgba(0, 0, 0, 0)";
    });
  }
  await checkLine();
  await p.keyboard.insertText("这一行是中文正文。".repeat(8));
  await checkLine();
  const before = await caret.boundingBox();
  await p.setViewportSize({ width: 459, height: 480 });
  await checkLine();
  assert.ok((await caret.boundingBox()).y > before.y);
  await p.keyboard.press("Enter");
  await checkLine();
  await p.keyboard.insertText("继续写");
  await p.keyboard.press("Shift+Enter");
  await checkLine();
  await select(p, c, 3, 3);
  await checkLine();
  await select(p, b, 2, 2);
  await checkLine();
  assert.ok((await caret.boundingBox()).height > before.height);
  await select(p, b, 0, 2);
  await caret.waitFor({ state: "hidden" });
  await select(p, b, 1, 1);
  await checkLine();
  await p.locator(".bn-editor").blur();
  await caret.waitFor({ state: "hidden" });
  await p.evaluate(() => window.redraft.configure({ editable: false }));
  assert.equal(await caret.count(), 0);
});

test("hydration is silent; UTF-16 selection, review highlights and editability preserve the live editor", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a, "甲🍃乙"), paragraph(b, "旁注")], { focus: false });
  assert.equal(await p.locator(".bn-editor").count(), 1);
  assert.equal(await p.evaluate(() => document.activeElement === document.body), true);
  await p.evaluate(() => { window.instance = document.querySelector(".bn-editor"); window.redraft.focus(); });
  await select(p, a, 1, 3);
  await p.waitForFunction(() => window.messages.some(m => m.kind === "selection" && m.location === 1 && m.length === 2));
  const after = await p.evaluate(b => {
    window.redraft.configure({ editable: true, highlight: b });
    window.redraft.configure({ editable: true, highlight: b });
    return [window.getSelection().toString(), document.activeElement === window.instance];
  }, b);
  assert.deepEqual(after, ["🍃", true]);
  assert.deepEqual(await changes(p), []);
  await p.keyboard.insertText("春");
  await p.waitForFunction(() => window.messages.some(m => m.kind === "change"));
  assert.equal((await changes(p)).at(-1).blocks[0].content[0].text, "甲春乙");
  await p.evaluate(() => window.redraft.configure({ editable: false, highlight: null }));
  assert.equal(await p.locator(".bn-editor").getAttribute("contenteditable"), "false");
  await p.locator(`.bn-block[data-id="${b}"] p`).click();
  assert.equal(await p.evaluate(() => window.messages.at(-1).id), b);
  await p.evaluate(() => { window.redraft.configure({ editable: true }); window.redraft.focus(); });
  assert.equal(await p.evaluate(() => window.instance === document.querySelector(".bn-editor")), true);
  await p.keyboard.press(`${mod}+z`);
  assert.equal((await changes(p)).at(-1).blocks[0].content[0].text, "甲🍃乙");
});

test("a proofreading replacement keeps marks and is isolated from typing on both sides of undo", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a, [
    { type: "text", text: "甲🪴", styles: { italic: true } },
    { type: "text", text: "非常非常慢", styles: { bold: true } },
  ]), paragraph(b, "第二段")]);
  await p.evaluate(() => {
    window.instance = document.querySelector(".bn-editor");
    const text = window.instance.querySelector("strong").firstChild;
    window.getSelection().collapse(text, text.length);
  });
  await p.keyboard.insertText("。");
  await p.waitForFunction(() => window.messages.some(m => m.kind === "change"));
  const typed = (await changes(p)).at(-1);
  const edit = { token: "draft", version: typed.version, requestID: "proof-1", blockID: a,
    paragraph: "甲🪴非常非常慢。", original: "非常非常慢", replacement: "很慢" };
  assert.equal(await p.evaluate(edit => window.redraft.applyProofreading(edit), { ...edit, version: 0 }), false);
  assert.equal(await p.evaluate(edit => window.redraft.applyProofreading(edit), { ...edit, paragraph: "旧段落" }), false);
  assert.equal(await p.evaluate(edit => window.redraft.applyProofreading(edit), { ...edit, original: "非常" }), false);
  assert.equal(await p.evaluate(edit => window.redraft.applyProofreading(edit), { ...edit, token: "old" }), false);
  assert.deepEqual(await changes(p), [typed]);
  assert.equal(await p.evaluate(edit => window.redraft.applyProofreading(edit), edit), true);
  const applied = (await changes(p)).at(-1);
  assert.equal(applied.proofreadingID, "proof-1");
  assert.equal(applied.version, typed.version + 1);
  assert.deepEqual(applied.blocks[0].content, [
    { type: "text", text: "甲🪴", styles: { italic: true } },
    { type: "text", text: "很慢。", styles: { bold: true } },
  ]);
  assert.deepEqual(applied.blocks[1], typed.blocks[1]);
  assert.equal(await p.evaluate(() => document.activeElement === window.instance), true);
  await p.keyboard.insertText("！");
  assert.equal((await changes(p)).at(-1).proofreadingID, undefined);
  await p.keyboard.press(`${mod}+z`);
  assert.deepEqual((await changes(p)).at(-1).blocks, applied.blocks);
  await p.keyboard.press(`${mod}+z`);
  assert.deepEqual((await changes(p)).at(-1).blocks, typed.blocks);
  await p.keyboard.press(`${mod}+z`);
  assert.equal((await changes(p)).at(-1).blocks[0].content.at(-1).text, "非常非常慢");
});

test("proofreading refuses an active IME candidate and cannot cross a soft break", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a, "非常慢")]);
  const edit = { token: "draft", version: 0, requestID: "proof-2", blockID: a,
    paragraph: "非常慢", original: "非常", replacement: "很" };
  const cdp = await p.context().newCDPSession(p);
  await cdp.send("Input.imeSetComposition", { text: "ni", selectionStart: 2, selectionEnd: 2 });
  await p.waitForFunction(() => window.messages.some(m => m.kind === "composition" && m.active));
  assert.equal(await p.evaluate(edit => window.redraft.applyProofreading(edit), edit), false);
  assert.deepEqual(await changes(p), []);
  await cdp.send("Input.insertText", { text: "你" });
  await p.waitForFunction(() => window.messages.some(m => m.kind === "composition" && !m.active));
  await open(p, [paragraph(a, "可修\n下一行")], { token: "soft-break" });
  assert.equal(await p.locator('.bn-editor br').first().count(), 1);
  const softBreak = { ...edit, token: "soft-break", paragraph: "可修\n下一行", original: "修\n下" };
  assert.equal(await p.evaluate(edit => window.redraft.applyProofreading(edit), softBreak), false);
  assert.equal(await p.evaluate(edit => window.redraft.applyProofreading(edit), { ...softBreak, original: "可修" }), true);
  const applied = (await changes(p)).at(-1);
  assert.equal(applied.blocks[0].content[0].text, "很\n下一行");
});

test("a checkpoint follows the confirmed composition on the same bridge", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a)]);
  const cdp = await p.context().newCDPSession(p);
  await cdp.send("Input.imeSetComposition", { text: "ni", selectionStart: 2, selectionEnd: 2 });
  await p.waitForFunction(() => window.messages.some(m => m.kind === "composition" && m.active));
  assert.equal(await p.evaluate(() => window.redraft.checkpoint("old-page", "stale")), false);
  assert.equal(await p.evaluate(() => window.redraft.checkpoint("draft", "candidate")), true);
  assert.deepEqual(await changes(p), []);
  assert.deepEqual(await p.evaluate(() => window.messages.find(m => m.id === "candidate")), {
    kind: "checkpoint", id: "candidate", token: "draft", version: 0, status: "composing",
  });
  await cdp.send("Input.insertText", { text: "你" });
  assert.equal(await p.evaluate(() => window.redraft.checkpoint("draft", "confirmed")), true);
  const bridge = await p.evaluate(() => window.messages);
  const lastChange = bridge.findLast(m => m.kind === "change");
  const checkpoint = bridge.find(m => m.id === "confirmed");
  assert.equal(lastChange.blocks[0].content[0].text, "你");
  assert.deepEqual(checkpoint, {
    kind: "checkpoint", id: "confirmed", token: "draft", version: lastChange.version, status: "ready",
  });
  assert.ok(bridge.indexOf(lastChange) < bridge.indexOf(checkpoint));
});

test("rich paste preserves nested formatting and links, ignores remote images and uses one undo history", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a)]);
  await paste(p, { "text/plain": "other flavor", "text/html": '<ul><li><b>春</b><ul><li><a href="https://example.invalid/letter">嵌套链接</a></li></ul></li></ul><p>结尾</p><img src="https://example.invalid/private.png">' });
  await p.locator(".bn-editor a").waitFor();
  const [{ blocks }] = (await changes(p)).slice(-1);
  assert.equal(blocks[0].type, "bulletListItem");
  assert.equal(blocks[0].content[0].styles.bold, true);
  assert.equal(blocks[0].children[0].content[0].href, "https://example.invalid/letter");
  assert.ok(!JSON.stringify(blocks).includes("private.png"));
  await p.locator(".bn-editor a").click({ modifiers: [mod] });
  assert.equal(p.url(), index);
  await p.keyboard.press(`${mod}+z`);
  assert.ok(!(await markdown(p)).includes("嵌套链接"));
  await p.keyboard.press(`${mod}+Shift+z`);
  assert.ok((await markdown(p)).includes("嵌套链接"));
  await open(p, [paragraph(b, "新文稿")], { token: "second" });
  await p.keyboard.press(`${mod}+z`);
  assert.equal((await markdown(p)).trim(), "新文稿");
  assert.ok(!(await changes(p)).some(m => m.token === "second"));
});

test("the slash bar fits one row and keeps the caption, pointer and keyboard selection in sync", async t => {
  const p = await pageFor(t);
  await p.setViewportSize({ width: 396, height: 360 });
  await open(p, [paragraph(a)]);
  await p.keyboard.type("/");
  const menu = p.getByRole("listbox", { name: "插入内容" });
  const options = menu.getByRole("option");
  await options.first().waitFor();
  assert.equal(await menu.getAttribute("aria-orientation"), "horizontal");
  assert.deepEqual(await options.evaluateAll(rows => rows.map(row => row.getAttribute("aria-label"))), [
    "段落", "一级标题", "二级标题", "三级标题", "无序列表", "有序列表", "检查清单", "引用",
    "图片", "表格", "四级标题", "五级标题", "六级标题",
  ]);
  assert.ok(await menu.evaluate(list => list.scrollWidth <= list.clientWidth &&
    [...list.children].every(item => item.offsetTop === 0 && item.querySelector("svg"))));
  const bar = p.locator(".redraft-insert");
  assert.ok((await bar.boundingBox()).height <= 44);
  const checkSelection = async name => {
    const selected = menu.getByRole("option", { name, selected: true });
    await selected.waitFor();
    assert.equal(await bar.innerText(), name);
    assert.equal(await p.locator(".bn-editor").getAttribute("aria-activedescendant"), await selected.getAttribute("id"));
  };
  await checkSelection("段落");
  await p.keyboard.press("ArrowLeft");
  await checkSelection("六级标题");
  await p.keyboard.press("ArrowRight");
  await checkSelection("段落");
  await menu.getByRole("option", { name: "检查清单" }).hover();
  await checkSelection("检查清单");
  await p.keyboard.press("ArrowDown");
  await checkSelection("引用");

  await p.keyboard.type("h2");
  await checkSelection("二级标题");
  assert.equal(await options.count(), 1);
  assert.ok((await bar.boundingBox()).width < 150);
  await p.keyboard.press("Enter");
  await p.locator(".bn-editor h2").waitFor();
  assert.equal(await p.locator(".bn-editor h2").textContent(), "");
});

test("the Chinese slash menu inserts an editable real table; image panel only offers local raster upload", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a)]);
  assert.equal(await p.locator('.bn-editor .bn-block-content').evaluate(block =>
    getComputedStyle(block, '::after').content), '"开始写作，或输入 / 插入内容"');
  await p.keyboard.type("/");
  const menu = p.getByRole("listbox");
  await menu.getByRole("option", { name: "表格" }).click();
  const cell = p.locator(".bn-editor td").first();
  await cell.click(); await p.keyboard.insertText("表内文字");
  const blocks = (await changes(p)).at(-1).blocks;
  assert.equal(blocks[0].type, "table");
  assert.equal(blocks[0].content.rows.length, 2);
  assert.equal(blocks[0].content.rows[0].cells.length, 3);
  assert.ok(JSON.stringify(blocks[0].content.rows[0]).includes("表内文字"));
  const range = await p.evaluate(() => window.messages.filter(m => m.kind === "selection").at(-1));
  assert.ok(!("location" in range));
  await p.locator(".bn-editor td").last().click();
  await p.keyboard.insertText("末格");
  await p.keyboard.press("ArrowDown"); await p.keyboard.insertText("表格下文");
  const afterTable = (await changes(p)).at(-1).blocks;
  assert.deepEqual(afterTable.map(block => block.type), ["table", "paragraph"]);
  assert.equal(afterTable[1].content[0].text, "表格下文");
  await open(p, [paragraph(b)], { token: "image" });
  await p.keyboard.type("/");
  await menu.getByRole("option", { name: "图片" }).click();
  const input = p.locator("input[type=file]");
  await input.waitFor({ state: "attached" });
  assert.equal(await input.getAttribute("accept"), "image/png,image/jpeg,image/gif,image/webp");
  assert.equal(await p.locator(".bn-panel input[type=text]").count(), 0);
  await input.setInputFiles({ name: "信纸.png", mimeType: "image/png", buffer: Buffer.from(png, "base64") });
  await p.locator(`.bn-editor img[src="${asset}"]`).waitFor({ state: "attached" });
  assert.equal((await changes(p)).at(-1).blocks[0].props.url, asset);
  await p.keyboard.insertText("继续写信");
  assert.equal((await changes(p)).at(-1).blocks.at(-1).content[0].text, "继续写信");
});

test("the full add button opens searchable block choices below text and reuses a blank paragraph", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a, "前文"), paragraph(b, "后文")]);
  const content = id => p.locator(`.bn-block[data-id="${id}"] > .bn-block-content`);
  await content(a).hover({ position: { x: 12, y: 12 } });
  await p.getByRole("button", { name: "添加块" }).click({ position: { x: 4, y: 4 } });
  const choices = p.getByRole("listbox");
  await choices.waitFor();
  await p.keyboard.type("todo");
  await choices.getByText("检查清单", { exact: true }).waitFor();
  await p.keyboard.press("Enter");
  await p.keyboard.insertText("新事项");
  const inserted = (await changes(p)).at(-1).blocks;
  assert.deepEqual(inserted.map(block => block.type), ["paragraph", "checkListItem", "paragraph"]);
  assert.equal(inserted[0].id, a);
  assert.equal(inserted[1].content[0].text, "新事项");
  assert.equal(inserted[2].id, b);

  await open(p, [paragraph(c)], { token: "blank" });
  await content(c).hover({ position: { x: 12, y: 12 } });
  await p.getByRole("button", { name: "添加块" }).click();
  await choices.getByRole("option", { name: "二级标题" }).click();
  const converted = (await changes(p)).at(-1).blocks;
  assert.deepEqual(converted.map(block => [block.id, block.type]), [[c, "heading"]]);
  assert.equal(converted[0].props.level, 2);
});

test("keyboard block actions preserve formatting and nested structure through conversion, duplicate, move and undo", async t => {
  const p = await pageFor(t);
  const formatted = [
    { type: "text", text: "信", styles: { bold: true } },
    { type: "link", href: "https://example.invalid/letter", content: [{ type: "text", text: "件", styles: { italic: true } }] },
  ];
  await open(p, [{ ...paragraph(a, formatted), children: [paragraph(c, "段内补充")] }, paragraph(b, "次段")]);
  const openActions = async () => {
    await p.keyboard.press("Shift+F10");
    await p.getByRole("menuitem", { name: "复制块" }).waitFor();
  };
  const latest = async () => (await changes(p)).at(-1).blocks;
  await openActions();
  await p.getByRole("menuitem", { name: "转换块类型" }).focus();
  await p.keyboard.press("ArrowRight");
  await p.getByRole("menuitem", { name: "二级标题" }).click();
  const converted = await latest();
  assert.deepEqual(converted.map(block => [block.id, block.type]), [[a, "heading"], [b, "paragraph"]]);
  assert.equal(converted[0].props.level, 2);
  assert.deepEqual(converted[0].content, formatted);
  assert.equal(converted[0].children[0].id, c);

  await openActions();
  await p.getByRole("menuitem", { name: "复制块" }).click();
  const duplicated = await latest();
  const copy = duplicated[1];
  assert.match(copy.id, uuid);
  assert.notEqual(copy.id, a);
  assert.notEqual(copy.children[0].id, c);
  assert.deepEqual(copy.content, formatted);
  assert.deepEqual(copy.children[0].content, converted[0].children[0].content);
  await openActions();
  await p.getByRole("menuitem", { name: "下移块" }).click();
  const moved = await latest();
  assert.deepEqual(moved.map(block => block.id), [a, b, copy.id]);
  assert.equal(moved[2].children[0].id, copy.children[0].id);
  await openActions();
  await p.getByRole("menuitem", { name: "删除块" }).click();
  assert.deepEqual(await latest(), converted);
  await p.keyboard.press(`${mod}+z`);
  assert.deepEqual(await latest(), moved);
  await p.keyboard.press(`${mod}+z`);
  assert.deepEqual(await latest(), duplicated);
  await p.keyboard.press(`${mod}+z`);
  assert.deepEqual(await latest(), converted);

  await openActions();
  await p.keyboard.press("Escape");
  assert.equal(await p.locator(".bn-editor").evaluate(body => document.activeElement === body), true);
  await openActions();
  await p.evaluate(() => window.redraft.configure({ editable: false }));
  assert.equal(await p.getByRole("menuitem", { name: "复制块" }).count(), 0);
  await p.evaluate(() => window.redraft.configure({ editable: true }));
  await p.locator(`.bn-block[data-id="${b}"] > .bn-block-content`).hover();
  await p.getByRole("button", { name: "块操作" }).click();
  assert.equal(await p.getByRole("menuitem", { name: "下移块" }).isDisabled(), true);
});

test("stock formatting toolbar works across a selection; a multiblock deletion undoes as one edit", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a, "春天的信"), paragraph(b, "地址")]);
  await select(p, a, 0, 2);
  const button = p.locator('.bn-formatting-toolbar [data-test="bold"]');
  await button.click();
  const formatted = (await changes(p)).at(-1).blocks;
  assert.deepEqual(formatted[0].content[0], { type: "text", text: "春天", styles: { bold: true } });
  await p.evaluate(() => {
    const [a, b] = document.querySelectorAll(".bn-editor p");
    const first = document.createTreeWalker(a, NodeFilter.SHOW_TEXT).nextNode();
    window.getSelection().setBaseAndExtent(first, 1, b.firstChild, 1);
  });
  await p.waitForFunction(() => { const s = window.messages.filter(m => m.kind === "selection").at(-1); return s && !("location" in s); });
  await p.keyboard.press("Backspace");
  assert.equal((await changes(p)).at(-1).blocks.length, 1);
  await p.keyboard.press(`${mod}+z`);
  assert.deepEqual((await changes(p)).at(-1).blocks, formatted);
});

test("native image replies are token-bound, raster size/type checked, Markdown relocates only the cloned image", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a)]);
  await pasteFile(p, { mime: "image/svg+xml", b64: "PHN2Zy8+" });
  await pasteFile(p, { size: 12 * 1024 * 1024 + 1 });
  await pasteFile(p, { mime: "image/png", b64: "PHN2Zy8+" });
  await p.waitForFunction(() => window.messages.filter(m => m.kind === "error").length === 3);
  assert.equal(await p.evaluate(() => window.uploads.length), 0);
  await p.evaluate(() => { window.delayImage = true; });
  await pasteFile(p);
  await p.waitForFunction(() => window.uploads.length === 1);
  assert.equal(await p.evaluate(() => window.redraft.checkpoint("draft", "uploading")), true);
  assert.equal(await p.evaluate(() => window.messages.find(m => m.id === "uploading").status), "importing");
  await open(p, [{ ...paragraph(b, [{ type: "text", text: `正文 ${asset}`, styles: {} },
    { type: "link", href: asset, content: [{ type: "text", text: "本文链接", styles: {} }] }]), children: [
    { id: c, type: "image", props: { url: asset, name: "春日" } },
  ] }], { token: "replacement" });
  await p.evaluate(() => window.finishUpload());
  const path = `assets/${c}.png`;
  const exported = await markdown(p, { [c]: path });
  assert.ok(exported.includes(path));
  assert.ok(exported.includes(`正文 ${asset}`));
  assert.ok(exported.includes(`[本文链接](${asset})`));
  assert.ok(!(await markdown(p)).includes(path));
  assert.equal(await p.locator(".bn-editor img").getAttribute("src"), asset);
  await assert.rejects(markdown(p, {}), /导出路径/);
  assert.deepEqual(await changes(p), []);
});

test("a pasted raster leaves a fresh typing line and image insertion undoes in one step", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a, "前文")]);
  await pasteFile(p);
  await p.waitForFunction(() => document.querySelector('.bn-editor img[src^="redraft-image:"]'));
  const withImage = (await changes(p)).at(-1).blocks;
  assert.deepEqual(withImage.map(b => b.type), ["paragraph", "image", "paragraph"]);
  await p.keyboard.press(`${mod}+z`);
  assert.deepEqual((await changes(p)).at(-1).blocks.map(b => b.type), ["paragraph"]);
  await p.keyboard.press(`${mod}+Shift+z`);
  await p.keyboard.insertText("后记");
  assert.equal((await changes(p)).at(-1).blocks.at(-1).content[0].text, "后记");
});

test("real IME preedit never escapes; the committed change precedes composition false", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a)]);
  const cdp = await p.context().newCDPSession(p);
  await cdp.send("Input.imeSetComposition", { text: "ni", selectionStart: 2, selectionEnd: 2 });
  await p.waitForFunction(() => window.messages.some(m => m.kind === "composition" && m.active));
  await cdp.send("Input.imeSetComposition", { text: "ni hao", selectionStart: 6, selectionEnd: 6 });
  assert.deepEqual(await changes(p), []);
  await cdp.send("Input.insertText", { text: "你好" });
  await p.waitForFunction(() => window.messages.some(m => m.kind === "composition" && !m.active));
  const updates = await p.evaluate(() => window.messages.filter(m => m.kind === "composition" || m.kind === "change"));
  assert.deepEqual(updates.map(m => [m.kind, m.active]), [["composition", true], ["change", undefined], ["composition", false]]);
  assert.equal(updates[1].blocks[0].content[0].text, "你好");
  await p.keyboard.press("Enter");
  assert.match((await changes(p)).at(-1).blocks.at(-1).id, uuid);
  await p.keyboard.press(`${mod}+a`); await p.keyboard.press("Backspace");
  assert.match((await changes(p)).at(-1).blocks[0].id, uuid);
});

test("confirming IME input with Enter does not split the paragraph, while subsequent Enter does", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a, "第一行")]);
  await p.evaluate(() => {
    const pm = document.querySelector(".ProseMirror");
    window.redraft.focus("end");
    pm.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true }));
    document.execCommand("insertText", false, "甲");
    pm.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true, data: "甲" }));
    const confirm229 = new KeyboardEvent("keydown", {
      key: "Enter", code: "Enter", keyCode: 229, bubbles: true, cancelable: true,
    });
    Object.defineProperty(confirm229, "keyCode", { value: 229 });
    pm.dispatchEvent(confirm229);
  });
  await p.waitForFunction(() => window.messages.some(m => m.kind === "composition" && !m.active));
  assert.deepEqual((await changes(p)).at(-1).blocks.map(block => block.content[0]?.text ?? ""), ["第一行甲"]);

  await p.evaluate(() => {
    const pm = document.querySelector(".ProseMirror");
    pm.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true }));
    document.execCommand("insertText", false, "乙");
    pm.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true, data: "乙" }));
    pm.dispatchEvent(new KeyboardEvent("keydown", {
      key: "Enter", code: "Enter", keyCode: 13, bubbles: true, cancelable: true,
    }));
  });
  await p.waitForFunction(() => window.messages.filter(m => m.kind === "composition" && !m.active).length === 2);
  assert.deepEqual((await changes(p)).at(-1).blocks.map(block => block.content[0]?.text ?? ""), ["第一行甲乙"]);

  await p.keyboard.press("Enter");
  await p.keyboard.insertText("第二行");
  assert.deepEqual((await changes(p)).at(-1).blocks.map(block => block.content[0]?.text ?? ""), ["第一行甲乙", "第二行"]);

  await p.evaluate(() => {
    const pm = document.querySelector(".ProseMirror");
    pm.dispatchEvent(new CompositionEvent("compositionstart", { bubbles: true }));
    document.execCommand("insertText", false, "丙");
    pm.dispatchEvent(new CompositionEvent("compositionend", { bubbles: true, data: "丙" }));
    const space229 = new KeyboardEvent("keydown", {
      key: " ", code: "Space", keyCode: 229, bubbles: true, cancelable: true,
    });
    Object.defineProperty(space229, "keyCode", { value: 229 });
    pm.dispatchEvent(space229);
    pm.dispatchEvent(new KeyboardEvent("keydown", {
      key: "Enter", code: "Enter", keyCode: 13, bubbles: true, cancelable: true,
    }));
    document.execCommand("insertText", false, "第三行");
  });
  await p.waitForFunction(() => window.messages.filter(m => m.kind === "composition" && !m.active).length === 3);
  assert.deepEqual((await changes(p)).at(-1).blocks.map(block => block.content[0]?.text ?? ""), ["第一行甲乙", "第二行丙", "第三行"]);
});

test("heading controls line up in the gutter and wide tables use the whole writing column", async t => {
  const p = await pageFor(t);
  await open(p, [
    { id: a, type: "heading", props: { level: 1 }, content: "长高的标题" },
    paragraph(b, "正文"),
    { type: "heading", props: { level: 2 }, content: "节标题" },
    { id: c, type: "table", content: {
      type: "tableContent",
      columnWidths: [300, 300, 300],
      rows: [{ cells: ["月份", "作物", "状态"].map(text => [{ type: "text", text, styles: {} }]) }],
    } },
  ], { focus: false });
  for (const width of [459, 999]) {
    await p.setViewportSize({ width, height: 550 });
    const geometry = await p.evaluate(() => {
      const rect = selector => document.querySelector(selector).getBoundingClientRect();
      const prose = rect('.bn-editor [data-content-type="paragraph"]');
      const wrapper = rect(".bn-editor .tableWrapper");
      const table = rect(".bn-editor table");
      return {
        proseLeft: prose.left, tableLeft: table.left,
        proseRight: prose.right, tableRight: table.right,
        wrapperRight: wrapper.right, pageWidth: document.documentElement.scrollWidth,
      };
    });
    assert.ok(Math.abs(geometry.tableLeft - geometry.proseLeft) < 1);
    assert.ok(geometry.tableRight >= geometry.proseRight - 1);
    assert.ok(geometry.wrapperRight > geometry.proseRight, "table widgets have space in the gutter");
    assert.equal(geometry.pageWidth, width, "a wide table does not cause page-level horizontal scrolling");

    for (const heading of await p.locator(".bn-editor :is(h1, h2)").all()) {
      await heading.hover();
      const { y, height } = await heading.boundingBox();
      await p.waitForFunction(center => {
        const gutter = document.querySelector(".redraft-block-tools")?.getBoundingClientRect();
        return gutter && Math.abs(gutter.y + gutter.height / 2 - center) < 1;
      }, y + height / 2);
      const gutter = await p.locator(".redraft-block-tools").boundingBox();
      assert.ok(gutter.x >= 3, "both buttons clear the viewport edge");
      assert.ok(gutter.x + gutter.width - 2 <= geometry.proseLeft, "buttons stay outside the text");
    }
  }
});

test("the writing column keeps the title clear and scrolls it away with the first line", async t => {
  const p = await pageFor(t);
  await p.setViewportSize({ width: 772, height: 608 });
  await open(p, Array.from({ length: 60 }, () => paragraph(undefined, "窗外的树")), { headerHeight: 64 });
  assert.deepEqual(await p.evaluate(() => {
    const [first, second] = document.querySelectorAll(".bn-editor p");
    const box = first.closest(".bn-block-content").getBoundingClientRect();
    return [box.x, box.y, box.width, second.getBoundingClientRect().y - box.y, getComputedStyle(first).fontSize];
  }), [48, 64, 676, 28, "15px"]);
  await p.locator(".bn-editor p").first().dblclick();
  const tools = p.locator(".bn-formatting-toolbar");
  await tools.waitFor();
  await p.waitForFunction(() => document.querySelector(".bn-formatting-toolbar")?.getBoundingClientRect().y >= 64);
  await p.setViewportSize({ width: 301, height: 508 });
  await p.waitForFunction(() => {
    const toolbar = document.querySelector(".bn-formatting-toolbar")?.getBoundingClientRect();
    return toolbar && toolbar.x >= 0 && toolbar.right <= innerWidth && toolbar.top >= 64;
  });
  await p.evaluate(() => window.scrollTo(0, 200));
  await p.waitForFunction(() => window.messages.some(m => m.kind === "headerScroll" && m.offset === 64));
  await open(p, [paragraph(a)], { token: "next", headerHeight: 64 });
  assert.equal(await p.evaluate(() => window.scrollY), 0);
});

test("the writing column and block controls reflow without covering the text or losing edits", async t => {
  const p = await pageFor(t);
  await open(p, [paragraph(a, "第一行"), paragraph(b, "第二行")], { headerHeight: 64 });
  const line = p.locator(".bn-editor p").last();
  await line.click();
  await p.keyboard.press("End");
  await p.keyboard.insertText("。");
  for (const [width, inset, direction] of [
    [301, 24, "column"], [519, 24, "column"], [520, 48, "row"], [830, 55, "row"], [1309, 294.5, "row"],
  ]) {
    await p.setViewportSize({ width, height: 480 });
    await line.hover();
    const box = await line.evaluate(el => el.closest(".bn-block-content").getBoundingClientRect().toJSON());
    assert.equal(box.x, inset);
    assert.equal(box.width, width - 2 * inset);
    const tools = p.locator(".redraft-block-tools");
    await tools.waitFor();
    await p.waitForFunction(x => {
      const tools = document.querySelector(".redraft-block-tools");
      return tools && Math.abs(tools.getBoundingClientRect().right - x) < 1;
    }, inset);
    assert.equal(await tools.evaluate(el => getComputedStyle(el).flexDirection), direction);
    for (const button of await tools.getByRole("button").all()) {
      const rect = await button.boundingBox();
      assert.ok(rect.x >= 0 && rect.x + rect.width <= inset);
    }
  }
  await p.keyboard.press("Shift+F10");
  await p.getByRole("menuitem", { name: "转换块类型" }).focus();
  await p.keyboard.press("ArrowRight");
  await p.getByRole("menuitem", { name: "二级标题" }).click();
  const blocks = (await changes(p)).at(-1).blocks;
  assert.deepEqual(blocks.map(item => [item.id, item.type]), [[a, "paragraph"], [b, "heading"]]);
  assert.equal(blocks[1].props.level, 2);
  await p.keyboard.press(`${mod}+z`);
  assert.equal((await changes(p)).at(-1).blocks[1].type, "paragraph");
  assert.equal(await line.textContent(), "第二行。");
});
