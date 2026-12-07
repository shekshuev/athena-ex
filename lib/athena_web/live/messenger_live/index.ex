defmodule AthenaWeb.MessengerLive.Index do
  @moduledoc """
  Two-pane messenger: a left-hand list of direct and cohort conversations,
  and the active thread (or the "new conversation" search) on the right.
  """
  use AthenaWeb, :live_view

  alias Athena.{Identity, Learning, Messaging, SystemSettings}
  alias AthenaWeb.MessengerLive.ComposerComponent
  alias AthenaWeb.Presence

  @typing_idle_ms 4000
  @message_window_size 150

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Learning.subscribe_to_messaging_contact_updates()

    socket =
      socket
      |> assign(:conversation, nil)
      |> assign(:direct_message_mode, SystemSettings.direct_message_mode())
      |> assign(:sending_allowed?, false)
      |> assign(:contacts_revision, 0)
      |> assign(:window_revision, 0)
      |> assign(:subscribed_conversation_id, nil)
      |> assign(:typing_timeout, nil)
      |> assign(:typing?, false)
      |> assign(:typing_accounts, MapSet.new())
      |> assign(:online_account_ids, online_account_ids())
      |> assign(:full_bleed, true)
      |> load_conversations()

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _url, socket) do
    socket =
      socket
      |> load_conversations()
      |> apply_action(socket.assigns.live_action, params)

    {:noreply, socket}
  end

  defp apply_action(socket, :index, _params) do
    socket
    |> unsubscribe_conversation()
    |> assign(:conversation, nil)
    |> assign(:page_title, gettext("Messenger"))
  end

  defp apply_action(socket, :new, _params) do
    socket
    |> unsubscribe_conversation()
    |> assign(:conversation, nil)
    |> assign(:page_title, gettext("New Message"))
  end

  defp apply_action(socket, :show, %{"conversation_id" => id} = params) do
    user = socket.assigns.current_user

    case Messaging.get_conversation(user, id) do
      {:ok, conversation} ->
        socket =
          socket
          |> unsubscribe_conversation()
          |> subscribe_conversation(conversation.id)
          |> assign(:conversation, conversation)
          |> assign_sending_allowed()

        opts = if params["message"], do: [around: params["message"]], else: [initial: true]
        {:ok, page} = Messaging.message_page(user, conversation, opts)
        target = Enum.find(page.messages, &(&1.id == params["message"]))

        scroll_target =
          cond do
            target -> "msg-view-#{target.id}"
            Enum.any?(page.messages, &(&1.id == page.first_unread_id)) -> "read-divider"
            true -> "bottom"
          end

        socket
        |> assign(:typing_accounts, typing_accounts(conversation.id, user.id))
        |> assign(:read_by_all_at, Messaging.read_by_all_at(user, conversation))
        |> assign(:first_unread_id, page.first_unread_id)
        |> assign(:scroll_target, scroll_target)
        |> assign(:following_tail?, scroll_target == "bottom" and not page.has_newer?)
        |> assign(:page_title, conversation_title(conversation))
        |> replace_window(page.messages, page.has_older?, page.has_newer?)
        |> push_event("scroll_thread", %{conversation_id: conversation.id, to: scroll_target})

      {:error, :not_found} ->
        socket
        |> put_flash(:error, gettext("Conversation not found."))
        |> push_navigate(to: ~p"/messenger")
    end
  end

  # Only this bounded window is retained for receipts and attachment updates.
  defp replace_window(socket, messages, has_older?, has_newer?) do
    socket
    |> assign_window(messages, has_older?, has_newer?)
    |> stream(:messages, window_items(socket, messages), reset: true)
  end

  defp assign_window(socket, messages, has_older?, has_newer?) do
    socket
    |> assign(has_older?: has_older?, has_newer?: has_newer?)
    |> update(:window_revision, &(&1 + 1))
    |> cache_window(messages)
  end

  defp window_items(socket, messages) do
    items =
      Enum.map(
        messages,
        &message_item(&1, socket.assigns.current_user.id, socket.assigns.read_by_all_at)
      )

    index = Enum.find_index(items, &(&1.id == socket.assigns.first_unread_id))

    if index, do: List.insert_at(items, index, %{id: "read-divider", own?: false}), else: items
  end

  defp cache_window(socket, messages) do
    user_id = socket.assigns.current_user.id
    read_at = socket.assigns.read_by_all_at

    assign(socket,
      loaded_messages: messages,
      sent_items:
        Map.new(
          for m <- messages,
              m.account_id == user_id,
              do: {m.id, message_item(m, user_id, read_at)}
        ),
      attachment_messages: Map.new(for m <- messages, m.attachments != [], do: {m.id, m}),
      deleted_attachment_file_ids: deleted_attachment_file_ids(messages)
    )
  end

  defp message_item(message, user_id, read_by_all_at) do
    own? = message.account_id == user_id

    %{
      id: message.id,
      message: message,
      own?: own?,
      read?: own? and read_at?(read_by_all_at, message.inserted_at)
    }
  end

  defp read_at?(nil, _inserted_at), do: false
  defp read_at?(read_at, inserted_at), do: DateTime.compare(read_at, inserted_at) != :lt

  @impl true
  def handle_event("select_conversation", %{"id" => id}, socket) do
    {:noreply, push_patch(socket, to: ~p"/messenger/#{id}")}
  end

  def handle_event("new_conversation", _params, socket) do
    {:noreply, push_patch(socket, to: ~p"/messenger/new")}
  end

  def handle_event(
        "thread_position",
        %{"conversation_id" => id, "at_bottom" => at_bottom},
        socket
      )
      when is_boolean(at_bottom) do
    if current_conversation?(socket, id) do
      {:noreply, assign(socket, :following_tail?, at_bottom)}
    else
      {:noreply, socket}
    end
  end

  def handle_event(
        "messages_seen",
        %{"conversation_id" => id, "message_id" => message_id},
        socket
      ) do
    if current_conversation?(socket, id) do
      Messaging.mark_read_through(
        socket.assigns.current_user,
        socket.assigns.conversation,
        message_id
      )
    end

    {:noreply, socket}
  end

  def handle_event("load_history", %{"conversation_id" => id, "direction" => direction}, socket)
      when direction in ["older", "newer"] do
    if current_conversation?(socket, id) and
         Messaging.participant?(socket.assigns.current_user, socket.assigns.conversation) do
      {:noreply, load_history(socket, direction)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("jump_latest", %{"conversation_id" => id}, socket) do
    if current_conversation?(socket, id) do
      {:noreply, jump_latest(socket)}
    else
      {:noreply, socket}
    end
  end

  defp load_history(%{assigns: %{loaded_messages: []}} = socket, _direction), do: socket

  defp load_history(socket, direction) do
    socket = assign(socket, :following_tail?, false)
    %{loaded_messages: messages, current_user: user, conversation: conversation} = socket.assigns
    opts = if direction == "older", do: [before: hd(messages)], else: [after: List.last(messages)]
    {:ok, page} = Messaging.message_page(user, conversation, opts)

    if direction == "older" do
      combined = Enum.uniq_by(page.messages ++ messages, & &1.id)
      trimmed = Enum.take(combined, @message_window_size)

      page_window(
        socket,
        trimmed,
        page.has_older?,
        socket.assigns.has_newer? or length(combined) > length(trimmed),
        :older
      )
    else
      combined = Enum.uniq_by(messages ++ page.messages, & &1.id)
      trimmed = Enum.take(combined, -@message_window_size)

      page_window(
        socket,
        trimmed,
        socket.assigns.has_older? or length(combined) > length(trimmed),
        page.has_newer?,
        :newer
      )
    end
  end

  defp page_window(socket, messages, has_older?, has_newer?, direction) do
    %{loaded_messages: previous, first_unread_id: first_unread_id} = socket.assigns
    previous_ids = window_ids(previous, first_unread_id)
    current_ids = window_ids(messages, first_unread_id)
    added = Enum.reject(messages, &MapSet.member?(previous_ids, &1.id))
    items = window_items(socket, added)

    socket =
      previous_ids
      |> MapSet.difference(current_ids)
      |> Enum.reduce(socket, fn id, socket -> stream_delete(socket, :messages, %{id: id}) end)
      |> assign_window(messages, has_older?, has_newer?)

    # LiveView prepends each item at index zero, so send the new page in reverse order.
    case direction do
      :older -> stream(socket, :messages, Enum.reverse(items), at: 0)
      :newer -> stream(socket, :messages, items)
    end
  end

  defp window_ids(messages, first_unread_id) do
    ids = MapSet.new(messages, & &1.id)
    if MapSet.member?(ids, first_unread_id), do: MapSet.put(ids, "read-divider"), else: ids
  end

  defp jump_latest(socket) do
    case Messaging.message_page(socket.assigns.current_user, socket.assigns.conversation) do
      {:ok, page} ->
        socket
        |> assign(:following_tail?, true)
        |> replace_window(page.messages, page.has_older?, page.has_newer?)
        |> push_event("scroll_thread", %{
          conversation_id: socket.assigns.conversation.id,
          to: "bottom"
        })

      {:error, _} ->
        socket
    end
  end

  @impl true
  def handle_info(:messaging_contacts_changed, %{assigns: %{direct_message_mode: mode}} = socket)
      when mode in [:learning, :instructors] do
    socket =
      socket
      |> update(:contacts_revision, &(&1 + 1))
      |> assign_sending_allowed()

    {:noreply, if(socket.assigns.sending_allowed?, do: socket, else: set_typing(socket, false))}
  end

  def handle_info(
        :messaging_contacts_changed,
        %{assigns: %{conversation: %{kind: :cohort}}} = socket
      ) do
    socket = assign_sending_allowed(socket)
    {:noreply, if(socket.assigns.sending_allowed?, do: socket, else: set_typing(socket, false))}
  end

  def handle_info(:messaging_contacts_changed, socket), do: {:noreply, socket}

  def handle_info(:direct_message_mode_changed, socket) do
    socket =
      socket
      |> assign(:direct_message_mode, SystemSettings.direct_message_mode())
      |> assign_sending_allowed()

    {:noreply, if(socket.assigns.sending_allowed?, do: socket, else: set_typing(socket, false))}
  end

  def handle_info({:new_message, message}, socket) do
    {:noreply, maybe_append_message(socket, message)}
  end

  def handle_info({:message_updated, message}, socket) do
    {:noreply, maybe_update_message(socket, message)}
  end

  def handle_info({:chat_attachment_deleted, conversation_id, file_id}, socket) do
    if current_conversation?(socket, conversation_id) do
      {:noreply, remove_attachment_links(socket, file_id)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({ComposerComponent, :typing, id, typing?}, socket) do
    if current_conversation?(socket, id) do
      {:noreply, set_typing(socket, typing?)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:timeout, timer, :typing_idle}, %{assigns: %{typing_timeout: timer}} = socket) do
    {:noreply, set_typing(socket, false)}
  end

  def handle_info({:conversation_read, id, reader_id}, socket) do
    if current_conversation?(socket, id) and reader_id != socket.assigns.current_user.id do
      {:noreply, refresh_receipts(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:conversation_participants_changed, conversation_id}, socket) do
    {:noreply,
     socket |> load_conversations() |> maybe_evict_current_conversation(conversation_id)}
  end

  def handle_info({:inbox_updated, _conversation_id}, socket) do
    {:noreply, load_conversations(socket)}
  end

  def handle_info({AthenaWeb.MessengerLive.NewDmComponent, {:started, conversation}}, socket) do
    {:noreply, push_patch(socket, to: ~p"/messenger/#{conversation.id}")}
  end

  def handle_info(%{event: "presence_diff", topic: "presence:lobby"}, socket) do
    {:noreply, assign(socket, :online_account_ids, online_account_ids())}
  end

  def handle_info(%{event: "presence_diff", topic: "conversation:" <> id}, socket) do
    if current_conversation?(socket, id) do
      {:noreply,
       assign(socket, :typing_accounts, typing_accounts(id, socket.assigns.current_user.id))}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:went_offline, account_id}, socket) do
    {:noreply, maybe_refresh_other_participant(socket, account_id)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp assign_sending_allowed(%{assigns: %{conversation: nil}} = socket),
    do: assign(socket, :sending_allowed?, false)

  defp assign_sending_allowed(socket) do
    %{current_user: user, conversation: conversation} = socket.assigns
    assign(socket, :sending_allowed?, Messaging.sending_allowed?(user, conversation))
  end

  defp typing_accounts(id, user_id) do
    "conversation:#{id}"
    |> Presence.list()
    |> Map.keys()
    |> MapSet.new()
    |> MapSet.delete(user_id)
  end

  defp set_typing(socket, typing?) do
    if timer = socket.assigns.typing_timeout, do: Process.cancel_timer(timer)

    socket = assign(socket, :typing_timeout, nil)

    if typing? and connected?(socket) and socket.assigns.sending_allowed? do
      start_or_extend_typing(socket)
    else
      stop_typing(socket)
    end
  end

  defp start_or_extend_typing(socket) do
    %{current_user: user, conversation: conversation} = socket.assigns

    typing? =
      socket.assigns.typing? or
        (Messaging.participant?(user, conversation) and
           match?(
             {:ok, _},
             Presence.track(self(), "conversation:#{conversation.id}", user.id, %{})
           ))

    if typing? do
      timer = :erlang.start_timer(@typing_idle_ms, self(), :typing_idle)
      assign(socket, typing?: true, typing_timeout: timer)
    else
      socket
    end
  end

  defp stop_typing(
         %{assigns: %{typing?: true, current_user: user, conversation: conversation}} = socket
       ) do
    Presence.untrack(self(), "conversation:#{conversation.id}", user.id)
    assign(socket, :typing?, false)
  end

  defp stop_typing(socket), do: socket

  defp maybe_refresh_other_participant(socket, account_id) do
    case socket.assigns.conversation do
      %{kind: :direct, other_participant: %{id: ^account_id}} = conversation ->
        refreshed = Identity.get_accounts_map([account_id]) |> Map.get(account_id)
        assign(socket, :conversation, %{conversation | other_participant: refreshed})

      _ ->
        socket
    end
  end

  defp online_account_ids do
    "presence:lobby" |> Presence.list() |> Map.keys() |> MapSet.new()
  end

  defp maybe_append_message(socket, message) do
    if current_conversation?(socket, message.conversation_id) do
      own? = message.account_id == socket.assigns.current_user.id

      socket =
        cond do
          socket.assigns.has_newer? and own? -> jump_latest(socket)
          socket.assigns.has_newer? -> socket
          own? -> socket |> assign(:following_tail?, true) |> put_message(message)
          not own? and not socket.assigns.following_tail? -> assign(socket, :has_newer?, true)
          true -> put_message(socket, message)
        end

      push_event(socket, "thread_new_message", %{
        conversation_id: message.conversation_id,
        message_id: message.id,
        own: own?
      })
    else
      socket
    end
  end

  defp maybe_update_message(socket, message) do
    if current_conversation?(socket, message.conversation_id) and
         Enum.any?(socket.assigns.loaded_messages, &(&1.id == message.id)) do
      put_message(socket, message)
    else
      socket
    end
  end

  defp deleted_attachment_file_ids(messages) do
    for message <- messages,
        %{file: nil, file_id: file_id} <- message.attachments,
        into: MapSet.new(),
        do: file_id
  end

  defp put_message(socket, message) do
    message = hide_deleted_attachment_files(message, socket.assigns.deleted_attachment_file_ids)
    item = message_item(message, socket.assigns.current_user.id, socket.assigns.read_by_all_at)

    messages =
      [message | Enum.reject(socket.assigns.loaded_messages, &(&1.id == message.id))]
      |> Enum.sort_by(&{DateTime.to_unix(&1.inserted_at, :microsecond), &1.id})

    kept = Enum.take(messages, -@message_window_size)
    removed = messages -- kept
    index = Enum.find_index(kept, &(&1.id == message.id))
    socket = cache_window(socket, kept)
    socket = if removed != [], do: assign(socket, :has_older?, true), else: socket

    socket = Enum.reduce(removed, socket, &stream_delete(&2, :messages, %{id: &1.id}))

    socket =
      if Enum.any?(removed, &(&1.id == socket.assigns.first_unread_id)),
        do: stream_delete(socket, :messages, %{id: "read-divider"}),
        else: socket

    if index do
      divider_offset =
        if Enum.any?(Enum.take(kept, index + 1), &(&1.id == socket.assigns.first_unread_id)),
          do: 1,
          else: 0

      stream_insert(socket, :messages, item, at: index + divider_offset)
    else
      socket
    end
  end

  # PubSub messages from different processes can arrive out of order.
  defp hide_deleted_attachment_files(message, deleted_file_ids) do
    attachments =
      Enum.map(message.attachments, fn attachment ->
        if MapSet.member?(deleted_file_ids, attachment.file_id) do
          %{attachment | file: nil}
        else
          attachment
        end
      end)

    %{message | attachments: attachments}
  end

  defp remove_attachment_links(socket, file_id) do
    socket = update(socket, :deleted_attachment_file_ids, &MapSet.put(&1, file_id))

    socket.assigns.attachment_messages
    |> Map.values()
    |> Enum.filter(&Enum.any?(&1.attachments, fn attachment -> attachment.file_id == file_id end))
    |> Enum.reduce(socket, fn message, acc -> put_message(acc, message) end)
  end

  defp refresh_receipts(socket) do
    %{current_user: user, conversation: conversation, sent_items: sent_items} = socket.assigns
    read_by_all_at = Messaging.read_by_all_at(user, conversation)

    if read_by_all_at == socket.assigns.read_by_all_at do
      socket
    else
      sent_items
      |> Map.values()
      |> Enum.reject(&(&1.read? == read_at?(read_by_all_at, &1.message.inserted_at)))
      |> Enum.reduce(assign(socket, :read_by_all_at, read_by_all_at), fn item, acc ->
        put_message(acc, item.message)
      end)
    end
  end

  defp maybe_evict_current_conversation(socket, conversation_id) do
    case socket.assigns.conversation do
      %{id: ^conversation_id} = conversation ->
        case Messaging.get_conversation(socket.assigns.current_user, conversation.id) do
          {:ok, refreshed} ->
            socket |> assign(:conversation, refreshed) |> refresh_receipts()

          {:error, :not_found} ->
            socket
            |> put_flash(:info, gettext("You left this conversation."))
            |> push_navigate(to: ~p"/messenger")
        end

      _ ->
        socket
    end
  end

  defp current_conversation?(%{assigns: %{conversation: %{id: id}}}, id), do: true
  defp current_conversation?(_socket, _conversation_id), do: false

  defp subscribe_conversation(socket, id) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Athena.PubSub, "conversation:#{id}")
    assign(socket, :subscribed_conversation_id, id)
  end

  defp unsubscribe_conversation(socket) do
    case socket.assigns[:subscribed_conversation_id] do
      nil ->
        socket

      id ->
        if connected?(socket), do: Phoenix.PubSub.unsubscribe(Athena.PubSub, "conversation:#{id}")

        socket
        |> set_typing(false)
        |> assign(:subscribed_conversation_id, nil)
    end
  end

  defp load_conversations(socket) do
    conversations = Messaging.list_conversations(socket.assigns.current_user)
    {direct, cohort} = Enum.split_with(conversations, &(&1.kind == :direct))

    socket
    |> stream(:direct_conversations, direct, reset: true)
    |> stream(:cohort_conversations, cohort, reset: true)
    |> assign(:has_conversations, conversations != [])
    |> assign(:has_cohort_conversations, cohort != [])
  end

  defp conversation_title(%{kind: :direct, other_participant: nil}), do: gettext("Direct message")

  defp conversation_title(%{kind: :direct, other_participant: account}),
    do: Identity.display_name(account)

  defp conversation_title(%{kind: :cohort, cohort: nil}), do: gettext("Cohort chat")
  defp conversation_title(%{kind: :cohort, cohort: cohort}), do: cohort.name

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex h-full border-t border-base-300">
      <div class={[
        "w-full sm:w-80 shrink-0 border-r border-base-300 flex-col bg-base-100",
        if(@live_action == :index, do: "flex", else: "hidden sm:flex")
      ]}>
        <.live_component
          module={AthenaWeb.MessengerLive.ConversationListComponent}
          id="conversation-list"
          direct_conversations={@streams.direct_conversations}
          cohort_conversations={@streams.cohort_conversations}
          has_conversations={@has_conversations}
          has_cohort_conversations={@has_cohort_conversations}
          current_conversation_id={@conversation && @conversation.id}
          direct_message_mode={@direct_message_mode}
          current_user={@current_user}
        />
      </div>

      <div class={[
        "flex-1 min-w-0 flex-col bg-base-200/30",
        if(@live_action == :index, do: "hidden sm:flex", else: "flex")
      ]}>
        <.live_component
          :if={@live_action == :new}
          module={AthenaWeb.MessengerLive.NewDmComponent}
          id="new-dm"
          direct_message_mode={@direct_message_mode}
          contacts_revision={@contacts_revision}
          current_user={@current_user}
        />

        <.live_component
          :if={@live_action == :show && @conversation}
          module={AthenaWeb.MessengerLive.ThreadComponent}
          id={"thread-#{@conversation.id}"}
          conversation={@conversation}
          current_user={@current_user}
          messages={@streams.messages}
          scroll_target={@scroll_target}
          window_revision={@window_revision}
          has_older?={@has_older?}
          has_newer?={@has_newer?}
          sending_allowed?={@sending_allowed?}
          typing_accounts={@typing_accounts}
          online_account_ids={@online_account_ids}
        />

        <.empty_state
          :if={@live_action == :index}
          icon="hero-chat-bubble-left-right"
          title={gettext("Select a conversation")}
          description={
            if @direct_message_mode == :disabled,
              do: gettext("Direct messaging is restricted by the administrator."),
              else: gettext("Choose a conversation from the list, or start a new one.")
          }
          class="m-auto"
        >
          <.button
            :if={@direct_message_mode != :disabled}
            variant="primary"
            class="mt-4"
            phx-click="new_conversation"
          >
            <.icon name="hero-pencil-square" class="size-4" />
            {gettext("New Message")}
          </.button>
        </.empty_state>
      </div>
    </div>
    """
  end
end
