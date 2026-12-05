defmodule Athena.SystemSettings.Setting do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :integer, autogenerate: false}
  @locales ~w(en ru)

  schema "system_settings" do
    field :direct_message_mode, Ecto.Enum, values: [:open, :learning, :instructors, :disabled]
    field :default_locale, :string
    field :default_file_quota_mib, :integer
    field :chat_attachment_limit_mib, :integer

    timestamps(type: :utc_datetime)
  end

  def changeset(setting, :direct_message_mode, attrs) do
    setting
    |> cast(attrs, [:direct_message_mode])
    |> validate_required([:direct_message_mode])
  end

  def changeset(setting, :default_locale, attrs) do
    setting
    |> cast(attrs, [:default_locale])
    |> validate_required([:default_locale])
    |> validate_inclusion(:default_locale, @locales)
  end

  def changeset(setting, :default_file_quota_mib, attrs) do
    setting
    |> cast(attrs, [:default_file_quota_mib])
    |> validate_required([:default_file_quota_mib])
    |> validate_number(:default_file_quota_mib,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
  end

  def changeset(setting, :chat_attachment_limit_mib, attrs) do
    setting
    |> cast(attrs, [:chat_attachment_limit_mib])
    |> validate_required([:chat_attachment_limit_mib])
    |> validate_number(:chat_attachment_limit_mib,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 50
    )
  end
end
