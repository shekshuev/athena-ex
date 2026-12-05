defmodule Athena.Repo.Migrations.AddDirectMessageMode do
  use Ecto.Migration

  def change do
    alter table(:system_settings) do
      add :direct_message_mode, :string
    end

    create constraint(:system_settings, :direct_message_mode,
             check: "direct_message_mode IN ('open', 'learning', 'instructors', 'disabled')"
           )
  end
end
