defmodule AthenaWeb.MessengerLive.ComposerComponent do
  @moduledoc """
  The message input: enforces the character limit (mirrored from
  `Athena.Messaging.Message.max_length/0`), reports typing activity, offers `@mention` autocomplete in cohort chats, and posts the
  message on submit.

  Enter sends the message; Shift+Enter inserts a newline (handled by the
  `ComposerKeydown` JS hook, which also drives the mention dropdown's
  keyboard navigation so Enter never races between "pick this suggestion"
  and "send the raw @partial text").

  Mention detection only looks at the end of the current text (no
  caret-position tracking) – an accepted v1 simplification.
  """
  use AthenaWeb, :live_component

  alias Athena.{Identity, Media, Messaging, SystemSettings}
  alias Athena.Messaging.Message

  @picker_page_size 8
  @mention_regex ~r/@([\p{L}\p{N}_]*)$/u

  @impl true
  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(assigns)
     |> assign_new(:body, fn -> "" end)
     |> assign_new(:attachment_limit, &SystemSettings.chat_attachment_limit_bytes/0)
     |> assign_new(:remaining, fn -> remaining(assigns.current_user) end)
     |> assign_new(:picked_files, fn -> [] end)
     |> assign_new(:staged_files, fn -> [] end)
     |> assign_new(:picker, fn -> nil end)
     |> assign_new(:mention_suggestions, fn -> [] end)
     |> assign_new(:highlighted_mention_index, fn -> 0 end)
     |> assign_new(:selected_mentions, fn -> [] end)
     |> assign_new(:participants, fn -> load_participants(assigns.conversation) end)
     |> configure_attachments()}
  end

  defp configure_attachments(socket) do
    if get_in(socket.assigns, [:uploads, :chat_files]) do
      socket
    else
      allow_upload(socket, :chat_files,
        accept: Media.Config.upload_settings("attachment").accept,
        auto_upload: true,
        max_entries: Media.chat_attachment_count_limit(),
        max_file_size: socket.assigns.attachment_limit
      )
    end
  end

  @impl true
  def handle_event("typing", %{"_target" => ["chat_files"]}, socket),
    do: {:noreply, refresh_remaining(socket)}

  def handle_event("typing", %{"body" => body}, socket) do
    report_typing(socket, String.trim(body) != "")

    {:noreply,
     socket
     |> assign(:body, body)
     |> update_mention_suggestions(body)}
  end

  def handle_event("typing", _params, socket), do: {:noreply, socket}

  def handle_event("pick_mention", %{"account_id" => account_id}, socket) do
    {:noreply, pick_mention(socket, account_id)}
  end

  def handle_event("move_highlight", %{"direction" => direction}, socket) do
    count = length(socket.assigns.mention_suggestions)

    if count == 0 do
      {:noreply, socket}
    else
      delta = if direction == "down", do: 1, else: -1
      new_index = Integer.mod(socket.assigns.highlighted_mention_index + delta, count)
      {:noreply, assign(socket, :highlighted_mention_index, new_index)}
    end
  end

  def handle_event("select_highlighted_mention", _params, socket) do
    case Enum.at(socket.assigns.mention_suggestions, socket.assigns.highlighted_mention_index) do
      nil -> {:noreply, socket}
      account -> {:noreply, pick_mention(socket, account.id)}
    end
  end

  def handle_event("refresh_attachment_quota", _params, socket),
    do: {:noreply, refresh_remaining(socket)}

  def handle_event("open_file_picker", _params, socket) do
    {:noreply, load_picker(socket, "", 1)}
  end

  def handle_event("close_file_picker", _params, socket),
    do: {:noreply, assign(socket, :picker, nil)}

  def handle_event("search_files", %{"search" => search}, socket),
    do: {:noreply, load_picker(socket, search, 1)}

  def handle_event(
        "page_files",
        %{"direction" => direction},
        %{assigns: %{picker: picker}} = socket
      )
      when not is_nil(picker) and direction in ["previous", "next"] do
    page = picker.meta.current_page + if(direction == "next", do: 1, else: -1)
    {:noreply, load_picker(socket, picker.search, max(page, 1))}
  end

  def handle_event("pick_file", %{"id" => id}, socket) do
    user = socket.assigns.current_user

    with true <- attachment_count(socket.assigns) < Media.chat_attachment_count_limit(),
         %{id: file_id} = file <- Media.get_attachable_file(user, id),
         false <- Enum.any?(socket.assigns.picked_files, &(&1.id == file_id)) do
      {:noreply, update(socket, :picked_files, &(&1 ++ [file]))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("remove_upload", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :chat_files, ref)}

  def handle_event("remove_picked_file", %{"id" => id}, socket),
    do: {:noreply, update(socket, :picked_files, &Enum.reject(&1, fn file -> file.id == id end))}

  def handle_event("remove_staged_file", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.staged_files, &(&1.id == id)) do
      nil ->
        {:noreply, socket}

      file ->
        Media.discard_chat_upload(socket.assigns.current_user.id, file.id)

        {:noreply,
         socket
         |> update(:staged_files, &List.delete(&1, file))
         |> refresh_remaining()}
    end
  end

  def handle_event("send", %{"body" => body}, socket) do
    socket = socket |> assign(:body, body) |> refresh_remaining()
    trimmed = String.trim(body)
    {_, in_progress} = uploaded_entries(socket, :chat_files)

    cond do
      trimmed == "" and attachment_count(socket.assigns) == 0 ->
        {:noreply, socket}

      in_progress != [] or invalid_uploads?(socket.assigns.uploads.chat_files) ->
        {:noreply, socket}

      attachment_count(socket.assigns) > Media.chat_attachment_count_limit() ->
        {:noreply, put_flash(socket, :error, gettext("Too many attachments."))}

      new_upload_bytes(socket.assigns) > socket.assigns.remaining ->
        {:noreply, put_flash(socket, :error, gettext("Not enough storage space remaining"))}

      String.length(trimmed) > Message.max_length() ->
        {:noreply, put_flash(socket, :error, gettext("Could not send the message."))}

      true ->
        {:noreply, stage_and_send(socket, trimmed)}
    end
  end

  defp stage_and_send(socket, body) do
    user = socket.assigns.current_user

    results =
      consume_uploaded_entries(socket, :chat_files, fn %{path: path}, entry ->
        case Media.store_chat_upload(user, path, entry.client_name) do
          {:ok, file} -> {:ok, {:ok, file}}
          {:error, reason} -> {:postpone, {:error, reason}}
        end
      end)

    files = for {:ok, file} <- results, do: file

    socket =
      socket
      |> update(:staged_files, &(&1 ++ files))
      |> refresh_remaining()

    case Enum.find(results, &match?({:error, _}, &1)) do
      {:error, :quota_exceeded} ->
        put_flash(socket, :error, gettext("Not enough storage space remaining"))

      {:error, _reason} ->
        put_flash(socket, :error, gettext("Attachment upload failed. Try again."))

      nil ->
        post(socket, body)
    end
  end

  defp post(socket, body) do
    %{current_user: user, conversation: conversation} = socket.assigns

    mention_ids =
      socket.assigns.selected_mentions
      |> Enum.filter(fn {_id, text} -> String.contains?(body, text) end)
      |> Enum.map(&elem(&1, 0))

    file_ids = Enum.map(socket.assigns.staged_files ++ socket.assigns.picked_files, & &1.id)

    case Messaging.post_message(user, conversation, %{
           "body" => body,
           "mention_account_ids" => mention_ids,
           "file_ids" => file_ids
         }) do
      {:ok, _message} ->
        report_typing(socket, false)

        assign(socket,
          body: "",
          mention_suggestions: [],
          selected_mentions: [],
          picked_files: [],
          staged_files: []
        )

      {:error, :direct_messages_restricted} ->
        put_flash(socket, :error, gettext("Direct messaging is restricted by the administrator."))

      {:error, :group_messages_restricted} ->
        put_flash(
          socket,
          :error,
          gettext("You can read messages in this chat. Sending is restricted by its settings.")
        )

      {:error, :invalid_attachment} ->
        put_flash(
          socket,
          :error,
          gettext("An attachment is unavailable. Remove it and try again.")
        )

      {:error, _reason} ->
        put_flash(socket, :error, gettext("Could not send the message."))
    end
  end

  defp load_picker(socket, search, page) do
    params = %{
      "page" => page,
      "page_size" => @picker_page_size,
      "filters" => [%{"field" => "original_name", "op" => "ilike_and", "value" => search}]
    }

    case Media.list_attachable_files(socket.assigns.current_user, params) do
      {:ok, {files, meta}} -> assign(socket, :picker, %{files: files, meta: meta, search: search})
      {:error, _} -> socket
    end
  end

  defp refresh_remaining(socket),
    do: assign(socket, :remaining, remaining(socket.assigns.current_user))

  defp remaining(user) do
    %{limit: limit, used: used} = Media.get_usage(user.id, user.role_id)
    max(limit - used, 0)
  end

  defp attachment_count(assigns) do
    length(assigns.uploads.chat_files.entries) + length(assigns.picked_files) +
      length(assigns.staged_files)
  end

  defp new_upload_bytes(assigns),
    do: Enum.sum_by(assigns.uploads.chat_files.entries, & &1.client_size)

  defp invalid_uploads?(upload) do
    upload_errors(upload) != [] or Enum.any?(upload.entries, &(upload_errors(upload, &1) != []))
  end

  defp upload_error(:too_large), do: gettext("File is too large")
  defp upload_error(:not_accepted), do: gettext("Unacceptable file type")
  defp upload_error(:too_many_files), do: gettext("Too many attachments.")
  defp upload_error(_), do: gettext("Upload error")

  defp load_participants(%{kind: :cohort} = conversation),
    do: Messaging.list_participant_accounts(conversation)

  defp load_participants(_conversation), do: []

  defp pick_mention(socket, account_id) do
    case Enum.find(socket.assigns.participants, &(&1.id == account_id)) do
      nil ->
        socket

      account ->
        name = Identity.display_name(account)
        new_body = Regex.replace(@mention_regex, socket.assigns.body, "@" <> name <> " ")

        socket
        |> assign(:body, new_body)
        |> assign(:mention_suggestions, [])
        |> assign(:highlighted_mention_index, 0)
        |> update(:selected_mentions, &[{account_id, "@" <> name} | &1])
    end
  end

  defp update_mention_suggestions(socket, body) do
    if socket.assigns.conversation.kind == :cohort do
      case mention_query(body) do
        nil ->
          assign(socket, :mention_suggestions, [])

        query ->
          suggestions =
            socket.assigns.participants
            |> Enum.reject(&(&1.id == socket.assigns.current_user.id))
            |> Enum.filter(&matches_query?(&1, query))
            |> Enum.take(5)

          socket
          |> assign(:mention_suggestions, suggestions)
          |> assign(:highlighted_mention_index, 0)
      end
    else
      socket
    end
  end

  defp mention_query(body) do
    case Regex.run(@mention_regex, body) do
      [_, query] -> query
      _ -> nil
    end
  end

  defp matches_query?(_account, ""), do: true

  defp matches_query?(account, query) do
    query = String.downcase(query)

    String.contains?(String.downcase(Identity.display_name(account)), query) or
      String.contains?(String.downcase(account.login), query)
  end

  defp report_typing(socket, typing?) do
    send(self(), {__MODULE__, :typing, socket.assigns.conversation.id, typing?})
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={"#{@id}-wrapper"}>
      <form
        phx-change="typing"
        phx-submit="send"
        phx-target={@myself}
        phx-drop-target={@uploads.chat_files.ref}
        id={@id}
      >
        <.attachment_drafts {assigns} />
        <div class="flex items-end gap-2">
          <div class="flex min-w-0 flex-1 items-end gap-2">
            <label
              class="btn btn-ghost btn-square relative size-10 shrink-0"
              title={gettext("Attach files")}
            >
              <.icon name="hero-paper-clip" class="size-5" />
              <.live_file_input
                upload={@uploads.chat_files}
                aria-label={gettext("Attach files")}
                class="absolute inset-0 size-full cursor-pointer opacity-0 focus-visible:opacity-20"
              />
            </label>
            <button
              type="button"
              class="btn btn-ghost btn-square size-10 shrink-0"
              phx-click="open_file_picker"
              phx-target={@myself}
              aria-label={gettext("Choose from My Files")}
              title={gettext("Choose from My Files")}
            >
              <.icon name="hero-folder-open" class="size-5" />
            </button>
            <div class="relative min-w-0 flex-1">
              <ul
                :if={@mention_suggestions != []}
                class="absolute bottom-full mb-1 left-0 z-10 w-full max-w-xs bg-base-100 border border-base-300 rounded-box shadow-lg max-h-48 overflow-y-auto"
              >
                <li :for={{account, index} <- Enum.with_index(@mention_suggestions)}>
                  <button
                    type="button"
                    class={[
                      "w-full text-left px-3 py-2 text-sm flex items-center justify-between gap-2",
                      if(index == @highlighted_mention_index,
                        do: "bg-base-200",
                        else: "hover:bg-base-200"
                      )
                    ]}
                    phx-click="pick_mention"
                    phx-value-account_id={account.id}
                    phx-target={@myself}
                  >
                    <span class="font-bold">{Identity.display_name(account)}</span>
                    <span class="text-base-content/50">@{account.login}</span>
                  </button>
                </li>
              </ul>

              <textarea
                name="body"
                id={"#{@id}-input"}
                rows="1"
                phx-hook="ComposerKeydown"
                phx-target={@myself}
                data-suggestions-open={to_string(@mention_suggestions != [])}
                class="textarea textarea-bordered w-full resize-none"
                placeholder={
                  gettext("Write a message... (Enter to send, Shift+Enter for a new line)")
                }
                maxlength={Message.max_length()}
                phx-debounce="300"
              >{@body}</textarea>
              <div class={[
                "text-right text-xs mt-0.5",
                String.length(@body) >= Message.max_length() && "text-error",
                String.length(@body) < Message.max_length() && "text-base-content/40"
              ]}>
                {String.length(@body)}/{Message.max_length()}
              </div>
            </div>
          </div>
          <button
            type="submit"
            class="btn btn-primary btn-square shrink-0 phx-submit-loading:opacity-60"
            aria-label={gettext("Send message")}
            phx-disable-with="…"
            disabled={
              (String.trim(@body) == "" and attachment_count(assigns) == 0) or
                Enum.any?(@uploads.chat_files.entries, &(!&1.done?)) or
                invalid_uploads?(@uploads.chat_files) or
                new_upload_bytes(assigns) > @remaining or
                attachment_count(assigns) > Media.chat_attachment_count_limit()
            }
          >
            <.icon name="hero-paper-airplane" class="size-5" />
          </button>
        </div>
      </form>

      <.file_picker
        :if={@picker}
        id={@id}
        picker={@picker}
        myself={@myself}
        picked_files={@picked_files}
      />
    </div>
    """
  end

  defp attachment_drafts(assigns) do
    ~H"""
    <div :if={attachment_count(assigns) > 0} class="mb-2 space-y-1">
      <.draft_row
        :for={entry <- @uploads.chat_files.entries}
        name={entry.client_name}
        size={entry.client_size}
        progress={entry.progress}
        errors={upload_errors(@uploads.chat_files, entry)}
        remove={JS.push("remove_upload", target: @myself, value: %{ref: entry.ref})}
      />
      <.draft_row
        :for={file <- @picked_files}
        name={file.original_name}
        size={file.size}
        remove={JS.push("remove_picked_file", target: @myself, value: %{id: file.id})}
      />
      <.draft_row
        :for={file <- @staged_files}
        name={file.original_name}
        size={file.size}
        remove={JS.push("remove_staged_file", target: @myself, value: %{id: file.id})}
      />
      <p :for={err <- upload_errors(@uploads.chat_files)} class="text-sm text-error">
        {upload_error(err)}
      </p>
      <p
        :if={attachment_count(assigns) > Media.chat_attachment_count_limit()}
        class="text-sm text-error"
      >
        {gettext("Too many attachments.")}
      </p>
      <p class={[
        "text-xs",
        if(new_upload_bytes(assigns) > @remaining, do: "text-error", else: "text-base-content/60")
      ]}>
        {gettext("%{remaining} remaining", remaining: Media.format_bytes(@remaining))} · {gettext(
          "%{size} per attachment",
          size: Media.format_bytes(@attachment_limit)
        )}
        <.link href={~p"/files?tab=chat"} target="_blank" rel="noopener" class="link">
          {gettext("Manage files")}
        </.link>
      </p>
    </div>
    """
  end

  attr :name, :string, required: true
  attr :size, :integer, required: true
  attr :progress, :integer, default: 100
  attr :errors, :list, default: []
  attr :remove, JS, required: true

  defp draft_row(assigns) do
    ~H"""
    <div class="flex items-center gap-2 rounded-lg bg-base-200 px-2 py-1 text-sm">
      <.icon name="hero-paper-clip" class="size-4 shrink-0" />
      <div class="min-w-0 flex-1">
        <p class="truncate" title={@name}>{@name}</p>
        <p class="text-xs text-base-content/60">{Media.format_bytes(@size)}</p>
        <p :for={err <- @errors} class="text-xs text-error">{upload_error(err)}</p>
      </div>
      <progress
        :if={@progress < 100 and @errors == []}
        class="progress progress-primary w-16"
        value={@progress}
        max="100"
        aria-label={gettext("Uploading...")}
      />
      <.icon_button phx-click={@remove} icon="hero-x-mark" label={gettext("Remove attachment")} />
    </div>
    """
  end

  defp file_picker(assigns) do
    ~H"""
    <.modal
      id={"#{@id}-file-picker"}
      show={true}
      title={gettext("Choose from My Files")}
      on_cancel={JS.push("close_file_picker", target: @myself)}
    >
      <.form
        for={%{}}
        id={"#{@id}-file-search"}
        phx-change="search_files"
        phx-submit="search_files"
        phx-target={@myself}
        class="mt-3"
      >
        <.input
          name="search"
          value={@picker.search}
          placeholder={gettext("Search files...")}
          phx-debounce="300"
        />
      </.form>
      <div class="divide-y divide-base-200">
        <button
          :for={file <- @picker.files}
          type="button"
          class="flex w-full items-center gap-2 px-2 py-2 text-left enabled:hover:bg-base-200 disabled:opacity-50"
          disabled={Enum.any?(@picked_files, &(&1.id == file.id))}
          phx-click="pick_file"
          phx-value-id={file.id}
          phx-target={@myself}
        >
          <.file_type_icon mime_type={file.mime_type} class="size-5 shrink-0" />
          <span class="min-w-0 flex-1 truncate">{file.original_name}</span>
          <span class="shrink-0 text-xs text-base-content/60">{Media.format_bytes(file.size)}</span>
        </button>
        <p :if={@picker.files == []} class="py-2 text-sm text-base-content/60">
          {gettext("No files yet")}
        </p>
      </div>
      <div class="mt-4 flex justify-end gap-2">
        <.icon_button
          phx-click="page_files"
          phx-value-direction="previous"
          phx-target={@myself}
          disabled={!@picker.meta.has_previous_page?}
          icon="hero-chevron-left"
          label={gettext("Previous")}
        />
        <.icon_button
          phx-click="page_files"
          phx-value-direction="next"
          phx-target={@myself}
          disabled={!@picker.meta.has_next_page?}
          icon="hero-chevron-right"
          label={gettext("Next")}
        />
        <.button phx-click="close_file_picker" phx-target={@myself} variant="primary">
          {gettext("Done")}
        </.button>
      </div>
    </.modal>
    """
  end
end
