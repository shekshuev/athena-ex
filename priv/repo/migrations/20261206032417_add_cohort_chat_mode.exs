defmodule Athena.Repo.Migrations.AddCohortChatMode do
  use Ecto.Migration

  def change do
    alter table(:cohorts) do
      add :chat_mode, :string, default: "participants", null: false
    end

    create constraint(:cohorts, :chat_mode,
             check: "chat_mode IN ('participants', 'instructors', 'read_only')"
           )
  end
end
