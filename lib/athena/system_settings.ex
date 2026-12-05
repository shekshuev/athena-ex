defmodule Athena.SystemSettings do
  @moduledoc "Installation-wide settings managed from the administration panel."

  alias Athena.{Audit, Identity, Repo}
  alias Athena.SystemSettings.Setting

  @id 1
  @default_file_quota_mib 100
  @default_chat_attachment_limit_mib 20
  @mib 1024 * 1024

  def direct_message_mode, do: get_settings().direct_message_mode
  def messenger_enabled?, do: direct_message_mode() != :disabled
  def default_locale, do: get_settings().default_locale
  def default_file_quota_bytes, do: get_settings().default_file_quota_mib * @mib
  def chat_attachment_limit_bytes, do: get_settings().chat_attachment_limit_mib * @mib

  @doc "Returns changesets for the current effective settings."
  def forms(user) do
    if Identity.can?(user, "settings.read") do
      setting = get_settings()

      {:ok,
       %{
         direct_message_mode: Setting.changeset(setting, :direct_message_mode, %{}),
         default_locale: Setting.changeset(setting, :default_locale, %{}),
         default_file_quota_mib: Setting.changeset(setting, :default_file_quota_mib, %{}),
         chat_attachment_limit_mib: Setting.changeset(setting, :chat_attachment_limit_mib, %{})
       }}
    else
      {:error, :forbidden}
    end
  end

  @doc "Validates and saves a single setting without overwriting other settings."
  def update(user, field, attrs) do
    if Identity.can?(user, "settings.read") and Identity.can?(user, "settings.update") do
      %Setting{id: @id}
      |> Setting.changeset(field, attrs)
      |> Repo.insert(on_conflict: {:replace, [field, :updated_at]}, conflict_target: :id)
      |> Audit.on_ok("system_settings.updated", fn setting ->
        [by: user.id, setting: field, value: Map.fetch!(setting, field)]
      end)
      |> notify_change(field)
    else
      {:error, :forbidden}
    end
  end

  defp notify_change({:ok, _} = result, :direct_message_mode) do
    Phoenix.PubSub.broadcast(Athena.PubSub, "system_settings", :direct_message_mode_changed)
    result
  end

  defp notify_change(result, _field), do: result

  defp get_settings do
    %Setting{} = setting = Repo.get(Setting, @id) || %Setting{id: @id}

    %Setting{
      setting
      | direct_message_mode: setting.direct_message_mode || :open,
        default_locale:
          setting.default_locale || Application.get_env(:athena, :default_locale) || "en",
        default_file_quota_mib: setting.default_file_quota_mib || @default_file_quota_mib,
        chat_attachment_limit_mib:
          setting.chat_attachment_limit_mib || @default_chat_attachment_limit_mib
    }
  end
end
