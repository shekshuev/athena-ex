export function groupedMovePayload(event) {
  return {
    ...event.to.dataset,
    id: event.item.dataset.id,
    new_index: event.newDraggableIndex ?? event.newIndex,
    old_index: event.oldDraggableIndex ?? event.oldIndex,
  };
}

export function restoreSortOrigin(event) {
  if (event.from === event.to && event.oldIndex === event.newIndex) return;
  // LiveView owns both lists. Restore the DOM before letting its patch move
  // the keyed item, so editors and their event handlers stay with the item.
  event.item.remove();
  event.from.insertBefore(event.item, event.from.children[event.oldIndex] || null);
}
