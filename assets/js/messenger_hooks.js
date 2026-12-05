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
    this.viewport = this.el.querySelector("[data-message-viewport]");
    this.jump = this.el.querySelector("[data-jump-latest]");
    this.jumpLabels = this.jump.parentElement.dataset;
    this.newMessageCount = 0;
    this.windowVersion = this.el.dataset.windowVersion;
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
    }, { root: this.viewport, threshold: [0, 0.01] });

    this.reportOnFocus = () => this.reportVisible();
    window.addEventListener("focus", this.reportOnFocus);
    document.addEventListener("visibilitychange", this.reportOnFocus);

    this.handleEvent("scroll_thread", ({ conversation_id, to }) => {
      if (conversation_id === this.el.dataset.conversationId) this.scrollThread(to);
    });

    this.handleEvent("thread_new_message", ({ conversation_id, own }) => {
      if (conversation_id !== this.el.dataset.conversationId) return;
      if (own || (this.followedTailBeforePatch && !this.hasNewer())) {
        this.scrollThread("bottom");
      } else {
        this.newMessageCount += 1;
        this.renderJump();
      }
    });

    this.onScroll = () => {
      this.atBottom = this.isAtBottom();
      if (this.atBottom && !this.hasNewer()) this.newMessageCount = 0;
      this.renderJump();
      this.reportPosition();
    };
    this.viewport.addEventListener("scroll", this.onScroll, { passive: true });
    this.scrollThread(this.el.dataset.scrollTarget);
    this.observeMessages();
  },

  beforeUpdate() {
    this.followedTailBeforePatch = this.isAtBottom() && !this.hasNewer();
    const top = this.viewport.getBoundingClientRect().top;
    const anchor = [...this.viewport.querySelectorAll("[data-message-id]")].find(
      (row) => row.dataset.messageId !== "read-divider" && row.getBoundingClientRect().bottom > top,
    );
    this.anchor = anchor && { id: anchor.id, offset: anchor.getBoundingClientRect().top - top };
  },

  updated() {
    // Preserve the visible row, even when old rows are prepended or trimmed.
    const anchor = this.anchor && document.getElementById(this.anchor.id);
    if (anchor && this.viewport.contains(anchor)) {
      this.viewport.scrollTop += anchor.getBoundingClientRect().top -
        this.viewport.getBoundingClientRect().top - this.anchor.offset;
    }
    this.observeMessages();
    this.atBottom = this.isAtBottom();
    this.renderJump();
    if (this.windowVersion !== this.el.dataset.windowVersion) {
      this.windowVersion = this.el.dataset.windowVersion;
      this.reportedPosition = null;
      this.reportPosition();
    }
  },

  disconnected() {
    this.connected = false;
  },

  reconnected() {
    this.connected = true;
    this.lastSeenAt = null;
    this.reportedPosition = null;
    this.reportPosition();
    this.reportVisible();
  },

  destroyed() {
    this.observer.disconnect();
    this.viewport.removeEventListener("scroll", this.onScroll);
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

  hasNewer() {
    return this.el.dataset.hasNewer === "true";
  },

  reportPosition() {
    const atBottom = this.isAtBottom() && !this.hasNewer();
    if (!this.connected || this.reportedPosition === atBottom) return;
    this.reportedPosition = atBottom;
    this.pushEvent("thread_position", {
      conversation_id: this.el.dataset.conversationId,
      at_bottom: atBottom,
    });
  },

  isAtBottom() {
    return this.viewport.scrollHeight - this.viewport.scrollTop - this.viewport.clientHeight <= 48;
  },

  renderJump() {
    this.jump.hidden = this.newMessageCount === 0 && !this.hasNewer();
    this.jump.textContent = this.newMessageCount > 0
      ? this.jumpLabels.newMessagesLabel.replace("__COUNT__", String(this.newMessageCount))
      : this.jumpLabels.latestLabel;
  },

  scrollThread(to) {
    const target = to && to !== "bottom" && document.getElementById(to);
    if (target && this.el.contains(target)) {
      this.viewport.scrollTop += target.getBoundingClientRect().top -
        this.viewport.getBoundingClientRect().top - this.viewport.clientHeight / 2;
    } else {
      this.viewport.scrollTop = this.viewport.scrollHeight;
      this.newMessageCount = 0;
    }
    this.atBottom = this.isAtBottom();
    this.followedTailBeforePatch = this.atBottom && !this.hasNewer();
    this.renderJump();
    this.reportPosition();
  },
};
