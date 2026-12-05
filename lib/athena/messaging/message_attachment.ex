defmodule Athena.Messaging.MessageAttachment do
  @moduledoc "A message's reference to a file managed by Media."

  use Ecto.Schema

  alias Athena.Messaging.Message

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "message_attachments" do
    belongs_to :message, Message
    field :file_id, :binary_id
    field :name, :string
    field :size, :integer
    field :position, :integer
    field :file, :any, virtual: true
  end
end
