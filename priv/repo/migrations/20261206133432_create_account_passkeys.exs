defmodule Athena.Repo.Migrations.CreateAccountPasskeys do
  use Ecto.Migration

  def change do
    create table(:account_passkeys, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :account_id, references(:accounts, type: :binary_id, on_delete: :delete_all),
        null: false

      add :credential_id, :binary, null: false
      add :public_key, :binary, null: false
      add :name, :string, null: false
      add :sign_count, :bigint, null: false
      add :last_used_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:account_passkeys, [:credential_id])
    create index(:account_passkeys, [:account_id])
  end
end
