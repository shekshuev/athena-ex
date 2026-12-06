defmodule AthenaWeb.MessengerLive.ThreadComponent do
  @moduledoc """
  Right-hand pane: the message list for the active conversation (with a
  "load earlier" cursor), its header (title + online/typing status), and
  the message composer. Also owns editing/deleting one's own messages.
  """
  use AthenaWeb, :live_component

  alias Athena.Identity
  alias Athena.Messaging
  alias Phoenix.LiveView.JS
  import AthenaWeb.MessengerLive.MessageComponent, only: [message_bubble: 1]

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign_new(:participants, fn -> nil end)}
  end

  @impl true
  def handle_event("save_edit", %{"id" => id, "body" => body}, socket) do
    case fetch_message(socket, id) do
      {:ok, message} ->
        case Messaging.edit_message(socket.assigns.current_user, message, %{"body" => body}) do
          {:ok, _updated} ->
            {:noreply, socket}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, gettext("Could not save the edit."))}
        end

      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("delete_message", %{"id" => id}, socket) do
    with {:ok, message} <- fetch_message(socket, id),
         {:ok, _deleted} <- Messaging.delete_message(socket.assigns.current_user, message) do
      {:noreply, socket}
    else
      _ -> {:noreply, put_flash(socket, :error, gettext("Could not delete the message."))}
    end
  end

  def handle_event("open_chat_info", _params, socket) do
    participants =
      socket.assigns.current_user
      |> Messaging.list_participant_accounts(socket.assigns.conversation)
      |> Enum.sort_by(&{String.downcase(Identity.display_name(&1)), &1.login})

    {:noreply, assign(socket, :participants, if(participants == [], do: nil, else: participants))}
  end

  def handle_event("close_chat_info", _params, socket) do
    {:noreply, assign(socket, :participants, nil)}
  end

  defp fetch_message(socket, message_id) do
    with {:ok, message} <- Messaging.get_message(message_id),
         true <- message.conversation_id == socket.assigns.conversation.id do
      {:ok, message}
    else
      _ -> :error
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div
      class="flex min-h-0 flex-col h-full"
      id={@id}
      phx-hook="MessageViewport"
      data-conversation-id={@conversation.id}
      data-scroll-target={@scroll_target}
      data-has-newer={to_string(@has_newer?)}
      data-window-version={@window_revision}
    >
      <div class="h-16 flex items-center gap-3 px-4 border-b border-base-300 shrink-0">
        <.button navigate={~p"/messenger"} variant="ghost" size="sm" class="btn-square sm:hidden">
          <.icon name="hero-arrow-left" class="size-5" />
        </.button>

        <button
          type="button"
          id={"chat-info-trigger-#{@conversation.id}"}
          class="flex min-w-0 flex-1 items-center gap-3 rounded-box px-2 py-1 text-left hover:bg-base-200 focus-visible:outline-2 focus-visible:outline-primary"
          phx-click="open_chat_info"
          phx-target={@myself}
          aria-haspopup="dialog"
          aria-expanded={to_string(@participants != nil)}
          title={gettext("Chat info")}
        >
          <.avatar
            initials={String.slice(header_title(@conversation), 0..1)}
            size="w-9"
            text_size="text-xs"
            color={if @conversation.kind == :cohort, do: "secondary", else: "neutral"}
          />

          <span class="min-w-0 flex-1">
            <span class="block truncate font-bold">{header_title(@conversation)}</span>
            <span
              id={"thread-status-#{@conversation.id}"}
              class="block truncate text-xs text-base-content/50"
              aria-live="polite"
            >
              {header_subtitle(assigns)}
            </span>
          </span>
          <.icon name="hero-information-circle" class="size-5 shrink-0 text-base-content/60" />
        </button>
      </div>

      <.modal
        :if={@participants}
        id={"chat-info-#{@conversation.id}"}
        show={true}
        on_cancel={close_chat_info(@conversation.id, @myself)}
      >
        <.focus_wrap
          id={"chat-info-dialog-#{@conversation.id}"}
          role="dialog"
          aria-modal="true"
          aria-labelledby={"chat-info-title-#{@conversation.id}"}
        >
          <div class="flex items-start justify-between gap-3">
            <div class="min-w-0">
              <h2 id={"chat-info-title-#{@conversation.id}"} class="wrap-anywhere text-lg font-bold">
                {header_title(@conversation)}
              </h2>
              <p class="text-sm text-base-content/60">{gettext("Participants")}</p>
            </div>
            <button
              type="button"
              id={"chat-info-close-#{@conversation.id}"}
              class="btn btn-ghost btn-sm btn-square"
              aria-label={gettext("Close")}
              phx-click={close_chat_info(@conversation.id, @myself)}
              phx-mounted={JS.focus()}
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>

          <ul class="mt-3 divide-y divide-base-200">
            <li :for={account <- @participants}>
              <.link
                navigate={~p"/profile/#{account.id}"}
                class="flex items-center gap-3 rounded-box px-2 py-2 hover:bg-base-200"
              >
                <.avatar
                  src={account.profile && account.profile.avatar_url}
                  initials={String.slice(Identity.display_name(account), 0, 2)}
                  size="w-9"
                  text_size="text-xs"
                />
                <span class="min-w-0">
                  <span class="block truncate font-semibold">{Identity.display_name(account)}</span>
                  <span class="block truncate text-sm text-base-content/60">@{account.login}</span>
                </span>
              </.link>
            </li>
          </ul>
        </.focus_wrap>
      </.modal>

      <div
        id={"message-viewport-#{@conversation.id}"}
        class="min-h-0 flex-1 overflow-y-auto"
        data-message-viewport
        style="overflow-anchor: none;"
      >
        <button
          :if={@has_older?}
          id="load-older-messages"
          type="button"
          class="btn btn-ghost btn-sm shrink-0"
          phx-click="load_history"
          phx-value-conversation_id={@conversation.id}
          phx-value-direction="older"
          phx-disable-with={gettext("Loading...")}
        >
          {gettext("Earlier messages")}
        </button>

        <div
          class={[
            "px-4 py-3 space-y-2",
            !@sending_allowed? && "[&_[data-edit-message]]:hidden"
          ]}
          id={"messages-#{@conversation.id}"}
          phx-update="stream"
        >
          <div :for={{dom_id, item} <- @messages} id={dom_id} data-message-id={item.id} class="py-0.5">
            <div :if={divider?(item)} id="read-divider" class="flex items-center gap-2 my-2">
              <div class="flex-1 h-px bg-error/30"></div>
              <span class="text-[11px] font-bold uppercase tracking-wide text-error shrink-0">
                {gettext("New messages")}
              </span>
              <div class="flex-1 h-px bg-error/30"></div>
            </div>

            <.message_bubble
              :if={!divider?(item)}
              message={item.message}
              own={item.own?}
              read={item.read?}
              myself={@myself}
            />
          </div>
        </div>

        <button
          :if={@has_newer?}
          id="load-newer-messages"
          type="button"
          class="btn btn-ghost btn-sm shrink-0"
          phx-click="load_history"
          phx-value-conversation_id={@conversation.id}
          phx-value-direction="newer"
          phx-disable-with={gettext("Loading...")}
        >
          {gettext("Later messages")}
        </button>
      </div>

      <div
        id={"thread-jump-#{@conversation.id}"}
        phx-update="ignore"
        class="shrink-0 text-center"
        data-new-messages-label={gettext("New messages: %{count}", count: "__COUNT__")}
        data-latest-label={gettext("Latest messages")}
      >
        <button
          type="button"
          hidden
          data-jump-latest
          class="btn btn-primary btn-sm my-1"
          phx-click="jump_latest"
          phx-value-conversation_id={@conversation.id}
          aria-live="polite"
        >
          {gettext("Latest messages")}
        </button>
      </div>

      <div class="border-t border-base-300 p-3 shrink-0">
        <p
          :if={!@sending_allowed? && @conversation.kind == :direct}
          id="direct-message-restriction"
          class="text-sm text-base-content/70"
        >
          {gettext("Direct messaging is restricted by the administrator.")}
        </p>
        <p
          :if={!@sending_allowed? && @conversation.kind == :cohort}
          id="group-message-restriction"
          class="text-sm text-base-content/70"
        >
          {gettext("You can read messages in this chat. Sending is restricted by its settings.")}
        </p>
        <.live_component
          :if={@sending_allowed?}
          module={AthenaWeb.MessengerLive.ComposerComponent}
          id={"composer-#{@conversation.id}"}
          conversation={@conversation}
          current_user={@current_user}
        />
      </div>
    </div>
    """
  end

  defp close_chat_info(conversation_id, target) do
    JS.push("close_chat_info", target: target)
    |> JS.focus(to: "#chat-info-trigger-#{conversation_id}")
  end

  defp divider?(%{id: "read-divider"}), do: true
  defp divider?(_item), do: false

  defp header_title(%{kind: :direct, other_participant: nil}), do: gettext("Unknown user")

  defp header_title(%{kind: :direct, other_participant: account}),
    do: Identity.display_name(account)

  defp header_title(%{kind: :cohort, cohort: nil}), do: gettext("Cohort chat")
  defp header_title(%{kind: :cohort, cohort: cohort}), do: cohort.name

  defp header_subtitle(%{conversation: %{kind: :direct, other_participant: account}} = assigns) do
    cond do
      typing?(assigns) ->
        gettext("typing…")

      account && MapSet.member?(assigns.online_account_ids, account.id) ->
        gettext("Online")

      account && account.last_seen_at ->
        gettext("Last seen %{time}", time: relative_time(account.last_seen_at))

      true ->
        gettext("Offline")
    end
  end

  defp header_subtitle(%{conversation: %{kind: :cohort}} = assigns) do
    if typing?(assigns), do: gettext("typing…"), else: gettext("Group chat")
  end

  defp typing?(%{typing_accounts: typing_accounts}), do: MapSet.size(typing_accounts) > 0

  defp relative_time(datetime) do
    diff = DateTime.diff(DateTime.utc_now(), datetime, :second)

    cond do
      diff < 60 -> gettext("just now")
      diff < 3600 -> gettext("%{n}m ago", n: div(diff, 60))
      diff < 86_400 -> gettext("%{n}h ago", n: div(diff, 3600))
      true -> TimeZones.format(datetime, "%d.%m.%Y")
    end
  end
end
