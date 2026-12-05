defmodule AthenaWeb.MessengerLive.MessageComponent do
  @moduledoc """
  Renders a single message bubble: own vs. others' styling, "(edited)" and
  "message deleted" states, and `@mention` highlighting. A plain function
  component (no state of its own) embedded by `ThreadComponent`.
  """
  use AthenaWeb, :html
  alias Phoenix.LiveView.JS

  alias Athena.{Identity, Media}

  attr :message, :map, required: true
  attr :own, :boolean, required: true
  attr :read, :boolean, required: true
  attr :myself, :any, default: nil

  @doc """
  Renders one message row. The edit/view toggle is deliberately pure
  client-side `Phoenix.LiveView.JS` (both blocks are always in the DOM;
  only visibility is toggled) rather than a server-tracked "editing?"
  assign – this row lives inside a `phx-update="stream"` container, and
  stream items are only patched by explicit `stream_insert/3` calls, never
  by an ordinary reassign, so a server-driven toggle would silently not
  re-render here.
  """
  def message_bubble(assigns) do
    ~H"""
    <div
      class={["chat group", if(@own, do: "chat-end", else: "chat-start")]}
      data-incoming-id={if(!@own && !@message.deleted_at, do: @message.id)}
      data-sent-at={DateTime.to_iso8601(@message.inserted_at)}
    >
      <.link
        :if={@message.account}
        navigate={~p"/profile/#{@message.account_id}"}
        class="chat-image"
      >
        <.avatar
          src={@message.account.profile && @message.account.profile.avatar_url}
          initials={initials(@message.account.login)}
          size="w-7"
          text_size="text-[10px]"
        />
      </.link>

      <.link
        :if={@message.account}
        navigate={~p"/profile/#{@message.account_id}"}
        class="chat-header text-xs font-semibold text-base-content/70 hover:text-primary"
      >
        {Identity.display_name(@message.account)}
      </.link>

      <div
        id={"msg-edit-#{@message.id}"}
        class="chat-bubble hidden min-w-0 bg-base-100 text-base-content border border-primary"
      >
        <.form for={%{}} phx-submit={save_edit(@message.id, @myself)} phx-value-id={@message.id}>
          <textarea
            name="body"
            class="textarea textarea-ghost w-full p-0 min-h-[2.5rem] focus:outline-none"
            maxlength={Athena.Messaging.Message.max_length()}
          >{@message.body}</textarea>
          <div class="flex justify-end gap-2 mt-1">
            <button
              type="button"
              class="btn btn-ghost btn-xs"
              phx-click={hide_edit(@message.id)}
            >
              {gettext("Cancel")}
            </button>
            <button type="submit" class="btn btn-primary btn-xs">{gettext("Save")}</button>
          </div>
        </.form>
      </div>

      <div
        id={"msg-view-#{@message.id}"}
        class={[
          "chat-bubble min-w-0",
          if(@own, do: "chat-bubble-primary", else: "bg-base-100 text-base-content")
        ]}
      >
        <p :if={@message.deleted_at} class="italic opacity-60 text-sm">
          {gettext("This message was deleted")}
        </p>
        <p
          :if={!@message.deleted_at && @message.body != ""}
          class="whitespace-pre-wrap wrap-anywhere text-sm"
        >
          {highlighted_body(@message)}
        </p>
        <div :if={!@message.deleted_at && @message.attachments != []} class="my-1 space-y-1">
          <div
            :for={attachment <- @message.attachments}
            id={"message-attachment-#{attachment.id}"}
            class={attachment.file && "rounded-md border border-current/20"}
          >
            <.link
              :if={attachment.file}
              href={~p"/media/#{String.split(attachment.file.key, "/")}"}
              target="_blank"
              rel="noopener"
              class="flex items-center gap-2 rounded-md px-2 py-1.5 hover:bg-current/5"
            >
              <.file_type_icon mime_type={attachment.file.mime_type} class="size-5 shrink-0" />
              <span class="min-w-0 flex-1">
                <span class="block break-all text-sm font-medium">{attachment.name}</span>
                <span class="block text-xs opacity-70">{Media.format_bytes(attachment.size)}</span>
              </span>
              <.icon name="hero-arrow-down-tray" class="size-4 shrink-0" />
            </.link>
            <p :if={!attachment.file} class="text-sm italic opacity-70">
              {gettext("Attachment deleted")}
            </p>
          </div>
        </div>
      </div>

      <div class="chat-footer flex items-center gap-2 text-[11px] text-base-content/60">
        <time datetime={DateTime.to_iso8601(@message.inserted_at)}>
          {TimeZones.format(@message.inserted_at, "%d.%m.%Y %H:%M")}
        </time>
        <span
          :if={@own && !@message.deleted_at}
          id={"receipt-#{@message.id}"}
          data-status={if(@read, do: "read", else: "sent")}
          role="img"
          aria-label={if(@read, do: gettext("Read"), else: gettext("Sent"))}
          title={if(@read, do: gettext("Read"), else: gettext("Sent"))}
          class={["inline-flex items-center", @read && "text-info"]}
        >
          <.icon name="hero-check" class="size-3.5" />
          <.icon :if={@read} name="hero-check" class="size-3.5 -ml-2" />
        </span>
        <span
          :if={@message.edited_at && !@message.deleted_at}
          class="text-[11px] text-base-content/40 italic"
        >
          {gettext("(edited)")}
        </span>
        <span
          :if={@own && !@message.deleted_at}
          id={"msg-actions-#{@message.id}"}
          class="flex items-center gap-1 opacity-100 sm:opacity-0 group-hover:opacity-100 group-focus-within:opacity-100"
        >
          <button
            type="button"
            class="text-[11px] text-base-content/50 hover:text-primary"
            data-edit-message
            phx-click={show_edit(@message.id)}
          >
            {gettext("Edit")}
          </button>
          <button
            type="button"
            class="text-[11px] text-base-content/50 hover:text-error"
            phx-click="delete_message"
            phx-value-id={@message.id}
            phx-target={@myself}
            data-confirm={delete_confirmation(@message)}
          >
            {gettext("Delete")}
          </button>
        </span>
      </div>
    </div>
    """
  end

  defp delete_confirmation(%{attachments: []}), do: gettext("Delete this message?")

  defp delete_confirmation(_message) do
    gettext(
      "Delete this message? Files uploaded to chat will also be deleted if they are no longer used."
    )
  end

  defp save_edit(id, myself) do
    %JS{}
    |> JS.push("save_edit", target: myself)
    |> JS.hide(to: "#msg-edit-#{id}")
    |> JS.show(to: "#msg-view-#{id}")
    |> JS.show(to: "#msg-actions-#{id}", display: "flex")
  end

  defp show_edit(id) do
    %JS{}
    |> JS.hide(to: "#msg-view-#{id}")
    |> JS.hide(to: "#msg-actions-#{id}")
    |> JS.show(to: "#msg-edit-#{id}")
    |> JS.focus(to: "#msg-edit-#{id} textarea")
  end

  defp hide_edit(id) do
    %JS{}
    |> JS.hide(to: "#msg-edit-#{id}")
    |> JS.show(to: "#msg-view-#{id}")
  end

  defp highlighted_body(%{mentions: mentions, body: body})
       when is_list(mentions) and mentions != [] do
    matched_texts =
      mentions
      |> Enum.map(& &1.matched_text)
      |> Enum.uniq()
      |> Enum.sort_by(&(-String.length(&1)))

    pattern =
      matched_texts
      |> Enum.map_join("|", &Regex.escape/1)
      |> then(&"(#{&1})")
      |> Regex.compile!()

    body
    |> String.split(pattern, include_captures: true)
    |> Enum.map(fn
      chunk ->
        if chunk in matched_texts do
          Phoenix.HTML.raw(
            "<mark class=\"bg-primary/20 text-primary rounded px-0.5\">#{Phoenix.HTML.html_escape(chunk) |> Phoenix.HTML.safe_to_string()}</mark>"
          )
        else
          chunk
        end
    end)
  end

  defp highlighted_body(%{body: body}), do: body

  defp initials(nil), do: "?"
  defp initials(login) when is_binary(login), do: login |> String.slice(0, 2) |> String.upcase()
end
