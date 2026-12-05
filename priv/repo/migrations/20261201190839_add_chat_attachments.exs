defmodule Athena.Repo.Migrations.AddChatAttachments do
  use Ecto.Migration

  def change do
    alter table(:system_settings) do
      add :chat_attachment_limit_mib, :integer
    end

    create table(:message_attachments, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :message_id, references(:messages, type: :binary_id, on_delete: :delete_all),
        null: false

      add :file_id, :binary_id, null: false
      add :name, :string, null: false
      add :size, :bigint, null: false
      add :position, :integer, null: false
    end

    create unique_index(:message_attachments, [:message_id, :file_id])
    create index(:message_attachments, [:file_id])
  end
end
