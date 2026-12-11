export const SurveyChoice = {
  mounted() {
    this.syncOther = (event) => syncOtherChoice(this.el, event.target, event.type);
    // Run before LiveView serializes the form for phx-change.
    this.el.addEventListener("input", this.syncOther, true);
    this.el.addEventListener("change", this.syncOther, true);
  },
  destroyed() {
    this.el.removeEventListener("input", this.syncOther, true);
    this.el.removeEventListener("change", this.syncOther, true);
  },
};

export function syncOtherChoice(form, target, eventType) {
  const text = form.querySelector('[name="value[other_text]"]');
  const other = form.querySelector('input[value="other"]');
  if (!text || !other) return;

  if (target === text && text.value.trim()) {
    if (other.type === "radio") {
      for (const radio of form.querySelectorAll('input[name="value[choice_id]"]')) {
        radio.checked = radio === other;
      }
    }
    other.checked = true;
  }

  if (eventType === "change" && target !== text) {
    const uncheckedOther = target === other && !other.checked;
    const ordinaryRadio = other.type === "radio" && target.type === "radio" && target !== other && target.checked;
    if (uncheckedOther || ordinaryRadio) text.value = "";
  }
}
