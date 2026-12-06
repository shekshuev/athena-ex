defmodule Athena.Repo.Migrations.AddAccountRecoveryCodes do
  use Ecto.Migration

  def change do
    alter table(:accounts) do
      add :session_version, :bigint, default: 0, null: false
    end

    create table(:account_recovery_codes, primary_key: false) do
      add :account_id, references(:accounts, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :code_digests, {:array, :binary}, null: false
      add :reset_digest, :binary
      add :reset_expires_at, :utc_datetime
    end

    create unique_index(:account_recovery_codes, [:reset_digest],
             where: "reset_digest IS NOT NULL"
           )
  end
end
