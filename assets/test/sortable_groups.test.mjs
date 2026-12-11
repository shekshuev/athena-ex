import assert from "node:assert/strict";
import test from "node:test";
import { groupedMovePayload, restoreSortOrigin } from "../js/sortable_groups.js";

test("a cross-page drag submits the destination page and local position", () => {
  const event = {
    from: { dataset: { page: "0" } },
    to: { dataset: { page: "2", group: "survey-123" } },
    item: { dataset: { id: "question-7" } },
    oldIndex: 5, newIndex: 2, newDraggableIndex: 1, oldDraggableIndex: 4,
  };
  assert.deepEqual(groupedMovePayload(event), {
    page: "2", group: "survey-123", id: "question-7", new_index: 1, old_index: 4,
  });
});

test("the moved node returns to its original position for LiveView's patch", () => {
  const a = {}, b = {}, moved = { remove() { this.removed = true; } };
  let inserted;
  const from = { children: [a, b], insertBefore(node, anchor) { inserted = { node, anchor }; } };
  restoreSortOrigin({ from, to: {}, item: moved, oldIndex: 1, newIndex: 0 });
  assert.equal(moved.removed, true);
  assert.equal(inserted.node, moved);
  assert.equal(inserted.anchor, b);
});

test("dropping without moving leaves the editor DOM attached", () => {
  const list = {};
  restoreSortOrigin({ from: list, to: list, oldIndex: 1, newIndex: 1,
    item: { remove() { assert.fail("must keep the editor attached"); } } });
});
