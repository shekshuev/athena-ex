// Composer keyboard behavior for the messenger: Enter sends, Shift+Enter
// inserts a newline (a plain <textarea>'s only default is "always newline",
// so sending on Enter has to be done here). When the @mention dropdown is
// open (server-rendered, see ComposerComponent), Up/Down/Enter drive it
// instead of the textarea, so picking a suggestion can never race with
// sending the raw "@partial" text.
export const MessengerHooks = {};

MessengerHooks.ComposerKeydown = {
  mounted() {
    this.handleKeydown = (event) => {
      const suggestionsOpen = this.el.dataset.suggestionsOpen === "true";

      if (event.key === "ArrowDown" || event.key === "ArrowUp") {
        if (!suggestionsOpen) return;

        event.preventDefault();
        this.pushEventTo(this.el.form, "move_highlight", {
          direction: event.key === "ArrowDown" ? "down" : "up",
        });
        return;
      }

      if (event.key === "Enter" && !event.shiftKey) {
        event.preventDefault();

        if (suggestionsOpen) {
          this.pushEventTo(this.el.form, "select_highlighted_mention", {});
        } else {
          this.el.form.requestSubmit();
        }
      }
    };

    this.handlePaste = (event) => {
      const files = event.clipboardData?.files;
      if (!files?.length) return;

      event.preventDefault();
      this.uploadTo(this.el.form, "chat_files", files);
    };

    this.el.addEventListener("keydown", this.handleKeydown);
    this.el.addEventListener("paste", this.handlePaste);
    this.refreshQuota = () => this.pushEventTo(this.el.form, "refresh_attachment_quota", {});
    window.addEventListener("focus", this.refreshQuota);
  },

  destroyed() {
    this.el.removeEventListener("keydown", this.handleKeydown);
    this.el.removeEventListener("paste", this.handlePaste);
    window.removeEventListener("focus", this.refreshQuota);
  },
};

MessengerHooks.MessageViewport = {
  mounted() {
    this.visibleMessages = new Set();
    this.observedMessages = new Set();
    this.connected = true;

    this.observer = new IntersectionObserver((entries) => {
      for (const entry of entries) {
        if (entry.isIntersecting && entry.intersectionRect.height > 0) {
          this.visibleMessages.add(entry.target);
        } else {
          this.visibleMessages.delete(entry.target);
        }
      }
      this.reportVisible();
    }, { root: this.el, threshold: [0, 0.01] });

    this.reportOnFocus = () => this.reportVisible();
    window.addEventListener("focus", this.reportOnFocus);
    document.addEventListener("visibilitychange", this.reportOnFocus);

    this.handleEvent("scroll_thread", ({ conversation_id, to }) => {
      if (conversation_id === this.el.dataset.conversationId) this.scrollThread(to);
    });

    this.scrollThread(this.el.dataset.scrollTarget);
    this.observeMessages();
  },

  updated() {
    this.observeMessages();
  },

  disconnected() {
    this.connected = false;
  },

  reconnected() {
    this.connected = true;
    this.lastSeenAt = null;
    this.reportVisible();
  },

  destroyed() {
    this.observer.disconnect();
    window.removeEventListener("focus", this.reportOnFocus);
    document.removeEventListener("visibilitychange", this.reportOnFocus);
  },

  observeMessages() {
    const currentMessages = new Set(this.el.querySelectorAll("[data-incoming-id]"));

    for (const message of this.observedMessages) {
      if (!currentMessages.has(message)) {
        this.observer.unobserve(message);
        this.visibleMessages.delete(message);
      }
    }

    for (const message of currentMessages) {
      if (!this.observedMessages.has(message)) this.observer.observe(message);
    }

    this.observedMessages = currentMessages;
  },

  reportVisible() {
    if (!this.connected || document.hidden || !document.hasFocus()) return;

    let newest;
    for (const message of this.visibleMessages) {
      if (!message.dataset.incomingId || !this.el.contains(message)) continue;
      if (!newest || message.dataset.sentAt > newest.dataset.sentAt) newest = message;
    }

    if (!newest || (this.lastSeenAt && newest.dataset.sentAt <= this.lastSeenAt)) return;

    this.lastSeenAt = newest.dataset.sentAt;
    this.pushEvent("messages_seen", {
      conversation_id: this.el.dataset.conversationId,
      message_id: newest.dataset.incomingId,
    });
  },

  scrollThread(to) {
    const target = to && to !== "bottom" && document.getElementById(to);
    if (target && this.el.contains(target)) {
      this.el.scrollTop += target.getBoundingClientRect().top -
        this.el.getBoundingClientRect().top - this.el.clientHeight / 2;
    } else {
      this.el.scrollTop = this.el.scrollHeight;
    }
  },
};
