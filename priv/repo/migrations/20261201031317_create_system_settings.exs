defmodule Athena.Repo.Migrations.CreateSystemSettings do
  use Ecto.Migration

  def change do
    create table(:system_settings, primary_key: false) do
      add :id, :integer, primary_key: true
      add :default_locale, :string
      add :default_file_quota_mib, :integer

      timestamps(type: :utc_datetime)
    end

    create constraint(:system_settings, :system_settings_singleton, check: "id = 1")
  end
end
