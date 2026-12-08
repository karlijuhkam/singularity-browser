// A small stand-in for a browser page, enough to render Plugins/topic-agent/stream.tsx under Bun:
// - a fake DOM (elements, text nodes, attributes, listeners, simple selectors) that throws if
//   anything sets `innerHTML` or `outerHTML`, so a test can prove untrusted text only ever became
//   text nodes;
// - a stand-in for Preact (`preact`, `preact/hooks`, the JSX runtimes), registered with Bun's
//   `plugin()` before the page is imported. Like the one in PluginPageTests.swift it has no diffing:
//   every change builds the page's DOM again, and hook state lives in slots named by the
//   component's place in the tree. It provides exactly what the page uses: render, Fragment,
//   useState, useRef, useEffect (with clean-ups), useLayoutEffect.
// The real Preact, in a real web view, is RealTopicPageTests (opt-in, Swift).
import { plugin } from "bun";

// ---- The DOM ---------------------------------------------------------------------------------------

export class FakeNode {
  readonly childNodes: FakeNode[] = [];
  parentNode: FakeElement | null = null;
  constructor(readonly nodeType: 1 | 3, readonly ownerDocument: FakeDocument) {}

  get textContent(): string {
    return this.childNodes.map((c) => c.textContent).join("");
  }
}

export class FakeText extends FakeNode {
  constructor(public data: string, doc: FakeDocument) {
    super(3, doc);
  }
  override get textContent(): string {
    return this.data;
  }
}

type Listener = (event: any) => void;

export class FakeElement extends FakeNode {
  readonly tagName: string;
  readonly attributes = new Map<string, string>();
  readonly listeners = new Map<string, Listener[]>();
  readonly style: Record<string, string> = {};
  className = "";
  id = "";
  // Properties the page may set (real elements have them; the stand-in sets a prop when `name in element`).
  value = "";
  disabled = false;
  hidden = false;
  src = "";
  alt = "";
  placeholder = "";
  rows = 0;
  type = "";
  title = "";
  tabIndex = 0;
  rel = "";
  href = "";
  scrollTop = 0;
  scrollHeight = 0;
  clientHeight = 0;

  constructor(tag: string, doc: FakeDocument) {
    super(1, doc);
    this.tagName = tag.toUpperCase();
  }

  set innerHTML(_value: string) {
    throw new Error("innerHTML is never used by the page");
  }
  set outerHTML(_value: string) {
    throw new Error("outerHTML is never used by the page");
  }

  setAttribute(name: string, value: string): void {
    this.attributes.set(name, String(value));
  }
  getAttribute(name: string): string | null {
    return this.attributes.get(name) ?? null;
  }

  appendChild<T extends FakeNode>(child: T): T {
    child.parentNode?.removeChild(child);
    this.childNodes.push(child);
    child.parentNode = this;
    return child;
  }
  removeChild<T extends FakeNode>(child: T): T {
    const i = this.childNodes.indexOf(child);
    if (i >= 0) this.childNodes.splice(i, 1);
    child.parentNode = null;
    return child;
  }
  append(...children: (FakeNode | string)[]): void {
    for (const child of children) this.appendChild(typeof child === "string" ? this.ownerDocument.createTextNode(child) : child);
  }
  replaceChildren(...children: (FakeNode | string)[]): void {
    for (const child of [...this.childNodes]) this.removeChild(child);
    this.append(...children);
  }

  addEventListener(type: string, listener: Listener): void {
    this.listeners.set(type, [...(this.listeners.get(type) ?? []), listener]);
  }
  removeEventListener(type: string, listener: Listener): void {
    this.listeners.set(type, (this.listeners.get(type) ?? []).filter((l) => l !== listener));
  }
  /** Sends an event to this element's listeners and then its ancestors' (bubbling). */
  dispatch(type: string, fields: Record<string, unknown> = {}): { defaultPrevented: boolean } {
    let prevented = false;
    let node: FakeElement | null = this;
    while (node !== null) {
      const event = { type, target: this, currentTarget: node, preventDefault: () => void (prevented = true), ...fields };
      for (const listener of node.listeners.get(type) ?? []) listener(event);
      node = node.parentNode;
    }
    return { defaultPrevented: prevented };
  }
  click(): void {
    this.dispatch("click");
  }
  focus(): void {
    this.ownerDocument.activeElement = this;
  }

  get children(): FakeElement[] {
    return this.childNodes.filter((c): c is FakeElement => c instanceof FakeElement);
  }

  /** Every element below this one, depth first. */
  descendants(): FakeElement[] {
    return this.children.flatMap((c) => [c, ...c.descendants()]);
  }

  matches(compound: string): boolean {
    const m = /^([a-zA-Z][a-zA-Z0-9]*)?((?:\.[\w-]+)*)((?:\[[\w-]+(?:="[^"]*")?\])*)$/.exec(compound);
    if (!m) throw new Error("the fake DOM can't read the selector " + compound);
    if (m[1] && m[1].toUpperCase() !== this.tagName) return false;
    const classes = this.className.split(/\s+/).filter(Boolean);
    for (const cls of m[2].split(".").filter(Boolean)) if (!classes.includes(cls)) return false;
    for (const attr of m[3].match(/\[[^\]]+\]/g) ?? []) {
      const [, name, value] = /^\[([\w-]+)(?:="([^"]*)")?\]$/.exec(attr)!;
      const actual = name === "id" ? this.id : this.getAttribute(name);
      if (actual === null || actual === "" && name === "id") return false;
      if (value !== undefined && actual !== value) return false;
    }
    return true;
  }

  /** Elements matching a selector of compounds separated by spaces (descendants). */
  querySelectorAll(selector: string): FakeElement[] {
    const parts = selector.trim().split(/\s+/);
    return this.descendants().filter((element) => {
      if (!element.matches(parts.at(-1)!)) return false;
      let i = parts.length - 2;
      let node = element.parentNode;
      while (i >= 0 && node !== null && node !== this) {
        if (node.matches(parts[i])) i -= 1;
        node = node.parentNode;
      }
      return i < 0;
    });
  }
  querySelector(selector: string): FakeElement | null {
    return this.querySelectorAll(selector)[0] ?? null;
  }
}

export class FakeDocument {
  readonly documentElement: FakeElement;
  readonly head: FakeElement;
  readonly body: FakeElement;
  activeElement: FakeElement | null = null;

  constructor() {
    this.documentElement = new FakeElement("html", this);
    this.head = new FakeElement("head", this);
    this.body = new FakeElement("body", this);
    this.documentElement.append(this.head, this.body);
    this.activeElement = this.body;
  }
  createElement(tag: string): FakeElement {
    return new FakeElement(tag, this);
  }
  createTextNode(text: string): FakeText {
    return new FakeText(String(text), this);
  }
  getElementById(id: string): FakeElement | null {
    return this.documentElement.descendants().find((e) => e.id === id) ?? null;
  }
  querySelectorAll(selector: string): FakeElement[] {
    return this.documentElement.querySelectorAll(selector);
  }
  querySelector(selector: string): FakeElement | null {
    return this.documentElement.querySelector(selector);
  }
}

/** Every text node under `node`. */
export function textNodes(node: FakeNode): FakeText[] {
  return node.childNodes.flatMap((c) => (c instanceof FakeText ? [c] : textNodes(c)));
}

// ---- The Preact stand-in ---------------------------------------------------------------------------

type VNode = { type: any; props: Record<string, any> };
type Slot = { fresh: boolean; get(): any; set(value: any): void };
type Root = { vnode: VNode; parent: FakeElement; slots: Map<string, any>; cleanups: Map<string, () => void> };

const roots = new Map<FakeElement, Root>();
let frame: { root: Root; path: string; next: number } | null = null;
let queued = false;
let layoutEffects: (() => void)[] = [];
let effects: (() => void)[] = [];

function Fragment(props: { children?: unknown }) {
  return props.children;
}

function slot(): Slot & { key: string; root: Root } {
  if (frame === null) throw new Error("a hook outside a component");
  const key = frame.path + "#" + frame.next++;
  const root = frame.root;
  return { key, root, fresh: !root.slots.has(key), get: () => root.slots.get(key), set: (value) => void root.slots.set(key, value) };
}

function rerender() {
  if (queued) return;
  queued = true;
  queueMicrotask(() => {
    queued = false;
    for (const root of [...roots.values()]) draw(root);
  });
}

const PROPERTIES = new Set(["value", "disabled", "hidden", "src", "alt", "placeholder", "rows", "type", "title", "tabIndex", "id", "rel", "href"]);

function build(node: unknown, path: string, root: Root, doc: FakeDocument): FakeNode[] {
  if (node === null || node === undefined || typeof node === "boolean") return [];
  if (Array.isArray(node)) return node.flatMap((child, i) => build(child, path + "." + i, root, doc));
  if (typeof node !== "object") return [doc.createTextNode(String(node))];
  const { type, props } = node as VNode;
  if (typeof type === "function") {
    const outer = frame;
    frame = { root, path: path + "/" + (type.name || "anonymous"), next: 0 };
    try {
      return build(type(props), frame.path, root, doc);
    } finally {
      frame = outer;
    }
  }
  const element = doc.createElement(type);
  for (const [name, value] of Object.entries(props)) {
    if (name === "children" || name === "key") continue;
    if (name === "ref") {
      if (value) value.current = element;
    } else if (name === "class" || name === "className") element.className = value ?? "";
    else if (name === "style" && value && typeof value === "object") Object.assign(element.style, value);
    else if (name.startsWith("on") && typeof value === "function") element.addEventListener(name.slice(2).toLowerCase(), value);
    else if (PROPERTIES.has(name)) (element as any)[name] = value;
    else if (value !== false && value !== null && value !== undefined) element.setAttribute(name, String(value));
  }
  element.append(...build(props.children, path, root, doc));
  return [element];
}

function draw(root: Root) {
  layoutEffects = [];
  root.parent.replaceChildren(...build(root.vnode, "", root, root.parent.ownerDocument));
  for (const run of layoutEffects.splice(0)) run();
  const later = effects.splice(0);
  if (later.length > 0) setTimeout(() => later.forEach((run) => run()), 0);
}

function render(vnode: VNode | null, parent: FakeElement) {
  const existing = roots.get(parent);
  if (vnode === null) {
    // Unmount: the clean-ups run, the slots go.
    if (existing) for (const cleanup of existing.cleanups.values()) cleanup();
    roots.delete(parent);
    parent.replaceChildren();
    return;
  }
  const root: Root = existing ?? { vnode, parent, slots: new Map(), cleanups: new Map() };
  root.vnode = vnode;
  roots.set(parent, root);
  draw(root);
}

function changed(before: unknown[] | undefined, after: unknown[] | undefined) {
  return before === undefined || after === undefined || before.length !== after.length
    || before.some((value, i) => !Object.is(value, after[i]));
}

function useState<T>(initial: T | (() => T)): [T, (next: T | ((current: T) => T)) => void] {
  const s = slot();
  if (s.fresh) s.set(typeof initial === "function" ? (initial as () => T)() : initial);
  const set = (next: T | ((current: T) => T)) => {
    if (!roots.has(s.root.parent) || roots.get(s.root.parent) !== s.root) return; // unmounted
    const value = typeof next === "function" ? (next as (c: T) => T)(s.get()) : next;
    if (!Object.is(value, s.get())) {
      s.set(value);
      rerender();
    }
  };
  return [s.get(), set];
}

function useRef<T>(initial: T): { current: T } {
  const s = slot();
  if (s.fresh) s.set({ current: initial });
  return s.get();
}

function useEffect(run: () => void | (() => void), deps?: unknown[]) {
  const s = slot();
  const before = s.fresh ? undefined : s.get();
  if (!changed(before, deps)) return;
  s.set(deps);
  effects.push(() => {
    if (roots.get(s.root.parent) !== s.root) return;
    s.root.cleanups.get(s.key)?.();
    s.root.cleanups.delete(s.key);
    const cleanup = run();
    if (typeof cleanup === "function") s.root.cleanups.set(s.key, cleanup);
  });
}

// Every change makes new elements, so a layout effect (which works on them) runs every time.
function useLayoutEffect(run: () => void, _deps?: unknown[]) {
  slot();
  layoutEffects.push(run);
}

const jsx = (type: unknown, props: Record<string, unknown>) => ({ type, props });

/** Registers the stand-in as the modules `preact`, `preact/hooks` and the two JSX runtimes. */
export function installFakePreact() {
  const modules: Record<string, Record<string, unknown>> = {
    preact: { render, Fragment, h: (type: unknown, props: any, ...children: unknown[]) => ({ type, props: { ...props, children } }) },
    "preact/hooks": { useState, useRef, useEffect, useLayoutEffect },
    "preact/jsx-runtime": { jsx, jsxs: jsx, Fragment },
    "preact/jsx-dev-runtime": { jsxDEV: jsx, Fragment },
  };
  for (const [name, exports] of Object.entries(modules)) {
    plugin({ name: "fake " + name, setup: (build) => void build.module(name, () => ({ exports, loader: "object" })) });
  }
}

/** Waits for the stand-in's queued redraws and effects (microtasks and 0 ms timers). */
export async function settle(ms = 5) {
  for (let i = 0; i < 3; i++) await new Promise((resolve) => setTimeout(resolve, ms));
}
