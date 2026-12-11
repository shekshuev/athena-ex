import assert from "node:assert/strict";
import test from "node:test";
import { syncOtherChoice } from "../js/survey_choice.js";

function form(type) {
  const text = { value: "" };
  const other = { type, checked: false };
  const ordinary = { type, checked: true };
  const root = {
    querySelector: (selector) => selector.includes("other_text") ? text : other,
    querySelectorAll: () => [ordinary, other],
  };
  return { root, text, other, ordinary };
}

test("typing selects Other without clearing ordinary checkboxes", () => {
  const { root, text, other, ordinary } = form("checkbox");
  text.value = "My answer";
  syncOtherChoice(root, text, "input");
  assert.equal(other.checked, true);
  assert.equal(ordinary.checked, true);
});

test("typing selects only Other in a radio group", () => {
  const { root, text, other, ordinary } = form("radio");
  text.value = "My answer";
  syncOtherChoice(root, text, "input");
  assert.equal(other.checked, true);
  assert.equal(ordinary.checked, false);
});

test("unchecking Other clears its text so autosave cannot select it again", () => {
  const { root, text, other } = form("checkbox");
  text.value = "Previous answer";
  other.checked = false;
  syncOtherChoice(root, other, "change");
  assert.equal(text.value, "");
});

test("whitespace alone does not select Other", () => {
  const { root, text, other } = form("checkbox");
  text.value = "   ";
  syncOtherChoice(root, text, "input");
  assert.equal(other.checked, false);
});

test("choosing an ordinary radio clears the previous write-in", () => {
  const { root, text, ordinary } = form("radio");
  text.value = "Previous answer";
  syncOtherChoice(root, ordinary, "change");
  assert.equal(text.value, "");
});
