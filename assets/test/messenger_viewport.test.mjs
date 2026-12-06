import assert from "node:assert/strict";
import test from "node:test";
import { MessengerHooks } from "../js/messenger_hooks.js";

// Model viewport geometry to exercise the real hook's scroll and patch lifecycle.
function viewportHarness({ historical = false } = {}) {
  const events = {};
  const listeners = {};
  const viewport = {
    scrollTop: 0,
    clientHeight: 200,
    children: [],
    get scrollHeight() { return this.children.length * 20; },
    getBoundingClientRect: () => ({ top: 0 }),
    contains(row) { return this.children.includes(row); },
    querySelectorAll() { return this.children; },
    addEventListener(name, handler) { listeners[name] = handler; },
    removeEventListener() {},
  };
  function row(id) {
    return {
      id: `row-${id}`,
      dataset: { messageId: String(id) },
      getBoundingClientRect() {
        const top = viewport.children.indexOf(this) * 20 - viewport.scrollTop;
        return { top, bottom: top + 20 };
      },
    };
  }
  viewport.children = Array.from({ length: 60 }, (_, i) => row(i));
  const jump = {
    hidden: true,
    parentElement: { dataset: { newMessagesLabel: "New messages: __COUNT__", latestLabel: "Latest messages" } },
  };
  const el = {
    dataset: { conversationId: "chat", scrollTarget: "bottom", hasNewer: String(historical) },
    querySelector(selector) { return selector === "[data-message-viewport]" ? viewport : jump; },
    querySelectorAll: () => [],
    contains: (target) => viewport.contains(target),
  };
  globalThis.document = {
    getElementById: (id) => viewport.children.find((r) => r.id === id),
    addEventListener() {}, removeEventListener() {},
  };
  globalThis.window = { addEventListener() {}, removeEventListener() {} };
  globalThis.IntersectionObserver = class {
    observe() {} unobserve() {} disconnect() {}
  };
  const hook = Object.assign({}, MessengerHooks.MessageViewport, {
    el,
    handleEvent(name, handler) { events[name] = handler; },
    pushEvent() {},
  });
  hook.mounted();
  // Browsers clamp scrollTop to the available scroll range.
  const clamp = () => { viewport.scrollTop = Math.min(viewport.scrollTop, viewport.scrollHeight - viewport.clientHeight); };
  clamp();
  return {
    hook, viewport, jump, el,
    scroll(top) { viewport.scrollTop = top; listeners.scroll(); },
    append(own = false, conversation_id = "chat") {
      hook.beforeUpdate();
      viewport.children.push(row(viewport.children.length + 1000));
      hook.updated();
      events.thread_new_message({ conversation_id, own });
      clamp();
    },
    prepend() {
      hook.beforeUpdate();
      viewport.children.unshift(...Array.from({ length: 50 }, (_, i) => row(`older-${i}`)));
      hook.updated();
    },
    latest() {
      el.dataset.hasNewer = "false";
      events.scroll_thread({ conversation_id: "chat", to: "bottom" });
      clamp();
    },
  };
}

test("incoming messages follow the tail when the reader is already at the bottom", () => {
  const h = viewportHarness();
  h.append();
  assert.equal(h.viewport.scrollTop, h.viewport.scrollHeight - h.viewport.clientHeight);
  assert.equal(h.jump.hidden, true);
  h.hook.destroyed();
});

test("reading history preserves position and counts new messages until jumping to latest", () => {
  const h = viewportHarness();
  h.scroll(200);
  h.append();
  h.append();
  assert.equal(h.viewport.scrollTop, 200);
  assert.equal(h.jump.hidden, false);
  assert.equal(h.jump.textContent, "New messages: 2");
  h.latest();
  assert.equal(h.jump.hidden, true);
  assert.equal(h.hook.newMessageCount, 0);
  assert.equal(h.viewport.scrollTop, h.viewport.scrollHeight - h.viewport.clientHeight);
});

test("prepending history preserves the visible row and its offset", () => {
  const h = viewportHarness();
  h.scroll(205);
  const anchor = h.viewport.children[10];
  const offset = anchor.getBoundingClientRect().top;
  h.prepend();
  assert.equal(anchor.getBoundingClientRect().top, offset);
  assert.equal(h.viewport.scrollTop, 1205);
});

test("the bottom of a historical page is not the tail of the conversation", () => {
  const h = viewportHarness({ historical: true });
  assert.equal(h.jump.hidden, false);
  const position = h.viewport.scrollTop;
  h.append();
  assert.equal(h.viewport.scrollTop, position);
  assert.equal(h.jump.textContent, "New messages: 1");
});

test("scrolling to the tail clears the counter; own sends also follow the tail", () => {
  const h = viewportHarness();
  h.scroll(100);
  h.append();
  h.scroll(h.viewport.scrollHeight - h.viewport.clientHeight);
  assert.equal(h.jump.hidden, true);
  h.scroll(100);
  h.append(true);
  assert.equal(h.viewport.scrollTop, h.viewport.scrollHeight - h.viewport.clientHeight);
  assert.equal(h.jump.hidden, true);
});

test("another conversation's event does not change scroll position or counter", () => {
  const h = viewportHarness();
  h.scroll(100);
  h.append(false, "other-chat");
  assert.equal(h.viewport.scrollTop, 100);
  assert.equal(h.hook.newMessageCount, 0);
});
