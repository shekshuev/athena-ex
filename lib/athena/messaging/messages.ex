defmodule Athena.Messaging.Messages do
  @moduledoc """
  Internal business logic for posting, editing, deleting, and listing
  messages within a conversation.
  """

  import Ecto.Query
  alias Athena.{Identity, Media, Repo}

  alias Athena.Messaging.{
    Conversation,
    ConversationParticipant,
    Conversations,
    Message,
    MessageAttachment,
    MessageMention
  }

  @doc """
  Fetches a single message by id, regardless of conversation – callers are
  expected to verify it belongs to the conversation they think it does.
  """
  @spec get_message(String.t()) :: {:ok, Message.t()} | {:error, :not_found}
  def get_message(id) do
    case Repo.get(Message, id) do
      nil -> {:error, :not_found}
      message -> {:ok, message}
    end
  end

  @doc """
  Lists messages in a conversation, oldest-first, enriched with sender and
  mentions. Pass `before: message` to keyset-paginate backwards (load older
  messages above what's currently rendered).
  """
  @spec list_messages(Conversation.t(), keyword()) :: [Message.t()]
  def list_messages(conversation, opts \\ []) do
    limit = Keyword.get(opts, :limit, 50)
    after_message = Keyword.get(opts, :after)

    query =
      conversation_messages(conversation)
      |> maybe_before(Keyword.get(opts, :before))
      |> maybe_after(after_message)

    query =
      if after_message,
        do: order_by(query, [m], asc: m.inserted_at, asc: m.id),
        else: order_by(query, [m], desc: m.inserted_at, desc: m.id)

    messages = query |> limit(^limit) |> preload([:mentions, :attachments]) |> Repo.all()
    messages = if after_message, do: messages, else: Enum.reverse(messages)
    enrich_messages(messages)
  end

  @doc "Loads an authorized history page, optionally around a message or the first unread message."
  def message_page(user, conversation, opts \\ []) do
    if Conversations.participant?(user, conversation) do
      unread = first_unread_message(user, conversation)
      messages = page_messages(conversation, opts, unread)

      {:ok,
       %{
         messages: messages,
         has_older?: messages != [] and older_messages?(conversation, hd(messages)),
         has_newer?: messages != [] and newer_messages?(conversation, List.last(messages)),
         first_unread_id: unread && unread.id
       }}
    else
      {:error, :forbidden}
    end
  end

  defp page_messages(conversation, opts, unread) do
    cond do
      opts[:before] || opts[:after] -> list_messages(conversation, opts)
      opts[:around] -> around_message(conversation, scoped_message(conversation, opts[:around]))
      opts[:initial] -> around_message(conversation, unread)
      true -> list_messages(conversation)
    end
  end

  defp scoped_message(conversation, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Message{} = message <- Repo.get_by(Message, id: id, conversation_id: conversation.id) do
      message
    else
      _ -> nil
    end
  end

  defp around_message(conversation, nil), do: list_messages(conversation)

  defp around_message(conversation, message) do
    list_messages(conversation, before: message, limit: 20) ++
      [enrich_message(message)] ++ list_messages(conversation, after: message, limit: 29)
  end

  defp first_unread_message(user, conversation) do
    last_read_at = Conversations.get_last_read_at(user, conversation)

    query =
      conversation_messages(conversation)
      |> where([m], m.account_id != ^user.id and is_nil(m.deleted_at))

    query = if last_read_at, do: where(query, [m], m.inserted_at > ^last_read_at), else: query
    query |> order_by([m], asc: m.inserted_at, asc: m.id) |> limit(1) |> Repo.one()
  end

  defp older_messages?(conversation, message),
    do: conversation |> conversation_messages() |> maybe_before(message) |> Repo.exists?()

  defp newer_messages?(conversation, message),
    do: conversation |> conversation_messages() |> maybe_after(message) |> Repo.exists?()

  @doc "Loads a page ending at the selected message, when it belongs to the conversation."
  def list_messages_through(conversation, id) do
    case scoped_message(conversation, id) do
      nil ->
        :error

      target ->
        {:ok, list_messages(conversation, before: target, limit: 49) ++ [enrich_message(target)]}
    end
  end

  defp conversation_messages(conversation),
    do: from(m in Message, where: m.conversation_id == ^conversation.id)

  @doc """
  Posts a new message from `user` into `conversation`, provided they are a
  participant. Persists `@mention`s (from `attrs["mention_account_ids"]`),
  bumps the conversation's `last_message_at`, and broadcasts the new message to the conversation topic and an
  inbox update to every other participant.
  """
  @spec post_message(map(), Conversation.t(), map()) ::
          {:ok, Message.t()}
          | {:error,
             Ecto.Changeset.t() | :forbidden | :invalid_attachment | :direct_messages_restricted}
  def post_message(user, conversation, attrs) do
    cond do
      not Conversations.participant?(user, conversation) ->
        {:error, :forbidden}

      not Conversations.sending_allowed?(user, conversation) ->
        {:error, :direct_messages_restricted}

      true ->
        do_post_message(user, conversation, attrs)
    end
  end

  defp do_post_message(user, conversation, attrs) do
    mention_account_ids = attrs |> Map.get("mention_account_ids", []) |> List.wrap()

    result =
      Repo.transaction(fn ->
        case Media.attach_chat_files(user, Map.get(attrs, "file_ids", [])) do
          {:ok, files} -> insert_message_tx(user, conversation, attrs, mention_account_ids, files)
          {:error, reason} -> Repo.rollback(reason)
        end
      end)

    case result do
      {:ok, message} ->
        message = enrich_message(message)
        broadcast_and_notify(conversation, message, user)
        {:ok, message}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp insert_message_tx(user, conversation, attrs, mention_account_ids, files) do
    kind = if files == [], do: :text, else: :attachment

    with {:ok, message} <-
           %Message{}
           |> Message.changeset(
             %{
               conversation_id: conversation.id,
               account_id: user.id,
               body: Map.get(attrs, "body", "") || ""
             },
             kind
           )
           |> Repo.insert(),
         :ok <- insert_mentions(message, mention_account_ids),
         :ok <- touch_conversation(conversation.id, message.inserted_at) do
      insert_attachments(message, files)
      message
    else
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  defp insert_attachments(_message, []), do: :ok

  defp insert_attachments(message, files) do
    rows =
      Enum.with_index(files, fn file, position ->
        %{
          id: Ecto.UUID.generate(),
          message_id: message.id,
          file_id: file.id,
          name: file.original_name,
          size: file.size,
          position: position
        }
      end)

    Repo.insert_all(MessageAttachment, rows)
  end

  @doc "Checks whether the viewer participates in a conversation with a live attachment."
  def can_download_attachment?(user, file_id) do
    Repo.exists?(
      from a in MessageAttachment,
        join: m in assoc(a, :message),
        join: cp in ConversationParticipant,
        on: cp.conversation_id == m.conversation_id and cp.account_id == ^user.id,
        where: a.file_id == ^file_id and is_nil(m.deleted_at)
    )
  end

  @doc "Finds the latest reachable message for each file in the viewer's library."
  def attachment_sources(_user, []), do: %{}

  def attachment_sources(user, file_ids) do
    from(a in MessageAttachment,
      join: m in assoc(a, :message),
      join: cp in ConversationParticipant,
      on: cp.conversation_id == m.conversation_id and cp.account_id == ^user.id,
      where: a.file_id in ^file_ids and m.account_id == ^user.id and is_nil(m.deleted_at),
      distinct: a.file_id,
      order_by: [asc: a.file_id, desc: m.inserted_at, desc: m.id],
      select: {a.file_id, %{conversation_id: m.conversation_id, message_id: m.id}}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc "Refreshes open threads when an owner deletes a file referenced by messages."
  def notify_attachment_deleted(file_id) do
    from(a in MessageAttachment,
      join: m in assoc(a, :message),
      where: a.file_id == ^file_id and is_nil(m.deleted_at),
      distinct: true,
      select: m.conversation_id
    )
    |> Repo.all()
    |> Enum.each(fn id ->
      Phoenix.PubSub.broadcast(
        Athena.PubSub,
        "conversation:#{id}",
        {:chat_attachment_deleted, id, file_id}
      )
    end)
  end

  @doc "Returns a subquery of files still referenced by live messages."
  def live_attachment_file_ids do
    from(a in MessageAttachment,
      join: m in assoc(a, :message),
      where: is_nil(m.deleted_at),
      select: a.file_id
    )
  end

  def file_attached?(file_id) do
    live_attachment_file_ids()
    |> where([a], a.file_id == ^file_id)
    |> Repo.exists?()
  end

  @doc "Returns a subquery of files sent by the viewer for Media's paginated file list."
  def sent_attachment_file_ids(user) do
    from(a in MessageAttachment,
      join: m in assoc(a, :message),
      where: m.account_id == ^user.id and is_nil(m.deleted_at),
      select: a.file_id
    )
  end

  @doc """
  Edits `message`'s body, provided `user` is its author and it hasn't been
  deleted. Broadcasts the update to the conversation topic.
  """
  @spec edit_message(map(), Message.t(), map()) ::
          {:ok, Message.t()}
          | {:error, Ecto.Changeset.t() | :forbidden | :direct_messages_restricted}
  def edit_message(user, %Message{} = message, attrs \\ %{}) do
    with true <- own_and_not_deleted?(message, user.id),
         %Conversation{} = conversation <- Repo.get(Conversation, message.conversation_id),
         :ok <- authorize_send(user, conversation),
         {:ok, updated} <- message |> Message.edit_changeset(attrs) |> Repo.update() do
      updated = enrich_message(updated)
      broadcast(updated, :message_updated)
      {:ok, updated}
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  defp authorize_send(user, conversation) do
    if Conversations.sending_allowed?(user, conversation),
      do: :ok,
      else: {:error, :direct_messages_restricted}
  end

  @doc """
  Soft-deletes the author's message and releases any chat files no longer referenced.
  Storage deletion is queued in the same transaction.
  """
  @spec delete_message(map(), Message.t()) :: {:ok, Message.t()} | {:error, term()}
  def delete_message(user, %Message{} = message) do
    if own_and_not_deleted?(message, user.id) do
      Repo.transaction(fn -> delete_message_with_files(message) end)
      |> announce_message_deleted()
    else
      {:error, :forbidden}
    end
  end

  defp delete_message_with_files(message) do
    file_ids =
      from(a in MessageAttachment, where: a.message_id == ^message.id, select: a.file_id)
      |> Repo.all()

    with {:ok, deleted} <-
           message
           |> Ecto.Changeset.change(deleted_at: DateTime.utc_now(), body: "")
           |> Repo.update(),
         {:ok, files} <- Media.retire_unused_chat_files(message.account_id, file_ids) do
      {deleted, files, file_ids}
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp announce_message_deleted({:ok, {message, files, file_ids}}) do
    message = enrich_message(message)
    broadcast(message, :message_updated)
    Enum.each(files, &Media.announce_file_deleted/1)
    if file_ids != [], do: Media.notify_chat_files_changed(message.account_id)
    {:ok, message}
  end

  defp announce_message_deleted(error), do: error

  # -- internal --------------------------------------------------------

  defp maybe_before(query, nil), do: query

  defp maybe_before(query, %{inserted_at: time, id: id}) do
    where(query, [m], m.inserted_at < ^time or (m.inserted_at == ^time and m.id < ^id))
  end

  defp maybe_after(query, nil), do: query

  defp maybe_after(query, %{inserted_at: time, id: id}) do
    where(query, [m], m.inserted_at > ^time or (m.inserted_at == ^time and m.id > ^id))
  end

  defp own_and_not_deleted?(%Message{account_id: account_id, deleted_at: nil}, account_id),
    do: true

  defp own_and_not_deleted?(_message, _account_id), do: false

  defp insert_mentions(_message, []), do: :ok

  defp insert_mentions(message, mention_account_ids) do
    accounts_map = Identity.get_accounts_map(mention_account_ids)

    Enum.reduce_while(mention_account_ids, :ok, fn account_id, :ok ->
      insert_mention(message, account_id, Map.get(accounts_map, account_id))
    end)
  end

  defp insert_mention(_message, _account_id, nil), do: {:cont, :ok}

  defp insert_mention(message, account_id, account) do
    %MessageMention{}
    |> MessageMention.changeset(%{
      message_id: message.id,
      account_id: account_id,
      matched_text: "@" <> Identity.display_name(account)
    })
    |> Repo.insert()
    |> case do
      {:ok, _} -> {:cont, :ok}
      {:error, changeset} -> {:halt, {:error, changeset}}
    end
  end

  defp touch_conversation(conversation_id, inserted_at) do
    from(c in Conversation, where: c.id == ^conversation_id)
    |> Repo.update_all(set: [last_message_at: inserted_at])

    :ok
  end

  defp broadcast_and_notify(conversation, message, sender) do
    broadcast(message, :new_message)

    other_participant_ids =
      from(cp in ConversationParticipant,
        where: cp.conversation_id == ^conversation.id and cp.account_id != ^sender.id,
        select: cp.account_id
      )
      |> Repo.all()

    notification = %{
      conversation_id: conversation.id,
      title: notification_title(conversation, sender),
      preview: notification_preview(message),
      url: "/messenger/#{conversation.id}"
    }

    Enum.each(other_participant_ids, fn account_id ->
      Phoenix.PubSub.broadcast(
        Athena.PubSub,
        "inbox:#{account_id}",
        {:inbox_updated, conversation.id}
      )

      Phoenix.PubSub.broadcast(
        Athena.PubSub,
        "inbox:#{account_id}",
        {:new_message_notification, notification}
      )
    end)
  end

  defp notification_preview(%{body: "", attachments: [attachment | _]}), do: attachment.name
  defp notification_preview(message), do: String.slice(message.body || "", 0, 120)

  defp notification_title(%{kind: :direct}, sender), do: Identity.display_name(sender)

  defp notification_title(%{kind: :cohort, cohort: %{name: name}}, sender),
    do: "#{name} · #{Identity.display_name(sender)}"

  defp notification_title(%{kind: :cohort}, sender), do: Identity.display_name(sender)

  defp broadcast(message, event) do
    Phoenix.PubSub.broadcast(
      Athena.PubSub,
      "conversation:#{message.conversation_id}",
      {event, message}
    )
  end

  defp enrich_messages([]), do: []

  defp enrich_messages(messages) do
    account_ids = messages |> Enum.map(& &1.account_id) |> Enum.uniq()
    accounts_map = Identity.get_accounts_map(account_ids)

    files =
      messages
      |> Enum.flat_map(&Enum.map(&1.attachments, fn attachment -> attachment.file_id end))
      |> Enum.uniq()
      |> Media.chat_files_by_id()

    Enum.map(messages, fn message ->
      attachments =
        Enum.map(message.attachments, &%{&1 | file: Map.get(files, &1.file_id)})

      %{message | account: Map.get(accounts_map, message.account_id), attachments: attachments}
    end)
  end

  defp enrich_message(message) do
    message = Repo.preload(message, [:mentions, :attachments], force: true)
    [enriched] = enrich_messages([message])
    enriched
  end
end
