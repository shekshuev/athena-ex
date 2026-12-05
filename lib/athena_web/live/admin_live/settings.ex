defmodule AthenaWeb.AdminLive.Settings do
  use AthenaWeb, :live_view

  alias Athena.{Identity, SystemSettings}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user

    case SystemSettings.forms(user) do
      {:ok, forms} ->
        {:ok,
         assign(socket,
           page_title: gettext("System Settings"),
           direct_message_form: to_form(forms.direct_message_mode, as: :setting),
           locale_form: to_form(forms.default_locale, as: :setting),
           quota_form: to_form(forms.default_file_quota_mib, as: :setting),
           chat_attachment_form: to_form(forms.chat_attachment_limit_mib, as: :setting),
           can_update?: Identity.can?(user, "settings.update")
         )}

      {:error, :forbidden} ->
        {:ok, deny_access(socket)}
    end
  end

  @impl true
  def handle_event("save_locale", %{"setting" => attrs}, socket) do
    save_setting(socket, :default_locale, :locale_form, attrs)
  end

  def handle_event("save_quota", %{"setting" => attrs}, socket) do
    save_setting(socket, :default_file_quota_mib, :quota_form, attrs)
  end

  def handle_event("save_chat_attachment_limit", %{"setting" => attrs}, socket) do
    save_setting(socket, :chat_attachment_limit_mib, :chat_attachment_form, attrs)
  end

  def handle_event("save_direct_message_mode", %{"setting" => attrs}, socket) do
    save_setting(socket, :direct_message_mode, :direct_message_form, attrs)
  end

  defp save_setting(socket, field, form, attrs) do
    case SystemSettings.update(socket.assigns.current_user, field, attrs) do
      {:ok, setting} ->
        {:noreply,
         socket
         |> assign(form, to_form(Ecto.Changeset.change(setting), as: :setting))
         |> put_flash(:info, gettext("System setting saved."))}

      {:error, :forbidden} ->
        {:noreply, deny_access(socket)}

      {:error, changeset} ->
        {:noreply, assign(socket, form, to_form(changeset, as: :setting))}
    end
  end

  defp deny_access(socket) do
    socket
    |> put_flash(:error, gettext("You do not have permission to manage system settings."))
    |> redirect(to: ~p"/")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-2xl space-y-6 p-4">
      <.header>{gettext("System Settings")}</.header>

      <.form for={@locale_form} id="default-locale-form" phx-submit="save_locale" class="space-y-3">
        <.input
          field={@locale_form[:default_locale]}
          type="select"
          label={gettext("Default interface language")}
          options={[{"English", "en"}, {"Русский", "ru"}]}
          disabled={!@can_update?}
        />
        <p class="text-sm text-base-content/70">
          {gettext("Applies to users who have not selected a language.")}
        </p>
        <.button :if={@can_update?} type="submit" variant="primary">{gettext("Save")}</.button>
      </.form>

      <.form for={@quota_form} id="default-file-quota-form" phx-submit="save_quota" class="space-y-3">
        <.input
          field={@quota_form[:default_file_quota_mib]}
          type="number"
          label={gettext("Default personal file quota (MiB)")}
          min="0"
          step="1"
          disabled={!@can_update?}
        />
        <p class="text-sm text-base-content/70">
          {gettext("Applies to accounts whose role has no custom file quota.")}
        </p>
        <.button :if={@can_update?} type="submit" variant="primary">{gettext("Save")}</.button>
      </.form>
      <.form
        for={@direct_message_form}
        id="direct-message-mode-form"
        phx-submit="save_direct_message_mode"
        class="space-y-3"
      >
        <.input
          field={@direct_message_form[:direct_message_mode]}
          type="select"
          label={gettext("Direct messages")}
          options={[
            {gettext("Everyone"), :open},
            {gettext("Within learning groups"), :learning},
            {gettext("Between students and their instructors"), :instructors},
            {gettext("Disabled"), :disabled}
          ]}
          disabled={!@can_update?}
        />
        <p class="text-sm text-base-content/70">
          {gettext(
            "Controls who can send direct messages. Disabling the messenger also blocks access to group chats."
          )}
        </p>
        <.button :if={@can_update?} type="submit" variant="primary">{gettext("Save")}</.button>
      </.form>
      <.form
        for={@chat_attachment_form}
        id="chat-attachment-limit-form"
        phx-submit="save_chat_attachment_limit"
        class="space-y-3"
      >
        <.input
          field={@chat_attachment_form[:chat_attachment_limit_mib]}
          type="number"
          label={gettext("Maximum chat attachment size (MiB)")}
          min="1"
          max="50"
          step="1"
          disabled={!@can_update?}
        />
        <.button :if={@can_update?} type="submit" variant="primary">{gettext("Save")}</.button>
      </.form>
    </div>
    """
  end
end
