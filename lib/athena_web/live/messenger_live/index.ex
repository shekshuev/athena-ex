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

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Learning.subscribe_to_messaging_contact_updates()

    socket =
      socket
      |> assign(:conversation, nil)
      |> assign(:direct_message_mode, SystemSettings.direct_message_mode())
      |> assign(:sending_allowed?, false)
      |> assign(:contacts_revision, 0)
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

        last_read_at = Messaging.get_last_read_at(user, conversation)
        {messages, message_target} = messages_for_view(conversation, params["message"])
        read_by_all_at = Messaging.read_by_all_at(user, conversation)
        items = Enum.map(messages, &message_item(&1, user.id, read_by_all_at))
        items = divider_items(items, last_read_at, user.id)

        socket
        |> assign(:typing_accounts, typing_accounts(conversation.id, user.id))
        |> assign(:read_by_all_at, read_by_all_at)
        |> assign(:sent_items, Map.new(Enum.filter(items, & &1.own?), &{&1.id, &1}))
        |> assign(
          :attachment_messages,
          Map.new(Enum.filter(messages, &(&1.attachments != [])), &{&1.id, &1})
        )
        |> assign(:deleted_attachment_file_ids, deleted_attachment_file_ids(messages))
        |> assign(
          :scroll_target,
          message_target ||
            if(Enum.any?(items, &(&1.id == "read-divider")), do: "read-divider", else: "bottom")
        )
        |> assign(:page_title, conversation_title(conversation))
        |> stream(:messages, items, reset: true)

      {:error, :not_found} ->
        socket
        |> put_flash(:error, gettext("Conversation not found."))
        |> push_navigate(to: ~p"/messenger")
    end
  end

  defp messages_for_view(conversation, nil), do: {Messaging.list_messages(conversation), nil}

  defp messages_for_view(conversation, message_id) do
    messages = Messaging.list_messages(conversation)
    target = "msg-view-#{message_id}"

    if Enum.any?(messages, &(&1.id == message_id)) do
      {messages, target}
    else
      case Messaging.list_messages_through(conversation, message_id) do
        {:ok, history} -> {history, target}
        :error -> {messages, nil}
      end
    end
  end

  defp divider_items(items, last_read_at, user_id) do
    index =
      Enum.find_index(items, fn %{message: message} ->
        message.account_id != user_id and is_nil(message.deleted_at) and
          (is_nil(last_read_at) or DateTime.compare(message.inserted_at, last_read_at) == :gt)
      end)

    case index do
      nil -> items
      idx -> List.insert_at(items, idx, %{id: "read-divider", own?: false})
    end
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

  @impl true
  def handle_info(:messaging_contacts_changed, %{assigns: %{direct_message_mode: mode}} = socket)
      when mode in [:learning, :instructors] do
    socket =
      socket
      |> update(:contacts_revision, &(&1 + 1))
      |> assign_sending_allowed()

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
      socket
      |> put_message(message)
      |> push_event("scroll_thread", %{conversation_id: message.conversation_id, to: "bottom"})
    else
      socket
    end
  end

  defp maybe_update_message(socket, message) do
    if current_conversation?(socket, message.conversation_id) do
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

    socket =
      if item.own?, do: update(socket, :sent_items, &Map.put(&1, item.id, item)), else: socket

    socket =
      if message.attachments != [] do
        update(socket, :attachment_messages, &Map.put(&1, message.id, message))
      else
        socket
      end

    stream_insert(socket, :messages, item)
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
