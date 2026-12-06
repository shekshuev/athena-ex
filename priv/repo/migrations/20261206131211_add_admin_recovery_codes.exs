defmodule Athena.Repo.Migrations.AddAdminRecoveryCodes do
  use Ecto.Migration

  def change do
    create table(:admin_recovery_codes, primary_key: false) do
      add :account_id, references(:accounts, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :request_id, :binary_id, null: false

      add :requested_by_id, references(:accounts, type: :binary_id, on_delete: :delete_all),
        null: false

      add :approved_by_id, references(:accounts, type: :binary_id, on_delete: :delete_all)
      add :code_digest, :binary
      add :code_expires_at, :utc_datetime, null: false
      add :reset_digest, :binary
      add :reset_expires_at, :utc_datetime
    end

    create index(:admin_recovery_codes, [:requested_by_id])
    create index(:admin_recovery_codes, [:approved_by_id])

    create unique_index(:admin_recovery_codes, [:reset_digest], where: "reset_digest IS NOT NULL")

    create constraint(:admin_recovery_codes, :distinct_recovery_accounts,
             check: """
             account_id <> requested_by_id AND
             (approved_by_id IS NULL OR
               (approved_by_id <> requested_by_id AND approved_by_id <> account_id))
             """
           )
  end
end
